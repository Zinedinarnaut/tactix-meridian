import SwiftUI

extension Color {
    init(dotRGB rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

/// The face and accessories move independently. All geometry is in a
/// 104-point square and drawn at the scale of the destination display.
enum DotPlushArt {
    private static let ink = Color(dotRGB: 0x1e1c21)
    private static let dark = [0x47464d, 0x1c1d22, 0x0d0d0f]
    private static let pink = [0xff86b9, 0xe7478b, 0xc43471]
    private static let rose = [0xffadb0, 0xe58696, 0xb75166]

    // A tiny, deterministic felt texture shared by all faces. No random
    // generation, disk access or per-pixel image processing in the frame loop.
    private static let grain: CGImage? = {
        let edge = 166
        var state: UInt32 = 1
        let bytes = (0..<(edge * edge)).map { _ -> UInt8 in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(state >> 24)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: edge, height: edge, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: edge,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()

    static func draw(_ style: DotAvatarStyle, in canvas: GraphicsContext, pose p: DotPose) {
        var c = canvas
        c.translateBy(x: 52, y: 52 + p.lift)
        c.rotate(by: .degrees(p.tilt))
        c.scaleBy(x: 1 + p.bounce, y: 1 + p.bounce)
        c.translateBy(x: -52, y: -52)
        switch style {
        case .cloud:
            felt(&c, scallop(count: 6, depth: 3.6, phase: -0.9), [0xffffff, 0xe9eaf7, 0xc4ccdf])
            eyes(&c, x: 52, y: 43, offset: 10, height: 15, pose: p)
        case .professor:
            let body = Path { f in
                f.move(to: CGPoint(x: 31, y: 20))
                f.addCurve(to: .init(x: 73, y: 20), control1: .init(x: 41, y: 1), control2: .init(x: 62, y: 1))
                f.addLine(to: .init(x: 99, y: 68))
                f.addCurve(to: .init(x: 83, y: 94), control1: .init(x: 106, y: 83), control2: .init(x: 97, y: 94))
                f.addLine(to: .init(x: 21, y: 94))
                f.addCurve(to: .init(x: 5, y: 68), control1: .init(x: 7, y: 94), control2: .init(x: -2, y: 83))
                f.closeSubpath()
            }
            felt(&c, body, [0xffec94, 0xf4d455, 0xd0a733])
            for d: CGFloat in [-1, 1] {
                let x = 47 + d * 13 + p.yaw
                line(&c, from: .init(x: x + d * 11, y: 39), to: .init(x: x + d * 18, y: 40), width: 2.6)
                c.stroke(oval(x, 38, 21, 32), with: .color(ink), lineWidth: 3)
                arc(&c, x: x, y: 38, width: 9, curve: 3 + p.beat)
            }
            bow(&c, x: 46, y: 92)
        case .heart:
            let heart = Path { f in
                f.move(to: .init(x: 52, y: 19))
                f.addCurve(to: .init(x: 7, y: 50), control1: .init(x: 28, y: -14), control2: .init(x: -7, y: 20))
                f.addLine(to: .init(x: 34, y: 90))
                f.addCurve(to: .init(x: 70, y: 90), control1: .init(x: 43, y: 104), control2: .init(x: 61, y: 104))
                f.addLine(to: .init(x: 97, y: 50))
                f.addCurve(to: .init(x: 52, y: 19), control1: .init(x: 111, y: 20), control2: .init(x: 76, y: -14))
            }
            felt(&c, heart, [0xf589ec, 0xcc44cc, 0x932897])
            glasses(&c, x: 55 + p.yaw, y: 49 + p.beat, shades: false)
        case .detective:
            felt(&c, scallop(count: 16, depth: 1.15, phase: 0), [0xff9e70, 0xe66e43, 0xb84d2d])
            for x: CGFloat in [43, 67] {
                gloss(&c, oval(x + p.yaw, 37, 13, 13 * p.eyes))
                if p.eyes > 0.75 { c.fill(oval(x - 2 + p.yaw, 35, 3, 3), with: .color(.white.opacity(0.7))) }
            }
            c.stroke(oval(67 + p.yaw, 37, 21, 21), with: .color(ink), lineWidth: 3.7)
            let chain = Path { f in
                f.move(to: .init(x: 74 + p.yaw, y: 45))
                f.addQuadCurve(to: .init(x: 90 + p.beat * 1.4, y: 58), control: .init(x: 75, y: 59))
            }
            c.stroke(chain, with: .color(ink), style: .init(lineWidth: 3, lineCap: .round))
        case .frog:
            let head = Path { f in
                f.move(to: .init(x: 50, y: 21))
                f.addCurve(to: .init(x: 13, y: 34), control1: .init(x: 37, y: 19), control2: .init(x: 12, y: -17))
                f.addCurve(to: .init(x: 52, y: 91), control1: .init(x: -13, y: 64), control2: .init(x: 12, y: 91))
                f.addCurve(to: .init(x: 91, y: 34), control1: .init(x: 92, y: 91), control2: .init(x: 117, y: 64))
                f.addCurve(to: .init(x: 50, y: 21), control1: .init(x: 92, y: -17), control2: .init(x: 67, y: 19))
            }
            felt(&c, head, [0xe7fc8c, 0xc8e960, 0x8dab31])
            for x: CGFloat in [30, 74] {
                gloss(&c, oval(x, 24, 16, 17 * p.eyes), colors: [0xffffff, 0xf6f5ee, 0xbbbbb3])
                gloss(&c, oval(x + p.yaw, 24, 11, 14 * p.eyes))
            }
            bow(&c, x: 58, y: 89)
        case .artist:
            let body = Path { f in
                f.move(to: CGPoint(x: 40, y: 20))
                f.addCurve(to: .init(x: 80, y: 20), control1: .init(x: 63, y: 11), control2: .init(x: 70, y: 11))
                f.addQuadCurve(to: .init(x: 94, y: 54), control: .init(x: 99, y: 39))
                f.addQuadCurve(to: .init(x: 71, y: 93), control: .init(x: 84, y: 89))
                f.addQuadCurve(to: .init(x: 30, y: 93), control: .init(x: 41, y: 107))
                f.addQuadCurve(to: .init(x: 11, y: 55), control: .init(x: 3, y: 68))
                f.addQuadCurve(to: .init(x: 40, y: 20), control: .init(x: 15, y: 24))
            }
            felt(&c, body, [0x5a9cfc, 0x4175e2, 0x234b9b])
            eyes(&c, x: 55, y: 46, offset: 11, height: 10, pose: p)
            var hat = c
            hat.translateBy(x: 46, y: 23)
            hat.rotate(by: .degrees(-16 + p.beat * 2))
            gloss(&hat, oval(4, -16, 6, 8))
            gloss(&hat, oval(0, -5, 65, 23))
        case .sunny:
            felt(&c, oval(52 + p.beat * 2, 16, 26, 26), [0xfffd96, 0xf1e269, 0xd6bd3b])
            var gem = c
            gem.translateBy(x: 52, y: 63)
            gem.rotate(by: .degrees(45))
            felt(&gem, Path(roundedRect: .init(x: -30, y: -30, width: 60, height: 60), cornerRadius: 11),
                 [0xfffaa2, 0xffff91, 0xd8bc37])
            glasses(&c, x: 53 + p.yaw, y: 55 + p.beat, shades: true)
        default:
            let melody = style == .melody
            let colors = melody ? rose : pink
            for d: CGFloat in [-1, 1] {
                var ear = c
                ear.translateBy(x: 52 + d * 10, y: d == -1 ? 20 : 23)
                ear.rotate(by: .degrees(d * (16 + p.beat * 5)))
                felt(&ear, oval(0, 0, 23, d == -1 ? 36 : 33), colors)
            }
            felt(&c, oval(52, 63, 77, 77), colors)
            if melody {
                arc(&c, x: 52, y: 55, width: 84, curve: -83, thickness: 3.2)
                for d: CGFloat in [-1, 1] {
                    gloss(&c, oval(52 + d * 43, 63 + p.beat, 13, 26))
                    arc(&c, x: 52 + d * 12 + p.yaw, y: 56, width: 13, curve: 6 + p.beat)
                }
            } else {
                for d: CGFloat in [-1, 1] {
                    var eye = c
                    eye.translateBy(x: 52 + p.yaw + d * 11.6, y: 61)
                    eye.scaleBy(x: 1, y: p.eyes)
                    let capsule = Path(roundedRect: .init(x: -8.7, y: -14, width: 17.4, height: 28), cornerRadius: 8.7)
                    gloss(&eye, capsule, colors: [0x39383c, 0x252327, 0x181619])
                    let r = 6 + p.beat * 0.55
                    eye.translateBy(x: -0.6, y: -4.5)
                    eye.fill(oval(4.3, 7.1, 3.7, 3.7), with: .color(.white))
                    for _ in 0..<4 {
                        let ray = Path { f in
                            f.move(to: .zero)
                            f.addLine(to: .init(x: r, y: 0))
                            f.addQuadCurve(to: .init(x: 0, y: r), control: .init(x: 1.9, y: 1.9))
                        }
                        eye.fill(ray, with: .color(.white))
                        eye.rotate(by: .degrees(90))
                    }
                }
            }
        }
    }

    private static func oval(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Path {
        Path(ellipseIn: .init(x: x - width / 2, y: y - height / 2, width: width, height: height))
    }

    private static func scallop(count: Int, depth: Double, phase: Double) -> Path {
        Path { f in
            for index in 0..<192 {
                let a = Double(index) * .pi / 96
                let radius = 48 - depth + depth * cos(a * Double(count) + phase)
                let point = CGPoint(x: 52 + radius * cos(a), y: 52 + radius * sin(a))
                if index == 0 { f.move(to: point) } else { f.addLine(to: point) }
            }
            f.closeSubpath()
        }
    }

    private static func gloss(_ c: inout GraphicsContext, _ path: Path, colors: [Int] = dark) {
        let rect = path.boundingRect
        let origin = CGPoint(x: rect.minX + rect.width * 0.32, y: rect.minY + rect.height * 0.23)
        let shading = GraphicsContext.Shading.radialGradient(Gradient(colors: colors.map { Color(dotRGB: $0) }),
                                                            center: origin, startRadius: 0, endRadius: max(rect.width, rect.height) * 0.82)
        c.fill(path, with: shading)
    }

    private static func felt(_ c: inout GraphicsContext, _ path: Path, _ colors: [Int]) {
        gloss(&c, path, colors: colors)
        guard let grain else { return }
        var texture = c
        texture.clip(to: path)
        texture.opacity = 0.095
        texture.blendMode = .softLight
        texture.draw(Image(decorative: grain, scale: 1), in: path.boundingRect)
    }

    private static func line(_ c: inout GraphicsContext, from start: CGPoint, to end: CGPoint, width: CGFloat) {
        let path = Path { f in f.move(to: start); f.addLine(to: end) }
        c.stroke(path, with: .color(ink), style: .init(lineWidth: width, lineCap: .round))
    }

    private static func arc(_ c: inout GraphicsContext, x: CGFloat, y: CGFloat, width: CGFloat, curve: CGFloat, thickness: CGFloat = 2.8) {
        let path = Path { f in
            f.move(to: .init(x: x - width / 2, y: y))
            f.addQuadCurve(to: .init(x: x + width / 2, y: y), control: .init(x: x, y: y + curve))
        }
        c.stroke(path, with: .color(ink), style: .init(lineWidth: thickness, lineCap: .round))
    }

    private static func eyes(_ c: inout GraphicsContext, x: CGFloat, y: CGFloat, offset: CGFloat, height: CGFloat, pose p: DotPose) {
        for d: CGFloat in [-1, 1] {
            gloss(&c, oval(x + d * offset + p.yaw, y, height * 0.68, height * p.eyes))
        }
    }

    private static func glasses(_ c: inout GraphicsContext, x: CGFloat, y: CGFloat, shades: Bool) {
        arc(&c, x: x, y: y + 2, width: 16, curve: -11, thickness: 3.3)
        for d: CGFloat in [-1, 1] {
            let center = x + d * 19
            let lens = shades
                ? Path(roundedRect: .init(x: center - 12, y: y - 8, width: 24, height: 17), cornerRadius: 7)
                : oval(center, y, 25, 25)
            gloss(&c, lens)
            line(&c, from: .init(x: center + d * 10, y: y - 1), to: .init(x: center + d * 15, y: y - 2), width: 2.5)
        }
    }

    private static func bow(_ c: inout GraphicsContext, x: CGFloat, y: CGFloat) {
        for d: CGFloat in [-1, 1] {
            let ribbon = Path { f in
                f.move(to: .init(x: x, y: y - 1))
                f.addQuadCurve(to: .init(x: x + d * 21, y: y - 8), control: .init(x: x + d * 23, y: y - 13))
                f.addQuadCurve(to: .init(x: x + d * 21, y: y + 8), control: .init(x: x + d * 24, y: y))
                f.addQuadCurve(to: .init(x: x, y: y + 1), control: .init(x: x + d * 21, y: y + 13))
            }
            gloss(&c, ribbon)
        }
        gloss(&c, oval(x, y, 6, 8))
    }
}
