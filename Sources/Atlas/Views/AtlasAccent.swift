import AppKit
import SwiftUI

/// Browser profiles own independent preference suites. Share the live value
/// between windows without touching the encrypted profile or website data.
@MainActor @Observable private final class AtlasAccents {
    static let shared = AtlasAccents()
    static let defaultHue = 0.59
    private let key = "Atlas.chrome.accentHue"
    private var overrides: [UserDefaults: Double] = [:]

    func hue(for defaults: UserDefaults) -> Double {
        if let value = overrides[defaults] { return value }
        guard let saved = defaults.object(forKey: key) as? Double,
              (0...1).contains(saved) else { return Self.defaultHue }
        return saved
    }

    func set(_ hue: Double?, for defaults: UserDefaults) {
        if let hue, hue.isFinite {
            let value = min(1, max(0, hue))
            overrides[defaults] = value
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
            overrides.removeValue(forKey: defaults)
        }
    }
}

extension BrowserStore {
    var atlasAccentHue: Double { AtlasAccents.shared.hue(for: resourceDefaults) }
    var atlasAccent: Color {
        let hue = atlasAccentHue
        return Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            // Yellows and greens need less brightness to read on white.
            let lightness = max(0, 1 - abs(hue - 0.29) * 3.6)
            return NSColor(calibratedHue: hue, saturation: dark ? 0.66 : 0.90,
                           brightness: dark ? 1 : 0.89 - lightness * 0.36, alpha: 1)
        })
    }

    func setAtlasAccentHue(_ hue: Double) {
        guard !isPrivate, hue.isFinite else { return }
        AtlasAccents.shared.set(hue, for: resourceDefaults)
    }
    func resetAtlasAccent() {
        guard !isPrivate else { return }
        AtlasAccents.shared.set(nil, for: resourceDefaults)
    }
}

struct AtlasAccentSlider: View {
    let store: BrowserStore
    private var offset: Double {
        let value = store.atlasAccentHue - AtlasAccents.defaultHue
        return value < 0 ? value + 1 : value
    }
    private func hue(at position: Double) -> Double {
        (AtlasAccents.defaultHue + min(0.99999, max(0, position))).truncatingRemainder(dividingBy: 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text("Accent colour").foregroundStyle(.secondary)
                Spacer()
                if store.atlasAccentHue != AtlasAccents.defaultHue {
                    Button("Reset") { store.resetAtlasAccent() }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.font(.system(size: 11)).frame(height: 16)
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - 14)
                let colors = (0...24).map { Color(hue: hue(at: Double($0) / 24), saturation: 0.78, brightness: 0.96) }
                ZStack(alignment: .leading) {
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .frame(height: 12)
                    Circle().fill(.white).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color.black.opacity(0.18), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.33), radius: 1.5, y: 0.5)
                        .offset(x: 1 + width * offset)
                }
                .frame(height: 22).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    store.setAtlasAccentHue(hue(at: (drag.location.x - 7) / width))
                })
            }
            .frame(height: 22)
            .focusable(interactions: .edit)
            .onMoveCommand { direction in
                switch direction {
                case .left, .down: store.setAtlasAccentHue(hue(at: offset - 1.0 / 72))
                case .right, .up: store.setAtlasAccentHue(hue(at: offset + 1.0 / 72))
                default: break
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Accent hue")
            .accessibilityValue("\(Int(store.atlasAccentHue * 360)) degrees")
            .accessibilityAdjustableAction { direction in
                store.setAtlasAccentHue(hue(at: offset + (direction == .increment ? 1 : -1) / 24))
            }
        }.padding(.horizontal, 10).padding(.bottom, 3)
    }
}
