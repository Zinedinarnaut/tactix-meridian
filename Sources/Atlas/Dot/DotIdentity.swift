import SwiftUI

enum DotResponseMode: String, Codable, CaseIterable, Sendable {
    case adaptive = "Auto"
    case fast = "Fast"
    case deep = "Deep"
}

private struct DotTintKey: EnvironmentKey { static let defaultValue = DotStyle.pink }
extension EnvironmentValues {
    var dotTint: Color {
        get { self[DotTintKey.self] }
        set { self[DotTintKey.self] = newValue }
    }
}

extension DotStore {
    var tint: Color { Color(hue: accentHue, saturation: 0.49, brightness: 0.99) }
}

enum DotPresence: Equatable {
    case offline, paused, active, working, away(Date?)
    init(available: Bool, paused: Bool, busy: Bool, last: Date?, now: Date) {
        if !available { self = .offline }
        else if paused { self = .paused }
        else if busy { self = .working }
        else if let last, now.timeIntervalSince(last) < 90 { self = .active }
        else { self = .away(last) }
    }
    var color: Color {
        switch self {
        case .working, .active: .green
        case .paused: .orange
        default: .gray
        }
    }
}

extension DotStore {
    func presence(cloud: DotCloudStore, draft: DotDraft, now: Date) -> DotPresence {
        let last = [self.lastActive, cloud.outputs.first?.createdAt].compactMap { $0 }.max()
        return DotPresence(available: self.storageAvailable, paused: self.paused,
            busy: self.isRunning || draft.actions.busy || draft.voice, last: last, now: now)
    }
}

@MainActor struct DotPresenceLight: View {
    let dot: DotStore
    let cloud: DotCloudStore
    let draft: DotDraft
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tick in
            let state = dot.presence(cloud: cloud, draft: draft, now: tick.date)
            Circle().fill(state.color).frame(width: 7, height: 7)
                .overlay(Circle().stroke(DotStyle.canvas, lineWidth: 1))
                .help(label(state)).accessibilityLabel(label(state))
        }
    }

    private func label(_ state: DotPresence) -> String {
        switch state {
        case .working: draft.voice ? "On a call" : dot.progress ?? "Thinking…"
        case .paused: "Paused"
        case .active: "Active now"
        case .away: "Inactive"
        case .offline: "Offline"
        }
    }
}

@MainActor struct DotStatus: View {
    let dot: DotStore
    let cloud: DotCloudStore
    let draft: DotDraft
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tick in
            let state = dot.presence(cloud: cloud, draft: draft, now: tick.date)
            HStack(spacing: 6) {
                Circle().fill(state.color).frame(width: 7, height: 7)
                switch state {
                case .offline: Text("Offline")
                case .paused: Text("Paused on Mac")
                case .active: Text("Active now")
                case .working: Text(draft.voice ? "On a call" : draft.actions.status ?? dot.progress ?? "Thinking…")
                case .away(let time):
                    if let time { Text("Active \(time, style: .relative) ago") }
                    else { Text("Inactive") }
                }
            }.accessibilityElement(children: .combine)
        }
    }
}

struct DotThinking: View {
    let started: Date
    let label: String?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dotTint) private var color
    var body: some View {
        TimelineView(.periodic(from: .now, by: reduced ? 1 : 0.18)) { tick in
            let elapsed = max(0, tick.date.timeIntervalSince(started))
            HStack(spacing: 9) {
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { n in
                        Circle().fill(color).frame(width: 5, height: 5)
                            .opacity(reduced ? 1 : 0.64 + 0.36 * cos(elapsed * 5 - Double(n) * 1.55))
                    }
                }.accessibilityHidden(true)
                Text(label ?? "Thinking…").foregroundStyle(.secondary)
                if elapsed >= 5 {
                    Text("\(Int(elapsed))s").monospacedDigit().font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

@MainActor struct DotSetup: View {
    let dot: DotStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var face: DotAvatarStyle = .cloud
    @State private var hue = 0.58
    @State private var saving = false
    private var tint: Color { Color(hue: hue, saturation: 0.49, brightness: 0.99) }
    var body: some View {
        VStack(spacing: 18) {
            DotAvatar(size: 83, style: face)
                .background(Circle().fill(tint.opacity(0.21)).blur(radius: 19))
            Text(dot.needsSetup ? "Meet your Dot" : "Personalize your Dot").font(.title.weight(.semibold))
            TextField("Give your Dot a name", text: $name)
                .textFieldStyle(.plain).multilineTextAlignment(.center).font(.title3)
                .padding(11).background(DotStyle.field, in: RoundedRectangle(cornerRadius: 12))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 7) {
                ForEach(DotAvatarStyle.plush + DotAvatarStyle.pixel + (dot.avatarImage == nil ? [] : [.custom])) { look in
                    Button { face = look } label: {
                        DotAvatar(size: 44, style: look, animate: face == look)
                            .frame(width: 56, height: 55)
                            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
                            .overlay { RoundedRectangle(cornerRadius: 13).stroke(tint, lineWidth: face == look ? 2 : 0) }
                    }.buttonStyle(.plain).accessibilityLabel(look.label)
                        .accessibilityAddTraits(face == look ? .isSelected : [])
                }
            }
            DotHueSlider(hue: $hue)
            if let error = dot.error { Text(error).font(.caption).foregroundStyle(.orange) }
            HStack {
                if !dot.needsSetup {
                    Button("Cancel") { dismiss() }.buttonStyle(SettingsActionButtonStyle()).keyboardShortcut(.cancelAction)
                }
                Spacer()
                Button(dot.needsSetup ? "Get started" : "Save") {
                    if dot.configure(name: name, face: face, hue: hue) { dismiss() }
                }.buttonStyle(SettingsActionButtonStyle(prominent: true)).tint(tint).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 436).background(DotStyle.bubble)
        .onAppear {
            dot.dismissError()
            if !dot.needsSetup {
                name = dot.name
                hue = dot.accentHue
                face = DotAvatarStyle.resolve(dot.avatarID, hasImage: dot.avatarImage != nil)
            }
        }
    }
}

struct DotHueSlider: View {
    @Binding var hue: Double
    var body: some View {
        GeometryReader { g in
            let width = max(1, g.size.width - 18)
            ZStack(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: (0...12).map {
                    Color(hue: Double($0)/12, saturation: 0.66, brightness: 0.99)
                }, startPoint: .leading, endPoint: .trailing)).frame(height: 10)
                Circle().fill(Color(hue: hue, saturation: 0.66, brightness: 0.99))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2.5)).shadow(radius: 2)
                    .frame(width: 18, height: 18).offset(x: width * hue)
            }.frame(height: 22).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { hue = min(1, max(0, ($0.location.x - 9) / width)) })
        }.frame(height: 22)
        .accessibilityElement().accessibilityLabel("Dot accent colour").accessibilityValue("\(Int(hue*360)) degrees")
        .accessibilityAdjustableAction { hue = min(1, max(0, hue + ($0 == .increment ? 0.025 : -0.025))) }
    }
}
