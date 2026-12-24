import AppKit
import SwiftUI

@MainActor struct DotProfile: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    let cloud: DotCloudStore
    let draft: DotDraft
    let maxHeight: CGFloat
    let showActivity: () -> Void

    private var outputs: [AssistantMessage] {
        Array(dot.archivedMessages.reversed().lazy.filter { $0.role == .assistant && !$0.content.isEmpty && !$0.isStreaming }.prefix(3))
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            contents.fixedSize(horizontal: false, vertical: true)
            ScrollView { contents }.scrollIndicators(.hidden)
        }
        .frame(maxHeight: maxHeight, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(DotStyle.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(.white.opacity(0.1), lineWidth: 0.7))
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { draft.route = .avatars } label: {
                HStack(spacing: 14) {
                    DotAvatar(size: 59, working: dot.isRunning)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: dot.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        DotStatus(dot: dot, cloud: cloud, draft: draft).font(.system(size: 14)).foregroundStyle(.white.opacity(0.55))
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Choose an avatar and name")
            HStack(spacing: 8) {
                action(draft.voice ? "End" : "Call", icon: draft.voice ? "phone.down" : "phone") { draft.voiceChat() }
                    .help("Call your Dot on this Mac")
                action("Email", icon: "envelope") { draft.route = .email }
                    .help("Write to your Dot’s mailbox")
            }.padding(.top, 21)
            Button { draft.openBrowser() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "safari").foregroundStyle(.white.opacity(0.55))
                    Text("\(dot.name)’s browser").lineLimit(1)
                    Spacer()
                    Text("Cloud").font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.white.opacity(0.08), in: Capsule())
                }.frame(height: 33).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 16).help("Browse in a temporary Dot Cloud session")
            section("Devices")
            device("laptopcomputer", title: Host.current().localizedName ?? "This Mac",
                   subtitle: "This computer · \(dot.paused ? "Paused" : "Browser only")",
                   online: !dot.paused && dot.storageAvailable) { draft.route = .devices }
            device("cloud", title: "Dot Cloud", subtitle: cloud.isConnected ? "Connected" : cloud.enabled ? "Reconnecting" : "Set up Dot Cloud",
                   online: cloud.isConnected) { draft.route = .cloud }
            section("Outputs")
            if let latest = cloud.latestUpdate {
                Button { draft.route = .cloud } label: {
                    line(latest, symbol: "cloud.fill", tint: cloud.unread > 0 ? dotTint : .cyan)
                }.buttonStyle(.plain)
            }
            if outputs.isEmpty && cloud.latestUpdate == nil {
                Button { showActivity() } label: {
                    line(dot.jobs.isEmpty ? "Activity and schedules" : "Mac tasks (\(dot.jobs.count))", symbol: "clock", tint: DotStyle.muted)
                }.buttonStyle(.plain)
            }
            ForEach(outputs) { output in
                Button { draft.target = output.id } label: {
                    line(output.contextTitle ?? String(MarkdownDocument(String(output.content.prefix(240))).plainText.prefix(100)),
                         symbol: output.research?.tool.symbol ?? "doc.text", tint: dotTint)
                }.buttonStyle(.plain)
            }
        }.font(.system(size: 14)).padding(16)
    }

    private func action(_ title: String, icon: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 16))
                Text(title)
            }.frame(maxWidth: .infinity).frame(height: 36)
                .background(.white.opacity(0.052), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func section(_ title: String) -> some View {
        Text(title).foregroundStyle(.white.opacity(0.65)).padding(.top, 17).padding(.bottom, 6)
    }

    private func device(_ symbol: String, title: String, subtitle: String, online: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).foregroundStyle(.white.opacity(0.55)).frame(width: 17)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(online ? .green : .gray).frame(width: 6, height: 6)
                            .overlay(Circle().stroke(DotStyle.card, lineWidth: 1.3)).offset(x: 1, y: 1)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.53)).lineLimit(1)
                }
                Spacer(minLength: 1)
                Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 18)
            }.frame(height: 47).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func line(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(tint).frame(width: 18)
            Text(verbatim: title).lineLimit(1)
            Spacer(minLength: 0)
        }.frame(height: 30).contentShape(Rectangle())
    }
}
