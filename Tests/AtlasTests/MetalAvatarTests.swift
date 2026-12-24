import AppKit
import Metal
import Testing
@testable import Atlas

@Suite("Metal avatar preparation and native playback", .serialized)
struct MetalAvatarTests {
    private static var supportsMetal: Bool {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return device.hasUnifiedMemory && device.supportsFamily(.apple4)
    }
    private static var runGraphics: Bool {
        ProcessInfo.processInfo.environment["ATLAS_METAL_BENCHMARK"] == "1"
    }

    private func pattern(_ width: Int, _ height: Int, phase: Int = 0) throws -> CGImage {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let a = (x * 37 + y * 17 + phase * 13) % 256
                bytes.append(UInt8(x * 19 % (a + 1)))
                bytes.append(UInt8(y * 7 % (a + 1)))
                bytes.append(UInt8(phase * 43 % (a + 1)))
                bytes.append(UInt8(a))
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
    }

    private func asset(_ frames: [CGImage], durations: [Double], loops: Int) -> ProfileAvatarImage {
        ProfileAvatarImage(data: Data(), typeIdentifier: "public.png", frames: frames, durations: durations,
                           width: frames[0].width, height: frames[0].height, loopCount: loops)
    }

    @Test func keepOriginalForDisabledSmallInvalidOrCostlyClips() throws {
        let large = try pattern(256, 256)
        let small = try pattern(60, 62)
        #expect(AvatarFramePlan(frames: [large, large], side: 58, accelerated: false) == nil)
        #expect(AvatarFramePlan(frames: [large], side: 58, accelerated: true) == nil)
        #expect(AvatarFramePlan(frames: [large, small], side: 58, accelerated: true) == nil)
        #expect(AvatarFramePlan(frames: [small, small], side: 58, accelerated: true) == nil)
        #expect(AvatarFramePlan(frames: [large, large], side: 0, accelerated: true) == nil)
        #expect(AvatarFramePlan(frames: [large, large], side: .max, accelerated: true) == nil)
        #expect(AvatarFramePlan(frames: Array(repeating: large, count: 123), side: 58, accelerated: true) == nil)
        #expect(AvatarFramePlan(frames: Array(repeating: large, count: 120), side: 176, accelerated: true) == nil)
        let valid = try #require(AvatarFramePlan(frames: Array(repeating: large, count: 120), side: 58, accelerated: true))
        #expect(valid.batchSize * valid.inputStride <= 4 * 1_024 * 1_024)
        #expect(valid.count * valid.outputStride == 1_614_720)
    }

    @Test func holdsFinalFrameAndRespectsVariableTiming() throws {
        let frames = try [pattern(37, 37), pattern(37, 37, phase: 1), pattern(37, 37, phase: 2)]
        let finite = try #require(AvatarPlaybackTimeline(asset(frames, durations: [0.125, 0.25, 0.625], loops: 2)))
        #expect(finite.index(at: 0) == 0)
        #expect(finite.index(at: 0.125) == 1)
        #expect(finite.index(at: 0.375) == 2)
        #expect(finite.index(at: 1.01) == 0)
        #expect(finite.index(at: 2) == 2)
        #expect(finite.finished(at: 2))
        let animation = finite.animation(frames: frames, begin: 1)
        #expect(animation.calculationMode == .discrete)
        #expect(animation.keyTimes?.map(\.doubleValue) == [0, 0.125, 0.375, 1])
        #expect(animation.values?.count == 3)
        #expect(animation.repeatCount == 2)
        let loop = try #require(AvatarPlaybackTimeline(asset(frames, durations: [0.125, 0.25, 0.625], loops: 0)))
        #expect(!loop.finished(at: 4_800))
        #expect(loop.index(at: 4_800.5) == 2)
        #expect(loop.animation(frames: frames, begin: 0).repeatCount.isInfinite)
        #expect(AvatarPlaybackTimeline(asset(frames, durations: [.nan, 1, 1], loops: 0)) == nil)
        #expect(AvatarPlaybackTimeline(asset(frames, durations: [0.1, 1], loops: 0)) == nil)
    }

    /// Independent floating-point integral, including fractional crop boundaries.
    private func reference(_ frame: CGImage, side: Int) throws -> [UInt8] {
        let data = try #require(frame.dataProvider?.data) as Data
        let span = Double(min(frame.width, frame.height))
        let step = span / Double(side)
        var result = [UInt8]()
        for row in 0..<side {
            let top = (Double(frame.height) - span) / 2 + Double(row) * step
            for col in 0..<side {
                let left = (Double(frame.width) - span) / 2 + Double(col) * step
                var sum = SIMD4<Double>.zero
                for y in Int(top)..<min(frame.height, Int(ceil(top + step))) {
                    let dy = min(top + step, Double(y + 1)) - max(top, Double(y))
                    for x in Int(left)..<min(frame.width, Int(ceil(left + step))) {
                        let dx = min(left + step, Double(x + 1)) - max(left, Double(x))
                        let offset = frame.bytesPerRow * y + x * 4
                        for c in 0..<4 { sum[c] += Double(data[offset + c]) * dx * dy }
                    }
                }
                for c in 0..<4 { result.append(UInt8((sum[c] / (step * step)).rounded())) }
            }
        }
        return result
    }

    @Test(.enabled(if: supportsMetal)) func fractionalAreaCropTransparencyAndOrientation() async throws {
        for (w, h) in [(43, 34), (34, 43), (51, 51)] {
            let frames = try [pattern(w, h), pattern(w, h, phase: 9)]
            let plan = try #require(AvatarFramePlan(frames: frames, side: 23, accelerated: true))
            let result = await MetalAvatarFrames.shared.prepare(frames, plan: plan)
            let clip = try #require(result)
            #expect(clip.frames.count == frames.count)
            for (input, frame) in zip(frames, clip.frames) {
                #expect(frame.width == 23 && frame.height == 23)
                let pixels = try #require(frame.dataProvider?.data) as Data
                let expected = try reference(input, side: 23)
                #expect(pixels.count == expected.count)
                let error = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max()
                #expect((error ?? 255) <= 1)
            }
        }
    }

    @Test(.enabled(if: supportsMetal)) func batchBoundariesKeepFramesDistinctAndCancelCleanly() async throws {
        let a = try pattern(256, 256), b = try pattern(256, 256, phase: 3)
        let frames = Array(repeating: a, count: 16) + [b]
        let plan = try #require(AvatarFramePlan(frames: frames, side: 58, accelerated: true))
        #expect(plan.batchSize == 16)
        let result = await MetalAvatarFrames.shared.prepare(frames, plan: plan)
        let clip = try #require(result)
        #expect(clip.frames.count == 17)
        let first = try #require(clip.frames[0].dataProvider?.data) as Data
        let last = try #require(clip.frames[16].dataProvider?.data) as Data
        let endOfBatch = try #require(clip.frames[15].dataProvider?.data) as Data
        #expect(first == endOfBatch && first != last)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await MetalAvatarFrames.shared.prepare(frames, plan: plan)
        }
        let cancelled = await task.value
        #expect(cancelled == nil)
    }
}

extension MetalAvatarTests {
    @Test("Measure generated Retina animation surfaces", .enabled(if: runGraphics && supportsMetal))
    func measurePreparation() async throws {
        for (source, side) in [(192, 70), (256, 58)] {
            let frames = try (0..<60).map { try pattern(source, source, phase: $0) }
            let plan = try #require(AvatarFramePlan(frames: frames, side: side, accelerated: true))
            var elapsed = [Double](), gpu = [Double]()
            for iteration in 0...15 {
                let start = CACurrentMediaTime()
                let result = await MetalAvatarFrames.shared.prepare(frames, plan: plan)
                let time = CACurrentMediaTime() - start
                let clip = try #require(result)
                #expect(clip.frames.count == plan.count)
                #expect(clip.frames.allSatisfy { $0.bytesPerRow * $0.height == plan.outputStride })
                if iteration == 0 { continue }
                elapsed.append(time * 1_000)
                gpu.append(clip.gpuTime * 1_000)
            }
            #expect(gpu.sorted()[7] > 0)
            print("Metal \(source) -> \(side), 60 frames, bytes \(plan.inputStride * plan.count) -> \(plan.outputStride * plan.count), median prep ms \(elapsed.sorted()[7]), GPU ms \(gpu.sorted()[7])")
        }
    }
}
