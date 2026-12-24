import SwiftUI

/// The static artwork and moving highlights are separate layers. A fresh
/// diagnostic round trip never implies that browsing is travelling this way.
struct MeshRouteIllustration: View {
    let report: MeshStatusReport?
    let routed: Bool
    let visible: Bool
    let highlight: AtlasMesh.Lane?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var animated: Bool {
        visible && routed && !reduceMotion && report?.median != nil
    }

    var body: some View {
        ZStack {
            Canvas { context, size in
                let layout = Layout(size)
                background(context, layout)
                wires(context, layout, phase: nil)
            }
            if animated {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                    Canvas { context, size in
                        let t = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2)
                        wires(context, Layout(size), phase: CGFloat(t / 3.2))
                    }
                }
            }
            Canvas { context, size in
                let layout = Layout(size)
                for i in 0...2 {
                    var device = context
                    device.translateBy(x: layout.x(i), y: layout.middle)
                    device.scaleBy(x: layout.scale, y: layout.scale)
                    switch i {
                    case 0: MeshHardware.laptop(device)
                    case 1: MeshHardware.board(device)
                    default:
                        let led: Color = report == nil ? .gray : report?.median == nil ? .orange : .mint
                        MeshHardware.server(device, light: led)
                    }
                }
            }
        }.frame(height: 136).accessibilityHidden(true)
    }

    private struct Layout {
        let width: CGFloat
        let middle: CGFloat
        let scale: CGFloat
        init(_ size: CGSize) {
            width = size.width
            middle = size.height * 0.54
            scale = min(1.04, size.width / 642)
        }
        func x(_ index: Int) -> CGFloat { width * (CGFloat(index) + 0.5) / 3 }
    }

    private func background(_ ctx: GraphicsContext, _ l: Layout) {
        let dark = scheme == .dark
        // An irregular triangular lattice fades into the sides of the diagram.
        let unit = l.width / 13
        func vertex(_ row: Int, _ column: Int) -> CGPoint {
            let skew = CGFloat((row * 3 + column * 7) % 5) * 0.065
            let x = (CGFloat(column) + skew + (row.isMultiple(of: 2) ? 0 : 0.42)) * unit
            return CGPoint(x: x, y: CGFloat(row) * 31 + CGFloat((column * 23 + row * 13) % 17) + 3)
        }
        let tint = Color(dotRGB: dark ? 0x7bbaff : 0x507ebc)
        for row in 0..<4 {
            for column in -1...13 {
                let a = vertex(row, column)
                var lines = Path()
                for point in [vertex(row, column + 1), vertex(row + 1, column),
                              vertex(row + 1, column + (row.isMultiple(of: 2) ? -1 : 1))] {
                    lines.move(to: a)
                    lines.addLine(to: point)
                }
                ctx.stroke(lines, with: .color(tint.opacity(dark ? 0.13 : 0.12)), lineWidth: 0.65)
                let radius: CGFloat = (row + column).isMultiple(of: 4) ? 2.2 : 1.2
                ctx.fill(Path(ellipseIn: CGRect(x: a.x - radius, y: a.y - radius, width: radius * 2, height: radius * 2)),
                         with: .color(tint.opacity(0.35)))
            }
        }
        for i in 0...2 {
            let hue = Color(dotRGB: [0x3589ff, 0x29cfa8, 0x816bff][i])
            let point = CGPoint(x: l.x(i), y: l.middle)
            let radius = 98 * l.scale
            let field = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            ctx.fill(Path(ellipseIn: field), with: .radialGradient(
                Gradient(colors: [hue.opacity(dark ? 0.36 : 0.20), hue.opacity(0)]),
                center: point, startRadius: 0, endRadius: radius))
            var shade = ctx
            shade.addFilter(.blur(radius: 6 * l.scale))
            let shadow = CGRect(x: point.x - 45 * l.scale, y: point.y + 25 * l.scale,
                                width: 90 * l.scale, height: 11 * l.scale)
            shade.fill(Path(ellipseIn: shadow), with: .color(.black.opacity(dark ? 0.4 : 0.17)))
        }
    }

    private func wires(_ ctx: GraphicsContext, _ layout: Layout, phase: CGFloat?) {
        for (index, lane) in AtlasMesh.Lane.allCases.enumerated() {
            let reply = report?.lanes[lane] != nil
            let active = highlight == nil || highlight == lane
            let bright = highlight == lane
            let hue = Color(dotRGB: [0x398bff, 0x01b8cd, 0x7967fb, 0xc25ad6][index])
            for hop in 0...1 {
                let link = report?.link(lane, toExit: hop == 1) ?? .unknown
                let color: Color = link == .reached ? hue : link == .unknown ? .secondary : .orange
                let spread = (CGFloat(index) - 1.5) * layout.scale
                let a = CGPoint(x: layout.x(hop), y: layout.middle + spread * 4)
                let b = CGPoint(x: layout.x(hop + 1), y: a.y)
                let bend = CGPoint(x: (a.x + b.x) / 2, y: layout.middle + spread * 22)
                if let phase {
                    guard active && reply else { continue }
                    let f = (phase + CGFloat(index) * 0.23).truncatingRemainder(dividingBy: 1) * 2 - CGFloat(hop)
                    guard (0...1).contains(f) else { continue }
                    let x = a.x + f * (b.x - a.x)
                    let y = a.y + 2 * f * (1 - f) * (bend.y - a.y)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)), with: .color(hue.opacity(0.24)))
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 2.6, y: y - 2.6, width: 5.2, height: 5.2)), with: .color(hue))
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1.3, y: y - 1.3, width: 2.6, height: 2.6)), with: .color(.white))
                } else {
                    var path = Path()
                    path.move(to: a)
                    path.addQuadCurve(to: b, control: bend)
                    let style = StrokeStyle(lineWidth: bright ? 2.8 : 1.6, lineCap: .round,
                                            dash: link == .reached ? [] : [3, 6])
                    ctx.stroke(path, with: .color(color.opacity(active ? 0.92 : 0.17)), style: style)
                }
            }
        }
    }
}
