import CoreGraphics
import Foundation
import Metal

/// The playback surfaces are square and use aspect fill. Work in backing pixels,
/// including after a window crosses displays. Never upscale the decoded image.
struct AvatarFramePlan: Equatable, Sendable {
    let width: Int
    let height: Int
    let side: Int
    let count: Int

    init?(frames: [CGImage], side: Int, accelerated: Bool) {
        guard accelerated, (2...360).contains(frames.count), let first = frames.first,
              (16...256).contains(side), first.width <= 256, first.height <= 256,
              side * 5 <= min(first.width, first.height) * 4,
              first.width * first.height * frames.count <= 8_000_000,
              side * side * frames.count <= 2_097_152,
              frames.allSatisfy({ $0.width == first.width && $0.height == first.height }) else { return nil }
        self.width = first.width
        self.height = first.height
        self.side = side
        self.count = frames.count
    }

    var inputStride: Int { width * height * 4 }
    var outputStride: Int { side * side * 4 }
    var batchSize: Int { min(count, 4 * 1_024 * 1_024 / inputStride) }
}

/// One compute queue, no persistent textures, image cache or display loop.
/// Only the owning view keeps its prepared clip. Original profile bytes and
/// full-size frames are still available for large previews and account sync.
actor MetalAvatarFrames {
    static let shared = MetalAvatarFrames()
    struct Clip: Sendable {
        let frames: [CGImage]
        let gpuTime: TimeInterval
    }

    private struct Pipeline {
        let queue: MTLCommandQueue
        let state: MTLComputePipelineState

        init?() {
            guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
                  device.supportsFamily(.apple4), let queue = device.makeCommandQueue(),
                  let library = try? device.makeLibrary(source: shader, options: nil),
                  let function = library.makeFunction(name: "atlasAvatar"),
                  let state = try? device.makeComputePipelineState(function: function) else { return nil }
            queue.label = "Meridian profile artwork"
            self.queue = queue
            self.state = state
        }
    }

    private lazy var pipeline = Pipeline()
    private let bitmapInfo = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))

    func prepare(_ frames: [CGImage], plan: AvatarFramePlan) async -> Clip? {
        guard !Task.isCancelled, AvatarFramePlan(frames: frames, side: plan.side, accelerated: true) == plan,
              let pipeline, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let device = pipeline.queue.device
        var images = [CGImage]()
        images.reserveCapacity(plan.count)
        var gpuTime: TimeInterval = 0
        // Stage directly into shared memory. One submission covers many frames
        // but bounds scratch space and cancellation latency for long APNGs.
        guard let input = device.makeBuffer(length: plan.batchSize * plan.inputStride, options: .storageModeShared) else { return nil }
        for start in stride(from: 0, to: plan.count, by: plan.batchSize) {
            let count = min(plan.batchSize, plan.count - start)
            guard !Task.isCancelled,
                  let output = device.makeBuffer(length: count * plan.outputStride, options: .storageModeShared),
                  let command = pipeline.queue.makeCommandBuffer() else { return nil }
            for i in 0..<count {
                let pointer = input.contents().advanced(by: i * plan.inputStride)
                guard !Task.isCancelled, let context = CGContext(data: pointer, width: plan.width,
                    height: plan.height, bitsPerComponent: 8, bytesPerRow: plan.width * 4,
                    space: space, bitmapInfo: bitmapInfo.rawValue) else { return nil }
                context.setBlendMode(.copy)
                context.draw(frames[start + i], in: CGRect(x: 0, y: 0, width: plan.width, height: plan.height))
            }
            guard let encoder = command.makeComputeCommandEncoder() else { return nil }
            command.label = "Resize animated profile frames"
            encoder.setComputePipelineState(pipeline.state)
            encoder.setBuffer(input, offset: 0, index: 0)
            encoder.setBuffer(output, offset: 0, index: 1)
            var size = SIMD4<UInt32>(UInt32(plan.width), UInt32(plan.height), UInt32(plan.side), UInt32(count))
            encoder.setBytes(&size, length: MemoryLayout.size(ofValue: size), index: 2)
            encoder.dispatchThreads(MTLSize(width: plan.side, height: plan.side, depth: count),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
            encoder.endEncoding()
            let time: TimeInterval? = await withCheckedContinuation { done in
                command.addCompletedHandler { buffer in
                    done.resume(returning: buffer.status == .completed ? max(0, buffer.gpuEndTime - buffer.gpuStartTime) : nil)
                }
                command.commit()
            }
            guard let time, !Task.isCancelled else { return nil }
            gpuTime += time
            for i in 0..<count {
                // Each provider keeps its completed Metal allocation alive. The
                // GPU never writes to this output again, even on cancellation.
                let bytes = NSData(bytesNoCopy: output.contents().advanced(by: i * plan.outputStride),
                                   length: plan.outputStride) { [output] _, _ in withExtendedLifetime(output) {} }
                guard let provider = CGDataProvider(data: bytes as CFData),
                      let image = CGImage(width: plan.side, height: plan.side, bitsPerComponent: 8, bitsPerPixel: 32,
                                          bytesPerRow: plan.side * 4, space: space, bitmapInfo: bitmapInfo,
                                          provider: provider, decode: nil, shouldInterpolate: true,
                                          intent: .defaultIntent) else { return nil }
                images.append(image)
            }
        }
        return Clip(frames: images, gpuTime: gpuTime)
    }

    // Area filter on premultiplied BGRA. Integer coordinates in units of
    // 1/(2*side) preserve half-pixel crop offsets and fractional pixel coverage.
    // For inputs up to 256 px the largest sum fits in a 32-bit unsigned value.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void atlasAvatar(device const uchar4 *source [[buffer(0)]],
                            device uchar4 *target [[buffer(1)]],
                            constant uint4 &size [[buffer(2)]],
                            uint3 p [[thread_position_in_grid]]) {
        const uint side = size.z;
        const uint span = min(size.x, size.y);
        const uint unit = side * 2;
        const uint2 start = (size.xy - span) * side + p.xy * (span * 2);
        const uint2 end = start + span * 2;
        const uint2 first = start / unit;
        const uint2 stop = (end + unit - 1) / unit;
        const uint base = p.z * size.x * size.y;
        uint4 sum(0);
        for (uint y = first.y; y < stop.y; ++y) {
            uint dy = min((y + 1) * unit, end.y) - max(y * unit, start.y);
            for (uint x = first.x; x < stop.x; ++x) {
                uint dx = min((x + 1) * unit, end.x) - max(x * unit, start.x);
                sum += uint4(source[base + y * size.x + x]) * (dx * dy);
            }
        }
        const uint area = 4 * span * span;
        target[(p.z * side + p.y) * side + p.x] = uchar4((sum + area / 2) / area);
    }
    """
}
