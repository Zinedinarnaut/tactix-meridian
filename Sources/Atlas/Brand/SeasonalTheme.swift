import SwiftUI
import AppKit

enum AtlasSeason: String, CaseIterable {
    case christmas = "Christmas", halloween = "Halloween"

    static func active(on day: Date, enabled: Bool, timeZone: TimeZone = .autoupdatingCurrent) -> Self? {
        guard enabled else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        switch calendar.component(.month, from: day) {
        case 12: return .christmas
        case 10: return .halloween
        default: return nil
        }
    }
    var colors: [Color] {
        switch self {
        case .christmas: [.init(red: 0.01, green: 0.62, blue: 0.49), .cyan, .init(red: 0.9, green: 0.16, blue: 0.25)]
        case .halloween: [.purple, .indigo, .orange]
        }
    }
    var icon: String { self == .christmas ? "snowflake" : "moon.stars.fill" }
}

private struct SeasonEnvironment: EnvironmentKey {
    static let defaultValue: AtlasSeason? = nil
}

extension EnvironmentValues {
    var atlasSeason: AtlasSeason? {
        get { self[SeasonEnvironment.self] }
        set { self[SeasonEnvironment.self] = newValue }
    }
}

struct SeasonalAppearance: ViewModifier {
    @AppStorage("Atlas.seasonal.enabled") private var enabled = true
    @State private var now = Date()
    func body(content: Content) -> some View {
        content.environment(\.atlasSeason, AtlasSeason.active(on: now, enabled: enabled))
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in now = Date() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in now = Date() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in now = Date() }
    }
}

struct SeasonalTabBackground: View {
    @Environment(\.atlasSeason) private var season
    var body: some View {
        if let season {
            LinearGradient(colors: season.colors.map { $0.opacity(0.17) }, startPoint: .leading, endPoint: .trailing)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: season.colors, startPoint: .leading, endPoint: .trailing)
                        .frame(height: 1).opacity(0.48)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct SeasonalSky: View {
    @Environment(\.atlasSeason) private var season
    var body: some View {
        if let season {
            GeometryReader { geometry in
                let w = geometry.size.width, h = geometry.size.height
                ZStack {
                    RadialGradient(colors: [season.colors[0].opacity(0.14), .clear], center: .topLeading,
                                   startRadius: 0, endRadius: w * 0.5)
                    RadialGradient(colors: [season.colors[2].opacity(0.13), .clear], center: .bottomTrailing,
                                   startRadius: 0, endRadius: w * 0.52)
                    // Decoration stays in the margins, outside the interactive prompt.
                    if w > 900 && h > 510 {
                        ForEach(0..<12, id: \.self) { index in
                            let x = (0.024 + Double((index * 7) % 11) * 0.012) * w
                            Image(systemName: index % 3 == 0 ? season.icon : "sparkle")
                                .font(.system(size: CGFloat(9 + (index * 11) % 15), weight: .light))
                                .foregroundStyle(season.colors[index % 3].opacity(0.26))
                                .rotationEffect(.degrees(Double(index % 5) * 12 - 28))
                                .position(x: index.isMultiple(of: 2) ? x : w - x,
                                          y: h * (0.15 + CGFloat(index) * 0.073))
                        }
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct SeasonalBrandMark: View {
    @Environment(\.atlasSeason) private var season
    var body: some View {
        AtlasBrandMark(size: 76)
            .overlay(alignment: .top) {
                if let season {
                    ZStack {
                        if season == .christmas {
                            Path { p in
                                p.move(to: CGPoint(x: 9, y: 34))
                                p.addCurve(to: CGPoint(x: 83, y: 25), control1: CGPoint(x: 19, y: -4), control2: CGPoint(x: 61, y: -12))
                                p.addQuadCurve(to: CGPoint(x: 63, y: 21), control: CGPoint(x: 75, y: 22))
                                p.addLine(to: CGPoint(x: 70, y: 36))
                                p.closeSubpath()
                            }.fill(LinearGradient(colors: [.red, Color(red: 0.73, green: 0.025, blue: 0.115)], startPoint: .top, endPoint: .bottom))
                            Capsule().fill(.white).frame(width: 72, height: 12).offset(x: -5, y: 13)
                            Circle().fill(.white).frame(width: 15).offset(x: 37, y: 5)
                        } else {
                            Path { p in
                                p.move(to: CGPoint(x: 17, y: 39))
                                p.addQuadCurve(to: CGPoint(x: 66, y: 2), control: CGPoint(x: 37, y: -6))
                                p.addQuadCurve(to: CGPoint(x: 72, y: 39), control: CGPoint(x: 51, y: 10))
                                p.closeSubpath()
                            }.fill(.indigo.gradient)
                            Capsule().fill(.orange).frame(width: 45, height: 6).offset(y: 7)
                            Capsule().fill(.indigo).frame(width: 86, height: 8).offset(y: 15)
                            Image(systemName: "sparkle").font(.caption2).foregroundStyle(.yellow).offset(y: -6)
                        }
                    }.frame(width: 92, height: 44).shadow(color: .black.opacity(0.15), radius: 3, y: 2)
                        .rotationEffect(.degrees(-12)).offset(x: -8, y: -32).allowsHitTesting(false)
                }
            }
    }
}

struct FestiveSettings: View {
    @AppStorage("Atlas.seasonal.enabled") private var enabled = true
    @Environment(\.atlasSeason) private var season

    var body: some View {
        SettingsSection("Seasonal themes") {
            SettingsToggle("Switch automatically", detail: "Decorate the tab strip and new tabs each October and December. Your light or dark theme stays in place.", isOn: $enabled)
            if enabled {
                HStack(spacing: 12) {
                    ForEach(AtlasSeason.allCases, id: \.self) { item in
                        HStack(spacing: 11) {
                            Image(systemName: item.icon).font(.system(size: 19)).foregroundStyle(item.colors[0])
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.rawValue).font(.system(size: 12.5, weight: .semibold))
                                Text(item == .christmas ? "December" : "October").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item == season { Image(systemName: "checkmark.circle.fill").foregroundStyle(item.colors[0]).accessibilityLabel("Active") }
                        }.padding(12).background(LinearGradient(colors: item.colors.map { $0.opacity(0.14) }, startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 10))
                    }
                }.padding([.horizontal, .bottom], 14)
            }
        }
    }
}
