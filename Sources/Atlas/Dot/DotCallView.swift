import SwiftUI
import AppKit

@MainActor struct DotCallView: View {
    @Environment(\.dotTint) private var dotTint
    let call: DotCallSession
    let dot: DotStore
    let assistant: AssistantStore
    let cloud: DotCloudStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activity

    private var status: String {
        switch call.phase {
        case .idle: call.notice == nil ? "Voice call" : "Call ended"
        case .connecting: call.startedAt == nil ? "Connecting…" : "Getting ready…"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .muted: "Microphone muted"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(assistant.providerName, systemImage: "waveform")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(DotStyle.muted)
                    .lineLimit(1)
                Spacer()
                if let start = call.startedAt {
                    TimelineView(.periodic(from: start, by: 1)) { tick in
                        let seconds = max(0, Int(tick.date.timeIntervalSince(start)))
                        Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                            .monospacedDigit().foregroundStyle(DotStyle.muted)
                    }
                } else {
                    DotIcon("xmark", "Close call") { hangUp() }
                }
            }.frame(height: 30)
            Spacer(minLength: 8)
            portrait
            Text(verbatim: dot.name)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 7) {
                if call.muted { Image(systemName: "mic.slash.fill") }
                Text(status)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(call.active && !call.muted ? dotTint : DotStyle.muted)
            .padding(.top, 4)
            Spacer(minLength: 12)
            captions.frame(height: 95)
            Spacer(minLength: 12)
            controls.frame(height: 82)
        }
        .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 21)
        .frame(width: 410, height: 501)
        .foregroundStyle(.white).background(DotStyle.canvas)
        .dotAppearance(dot)
        .onExitCommand { hangUp() }
        .onDisappear { call.end() }
        .onChange(of: activity) { if activity == .inactive { leaveForeground() } }
        .onChange(of: cloud.identity) { call.end() }
        .onChange(of: ObjectIdentifier(dot)) { call.end() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in leaveForeground() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in call.end() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in call.end() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in call.end() }
    }

    private func leaveForeground() {
        guard call.active else { return }
        call.end("The call ended when you left Dot.")
    }

    private func hangUp() {
        call.end()
        dismiss()
    }

    private var portrait: some View {
        let listening = call.phase == .listening
        let speaking = call.phase == .speaking
        let working = speaking || call.phase == .thinking
        let motion = !reduceMotion && (working || listening)
        return TimelineView(.animation(minimumInterval: 1 / 24, paused: !motion || listening)) { tick in
            let time = tick.date.timeIntervalSinceReferenceDate
            let pulse = motion ? (listening ? call.level : (1 + sin(time * (speaking ? 5 : 2.3))) * 0.27) : 0
            ZStack {
                Circle().fill(dotTint.opacity(call.active ? 0.085 : 0.045)).frame(width: 136, height: 136)
                if call.active && !call.muted {
                    Circle().stroke(dotTint.opacity(0.12 + pulse * 0.22), lineWidth: 1.3)
                        .frame(width: 140, height: 140).scaleEffect(1 + 0.14 * pulse)
                    Circle().stroke(dotTint.opacity(0.08 + pulse * 0.1), lineWidth: 1)
                        .frame(width: 152, height: 152).scaleEffect(1 + 0.16 * pulse)
                }
                DotAvatar(size: 114, working: working)
            }
        }.frame(width: 180, height: 180).accessibilityHidden(true)
    }

    @ViewBuilder private var captions: some View {
        if !call.active {
            VStack(spacing: 7) {
                if let reason = call.notice { Text(verbatim: reason).foregroundStyle(.white) }
                Text("Apple transcribes on this Mac. Each turn goes automatically to \(assistant.providerName) when you pause. Your chat history setting applies.")
                    .foregroundStyle(DotStyle.muted)
            }.font(.system(size: 13)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        } else if !call.caption.isEmpty {
            ScrollView {
                Text(verbatim: call.caption)
                    .font(.system(size: 16)).lineSpacing(3).multilineTextAlignment(.center)
                    .foregroundStyle(call.phase == .thinking ? DotStyle.muted : .white)
                    .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
        } else {
            Text(call.muted ? "Unmute when you’re ready." : call.phase == .connecting ?
                 "Getting your microphone ready…" : "Go ahead. Pause when you’re done.")
                .font(.system(size: 14)).foregroundStyle(DotStyle.muted)
        }
    }

    @ViewBuilder private var controls: some View {
        if !call.active {
            Button { [cloud] in
                let identity = cloud.identity
                call.start(dot: dot, assistant: assistant) { [weak cloud] in
                    guard let cloud else { return false }
                    return NSApp.isActive && cloud.identity == identity
                }
            } label: {
                Label(call.notice == nil ? "Start call" : "Call again", systemImage: "phone.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 27).frame(height: 46)
                    .background(dotTint, in: Capsule()).foregroundStyle(DotStyle.canvas)
                    .contentShape(Capsule())
            }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
        } else {
            HStack(spacing: 20) {
                control(call.muted ? "mic.slash.fill" : "mic.fill", call.muted ? "Unmute" : "Mute",
                        fill: call.muted ? .white : DotStyle.field, ink: call.muted ? .black : .white) {
                    call.toggleMute()
                }
                control(call.canInterrupt ? "stop.fill" : "arrow.up", call.canInterrupt ? "Interrupt" : "Send now") {
                    if call.canInterrupt { call.interrupt() } else { call.send() }
                }
                .disabled(!call.canSend && !call.canInterrupt)
                .opacity(call.canSend || call.canInterrupt ? 1 : 0.35)
                control("phone.down.fill", "End call", fill: Color(red: 0.9, green: 0.2, blue: 0.23)) { hangUp() }
            }
        }
    }

    private func control(_ symbol: String, _ label: String, fill: Color = DotStyle.field,
                         ink: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                    .foregroundStyle(ink).frame(width: 50, height: 50).background(fill, in: Circle())
                Text(label).font(.system(size: 12.5, weight: .medium))
            }.frame(width: 74).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
