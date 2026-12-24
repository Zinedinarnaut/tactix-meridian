import SwiftUI

/// A shallow aluminium channel with individual, pick-up dry-erase markers.
/// The uncapped pen and its lifted shadow identify the active tool without
/// requiring the user to distinguish ink colors.
struct MarkerTray: View {
    let editor: BoardEditor
    let available: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: Int?
    private var scale: CGFloat { max(0.38, min(1.06, (available-26)/796)) }

    var body: some View {
        let picked = editor.tool == .pen ? editor.color : nil
        ZStack(alignment: .bottom) {
            shelf
            HStack(alignment: .center, spacing: 5) {
                ForEach(Array(BoardColor.tray.enumerated()), id: \.offset) { index, color in
                    let active = picked == color
                    Button { editor.pickMarker(color) } label: {
                        MarkerIllustration(color: color, open: active)
                            .frame(width: 110, height: 28)
                            .shadow(color: .black.opacity(active ? 0.24 : 0.30), radius: active ? 4 : 1.6, y: active ? 6 : 2.3)
                            .rotationEffect(.degrees(active ? -3 : 0))
                            .offset(y: active ? -7 : hover == index ? -4 : 0)
                            .frame(width: 110, height: 46).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hover = $0 ? index : nil }
                    .accessibilityLabel(label(color) + " marker")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("board.marker.\(color.rawValue)")
                    .help("\(label(color)) marker (\(index+1))")
                }
                Button { editor.choose(.eraser) } label: {
                    let active = editor.tool == .eraser
                    FeltEraser()
                        .frame(width: 78, height: 32)
                        .shadow(color: .black.opacity(0.3), radius: active ? 4.5 : 1.7, y: active ? 7 : 2.8)
                        .rotationEffect(.degrees(active ? 3 : 0))
                        .offset(y: active ? -8 : hover == 6 ? -4 : 0)
                        .frame(width: 86, height: 46).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hover = $0 ? 6 : nil }
                .accessibilityLabel("Dry eraser")
                .accessibilityAddTraits(editor.tool == .eraser ? .isSelected : [])
                .accessibilityIdentifier("board.eraser").help("Rub out ink (E)")
            }
            .padding(.bottom, 5)
            .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.23), value: picked)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover)
            .animation(reduceMotion ? nil : .spring(duration: 0.25), value: editor.tool)
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [.white, Color(white: 0.73), Color(white: 0.58)], startPoint: .top, endPoint: .bottom))
                .frame(width: 796, height: 6).allowsHitTesting(false)
        }
        .frame(width: 796, height: 58, alignment: .bottom)
        .scaleEffect(scale, anchor: .bottom)
        .frame(width: 796*scale, height: 58*scale, alignment: .bottom)
    }
    private func label(_ color: BoardColor) -> String { color == .ink ? "Black" : color.name }
    private var shelf: some View {
        Path { path in
            path.move(to: CGPoint(x: 12, y: 0))
            path.addLine(to: .init(x: 784, y: 0))
            path.addLine(to: .init(x: 796, y: 37))
            path.addLine(to: .init(x: 0, y: 37))
            path.closeSubpath()
        }
        .fill(LinearGradient(colors: [Color(white: 0.59), Color(white: 0.77), Color(white: 0.92), Color(white: 0.82)],
                             startPoint: .top, endPoint: .bottom))
        .frame(width: 796, height: 37).padding(.bottom, 3)
        .shadow(color: .black.opacity(0.17), radius: 4, y: 3)
    }
}

private struct MarkerIllustration: View {
    let color: BoardColor
    let open: Bool
    var body: some View {
        Canvas { c, _ in
            let ink = color == .ink ? Color(white: 0.105) : Color(nsColor: color.swatch)
            func part(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ hue: Color, plastic: Bool = true) {
                let path = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius)
                c.fill(path, with: .color(hue))
                let gloss = Gradient(stops: [
                    .init(color: .black.opacity(0.22), location: 0),
                    .init(color: .white.opacity(plastic ? 0.30 : 0.08), location: 0.17),
                    .init(color: .white.opacity(plastic ? 0.09 : 0), location: 0.27),
                    .init(color: .clear, location: 0.46),
                    .init(color: .black.opacity(0.08), location: 0.66),
                    .init(color: .black.opacity(0.33), location: 0.93),
                    .init(color: .black.opacity(0.20), location: 1)
                ])
                c.fill(path, with: .linearGradient(gloss, startPoint: .init(x: x, y: y), endPoint: .init(x: x, y: y+h)))
                c.stroke(path, with: .color(.black.opacity(0.13)), lineWidth: 0.5)
            }
            // The marker has a fixed white barrel. The cap docks on the tail when lifted.
            let x: CGFloat = open ? 15 : 26
            part(x + 69, 5.4, 8, 17.2, 3, ink)
            part(x, 4.3, 74, 19.4, 4, Color(white: 0.978), plastic: false)
            part(x + 3, 4.4, 2.8, 19.2, 0.4, ink)
            part(x + 64, 4.4, 5, 19.2, 0.5, ink)
            part(x + 61.2, 4.4, 1.3, 19.2, 0.3, ink)
            c.draw(Text("TACTIX").font(.system(size: 7.5, weight: .black, design: .rounded))
                .italic().tracking(0.7).foregroundStyle(Color(white: 0.16)), at: .init(x: x+28, y: 13.7))
            for j in 0..<5 {
                c.fill(Path(CGRect(x: x + 49 + 1.6*CGFloat(j), y: 11.5, width: j == 2 ? 1 : 0.55, height: 4.4)),
                       with: .color(.black.opacity(0.4)))
            }
            if open {
                part(4, 11, 8, 6, 1.4, ink, plastic: false)
                part(8, 8.7, 10, 10.6, 1.5, Color(white: 0.24))
                part(13, 6, 6, 16, 1.5, Color(white: 0.87))
            }
            let cap: CGFloat = open ? 83 : 3
            let width: CGFloat = open ? 24 : 27
            part(cap, 3, width, 22, 3, ink)
            for i in 0..<4 {
                part(cap + (open ? width - 5 : 3) + (open ? -1 : 1)*CGFloat(i)*1.7, 4.7, 0.9, 18.6, 0.4, ink)
            }
            part(open ? cap : cap+width-3, 2.6, 3, 22.8, 0.8, ink)
            part(cap+3, 2, width-6, 2.4, 1.1, ink)
        }
    }
}

private struct FeltEraser: View {
    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 6)
                .fill(LinearGradient(colors: [Color(white: 0.34), Color(white: 0.13)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottom) {
                    Canvas { context, size in
                        for index in 0..<220 {
                            let x = CGFloat((index*71)%223)/223 * size.width
                            let y = CGFloat((index*31)%107)/107 * size.height
                            context.fill(Path(CGRect(x: x, y: y, width: 0.8, height: 0.6)), with: .color(.white.opacity(0.22)))
                        }
                    }.frame(height: 5).padding(.horizontal, 3).padding(.bottom, 1)
                }
            RoundedRectangle(cornerRadius: 6)
                .fill(LinearGradient(colors: [Color(white: 0.36), Color(white: 0.23), Color(white: 0.12)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.18), lineWidth: 0.7))
                .frame(height: 25)
                .overlay {
                    HStack(spacing: 4) {
                        ForEach(0..<11, id: \.self) { _ in
                            Capsule().fill(.black.opacity(0.22)).frame(width: 2, height: 13).shadow(color: .white.opacity(0.22), radius: 0.5, x: 0, y: 1)
                        }
                    }
                }
        }
    }
}
