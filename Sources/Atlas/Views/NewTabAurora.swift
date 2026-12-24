import SwiftUI

struct NewTabGreeting: View {
    let message: String
    var body: some View {
        Text(message)
            .font(.system(size: 14))
            .foregroundStyle(AtlasTheme.canvas)
            .padding(.horizontal, 13).frame(height: 34)
            .background(Color.primary, in: Capsule())
            .overlay(alignment: .topLeading) {
                Image(systemName: "cursorarrow").font(.system(size: 21, weight: .bold))
                    .rotationEffect(.degrees(-18)).offset(x: -23, y: -21)
                    .accessibilityHidden(true)
            }
            .shadow(color: .black.opacity(0.19), radius: 5, y: 4)
            .allowsHitTesting(false)
    }
}

/// Paint fixed artwork in one layer. No per-pixel views, display link or
/// externally loaded image is needed while a new tab sits idle.
struct NewTabAurora: View {
    var accent: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Canvas { context, size in
            guard !reduceTransparency else { return }
            let w = size.width, h = size.height
            let dark = scheme == .dark
            let lavender = Color(red: 0.73, green: 0.55, blue: 1)
            let sky = Color(red: 0.12, green: 0.71, blue: 1)
            let aqua = Color(red: 0.05, green: 0.86, blue: 1)
            context.opacity = dark ? 0.62 : 1
            // Soft, asymmetric clouds beside the prompt. The lower edges
            // disappear behind the white composer.
            func cloud(_ color: Color, _ opacity: Double, _ x: CGFloat, _ y: CGFloat,
                       _ width: CGFloat, _ height: CGFloat, tilt: Double = 0) {
                var layer = context
                layer.translateBy(x: w * x, y: h * y)
                layer.rotate(by: .degrees(tilt))
                layer.scaleBy(x: w * width, y: h * height)
                let stops = Gradient(stops: [
                    .init(color: color.opacity(opacity), location: 0),
                    .init(color: color.opacity(opacity * 0.7), location: 0.32),
                    .init(color: color.opacity(opacity * 0.22), location: 0.69),
                    .init(color: color.opacity(0), location: 1)
                ])
                layer.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                           with: .radialGradient(stops, center: .zero, startRadius: 0, endRadius: 1))
            }
            cloud(lavender, 0.063, 0.39, 0.40, 0.38, 0.34, tilt: -17)
            cloud(.pink, 0.026, 0.44, 0.31, 0.27, 0.26, tilt: -18)
            cloud(lavender, 0.115, 0.25, 0.76, 0.22, 0.37, tilt: 15)
            cloud(sky, 0.32, 0.16, 0.92, 0.12, 0.39, tilt: -37)
            cloud(accent, 0.42, 0.20, 0.98, 0.19, 0.23, tilt: 14)
            cloud(lavender, 0.15, 0.27, 0.98, 0.19, 0.18)
            cloud(accent, 0.25, 0.74, 0.97, 0.18, 0.28, tilt: -12)
            cloud(sky, 0.39, 0.80, 0.95, 0.135, 0.24)
            cloud(aqua, 0.34, 0.85, 0.96, 0.095, 0.20, tilt: 14)

            // Fade the dot matrix into the two pools of light.
            var dots = Path()
            for row in 0..<11 {
                for col in 0...Int(w / 12) {
                    let x = CGFloat(col) * 12 + 1
                    let y = h - 26 - CGFloat(row) * 12
                    let left = abs(x / w - 0.16), right = abs(x / w - 0.80)
                    let distance = min(left / 0.16, right / 0.17)
                    let falloff = max(0, 1 - distance * distance - CGFloat(row * row) / 88)
                    let size = (row + col * 7).isMultiple(of: 11) ? CGFloat(2.9) : CGFloat(2.1)
                    let d = size * falloff.squareRoot()
                    if d > 0.35 {
                        dots.addEllipse(in: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d))
                    }
                }
            }
            context.fill(dots, with: .color(.white.opacity(dark ? 0.33 : 0.77)))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
