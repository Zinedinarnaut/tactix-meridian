import AppKit
import SwiftUI

@MainActor
struct MeshStatusPage: View {
    let browser: BrowserStore
    let preference: Bool
    private let mesh = AtlasMesh.current
    private let monitor = MeshStatusMonitor.shared
    @Environment(\.isEnabled) private var enabled
    @State private var highlight: AtlasMesh.Lane?
    @State private var visible = false
    @State private var reload = 0

    private var report: MeshStatusReport? { monitor.report }
    private var canPoll: Bool { enabled && visible && mesh.paired }
    private var noReport: Bool { monitor.checked != nil && report == nil }

    private var routing: (title: String, detail: String, color: Color) {
        guard mesh.paired else { return ("Not paired", "Pair this Mac with a gateway to check the network.", .secondary) }
        if noReport && !monitor.checking && (!mesh.enabled || mesh.available) {
            return (mesh.enabled ? "On" : "Off", "Couldn’t check the paired route. Check your gateway configuration.", .orange)
        }
        let state = MeshRoutingState(enabled: mesh.enabled, available: mesh.available, replies: report?.lanes.count)
        switch state {
        case .off: return ("Off", "Testing the route only. Browsing stays direct.", .secondary)
        case .checking: return ("On", "Checking the four lanes through your relay…", .secondary)
        case .healthy: return ("On", "All four lanes reached Sydney1 through the Raspberry Pi.", .green)
        case .partial: return ("Degraded", "Only some lanes reached Sydney1 through the relay.", .orange)
        case .unreachable: return ("No reply", "No lane reached Sydney1. Check the relay and exit.", .orange)
        case .unavailable: return ("Unavailable", "Restart TACTIX Meridian to reconnect.", .orange)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 9) {
                            Text("Mesh").font(.system(size: 15, weight: .semibold))
                            Text(routing.title).font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(routing.color.opacity(0.15), in: Capsule())
                        }
                        Text(routing.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if mesh.paired {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Button { reload &+= 1 } label: {
                                Label(monitor.checking ? "Checking" : "Refresh", systemImage: "arrow.clockwise")
                            }.buttonStyle(SettingsActionButtonStyle())
                                .disabled(monitor.checking || ContinuousClock.now < monitor.nextCheck)
                                .help("Check the network again. Available every 10 seconds.")
                        }
                    }
                }.padding(16)
                if preference != mesh.enabled {
                    Divider().padding(.horizontal, 14)
                    SettingsNote(preference ? "Restart TACTIX Meridian to turn Mesh on." : "Restart TACTIX Meridian to turn Mesh off.",
                                 icon: "arrow.triangle.2.circlepath")
                }
                if mesh.paired {
                    MeshRouteIllustration(report: report, routed: mesh.enabled && mesh.available,
                                          visible: canPoll, highlight: highlight)
                        .mask(LinearGradient(stops: [
                            .init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                            .init(color: .black, location: 0.85), .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom))
                    HStack(alignment: .top, spacing: 0) {
                        node("This Mac", detail: "The routing mode in this session") {
                            Text(mesh.enabled ? "Mesh on" : "Direct")
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        }
                        node("Raspberry Pi", detail: "Direct round trip to the local gateway") {
                            reading(report?.pi)
                        }
                        node("Sydney1 VPS", detail: "Oracle via Raspberry Pi · median of responding lanes") {
                            reading(report?.median, partial: (1...3).contains(report?.lanes.count ?? 0))
                        }
                    }.padding(.bottom, 18)
                    Divider().padding(.horizontal, 14)
                    HStack(spacing: 0) {
                        ForEach(AtlasMesh.Lane.allCases, id: \.self) { lane in
                            if lane != .browser { Divider().frame(height: 32) }
                            VStack(spacing: 7) {
                                Text(lane == .agent ? "Agents" : lane.rawValue.capitalized)
                                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                                reading(report?.lanes[lane])
                            }.frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(highlight == lane ? Color.accentColor.opacity(0.055) : .clear)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside { highlight = lane } else if highlight == lane { highlight = nil }
                                }
                                .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .background(Color.accentColor.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(AtlasTheme.line).allowsHitTesting(false) }

            if mesh.paired {
                SettingsSection("Data services") {
                    row("Redis", "Cache ping on Raspberry Pi", "bolt", report?.redis,
                        available: report?.hasServiceReport == true)
                    Divider().padding(.leading, 52)
                    row("PostgreSQL", "Database query on Raspberry Pi", "cylinder.split.1x2", report?.database,
                        available: report?.hasServiceReport == true)
                }

                HStack(spacing: 5) {
                    if let checked = monitor.checked {
                        Text("Checked \(checked.formatted(date: .omitted, time: .standard))")
                        Text("·")
                    }
                    Text("Refreshes every 30 seconds while visible")
                }.font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 2)
            }
        }
        .onAppear { updateVisibility() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in
            updateVisibility()
        }
        .task(id: canPoll ? reload : nil) {
            guard canPoll else { return }
            while !Task.isCancelled {
                let next = ContinuousClock.now + .seconds(30)
                await monitor.refresh()
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            }
        }
    }

    private func updateVisibility() {
        guard let window = browser.browserWindow else { visible = true; return }
        visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    private func node<Detail: View>(_ title: String, detail: String, @ViewBuilder value: () -> Detail) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 13, weight: .semibold))
            value()
        }.frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .help(detail)
    }

    private func row(_ name: String, _ detail: String, _ symbol: String, _ time: Double?,
                     available: Bool = true) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            reading(time, available: available)
        }.padding(.horizontal, 16).padding(.vertical, 12).accessibilityElement(children: .combine)
    }

    private func reading(_ ms: Double?, available: Bool = true, partial: Bool = false) -> some View {
        let waiting = monitor.checked == nil
        let unknown = !available || noReport
        let color: Color = waiting || unknown ? .secondary : (ms == nil || partial ? .orange : .green)
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            if let ms {
                let number = ms < 0.01 ? "<0.01" : ms.formatted(.number.precision(.fractionLength(ms < 1 ? 2 : 1)))
                Text("\(partial ? "Partial · " : "")\(number) ms").monospacedDigit()
            } else {
                Text(waiting ? "Checking…" : unknown ? "Unavailable" : "No reply")
                    .foregroundStyle(.secondary)
            }
        }.font(.system(size: 12, weight: .medium)).fixedSize()
    }
}
