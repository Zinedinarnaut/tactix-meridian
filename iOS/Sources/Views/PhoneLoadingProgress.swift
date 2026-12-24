import SwiftUI

/// Only the browser's two-point progress line animates; the live webpage is never transformed.
struct PhoneLoadingProgress: View {
    var progress: Double
    var isLoading: Bool
    var hasError = false
    @State private var displayed = 0.0
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(Color.accentColor)
                .frame(width: geometry.size.width * displayed)
                .opacity(visible ? 1 : 0)
        }
        .frame(height: 2).allowsHitTesting(false)
        .accessibilityLabel("Loading page")
        .accessibilityValue("\(Int(displayed * 100)) percent")
        .accessibilityHidden(!isLoading)
        .task(id: isLoading) {
            if isLoading {
                displayed = normalized(progress)
                withAnimation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion)) { visible = true }
            } else if visible {
                if !hasError { withAnimation(reduceMotion ? nil : PhoneMotion.quick) { displayed = 1 } }
                do { try await Task.sleep(for: .milliseconds(reduceMotion ? 60 : 160)) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion)) { visible = false }
            }
        }
        .onChange(of: progress) { previous, current in
            guard isLoading else { return }
            if current < previous {
                displayed = normalized(current)
            } else {
                withAnimation(reduceMotion ? nil : PhoneMotion.quick) { displayed = normalized(current) }
            }
        }
    }

    private func normalized(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0.035, value)) : 0.035
    }
}
