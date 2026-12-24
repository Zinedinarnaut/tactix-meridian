import SwiftUI

/// One window-local launcher for local documents, Dot and browser tools.
@MainActor struct WorkspaceLauncher: View {
    let store: BrowserStore
    let timer: AtlasFocusTimer
    let assistant: AssistantStore
    @State private var hovered = false

    var body: some View {
        @Bindable var desk = store.desk
        Button {
            desk.popup = desk.popup == nil ? .workspace : nil
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2").font(.system(size: 14, weight: .medium))
                if store.dotUnread > 0 {
                    Text(store.dotUnread.formatted()).font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 5).frame(minWidth: 17, minHeight: 17).background(.pink, in: Capsule())
                }
                if timer.state != .ready {
                    Text(timer.display).monospacedDigit().foregroundStyle(timer.didFinish ? .red : .primary)
                } else {
                    Text("Workspace")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).frame(height: 28)
            .background(Color.primary.opacity(hovered || desk.popup != nil ? 0.105 : 0.05), in: Capsule())
            .contentShape(Capsule())
        }
        .fixedSize().buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel("Workspace").accessibilityIdentifier("atlas.workspace")
        .help("Workspace · boards, Dot and tools")
        .popover(isPresented: Binding(get: { desk.popup != nil }, set: { if !$0 { desk.popup = nil } }), arrowEdge: .bottom) {
            if desk.popup == .timer {
                VStack(spacing: 0) {
                    Button { desk.popup = .workspace } label: {
                        Label("Workspace", systemImage: "chevron.left")
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.horizontal, 18).frame(height: 38)
                    Divider()
                    AtlasFocusTimerView(timer: timer)
                }.frame(width: 322)
            } else {
                WorkspaceMenu(store: store, assistant: assistant, timer: timer)
            }
        }
    }
}

@MainActor struct WorkspaceMenu: View {
    let store: BrowserStore
    let assistant: AssistantStore
    let timer: AtlasFocusTimer
    @State private var hovered: DeskAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Workspace").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button { run(.palette) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                        Text("Search").fontWeight(.medium)
                        Text("⌘K").foregroundStyle(.secondary)
                    }.padding(.horizontal, 10).frame(height: 26)
                        .background(.primary.opacity(0.06), in: Capsule())
                }.buttonStyle(.plain).font(.system(size: 11.5))
            }.padding(.horizontal, 5)
            HStack(spacing: 5) {
                ForEach(DeskAction.create) { action in
                    Button { run(action) } label: {
                        VStack(spacing: 9) {
                            Image(systemName: action.symbol).font(.system(size: 20, weight: .medium))
                            Text(action.rawValue).font(.system(size: 11, weight: .medium))
                        }
                        .frame(maxWidth: .infinity).frame(height: 74)
                        .foregroundStyle(action.tint)
                        .background(action.tint.opacity(hovered == action ? 0.2 : 0.095), in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).onHover { hovered = $0 ? action : nil }
                }
            }
            rows("Assistant", DeskAction.intelligence)
            Divider()
            rows("Tools", DeskAction.tools.filter { $0 != .palette })
        }
        .padding(14).frame(width: 372)
    }

    private func rows(_ title: String, _ actions: [DeskAction]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 6)
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 2) {
                ForEach(actions) { action in
                    let enabled = action.supported(isPrivate: store.isPrivate, website: store.selectedTab.isWebsite)
                        && (action.researchSection == nil || !assistant.isSending)
                    Button { run(action) } label: {
                        HStack(spacing: 8) {
                            if action == .dot, let dot = store.dot { DotAvatar(size: 22).dotAppearance(dot).frame(width: 19) }
                            else { Image(systemName: action.symbol).frame(width: 19).foregroundStyle(action.tint) }
                            Text(label(action)).lineLimit(1).minimumScaleFactor(0.9)
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 7).frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
                        .background(.primary.opacity(hovered == action ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.45)
                    .onHover { hovered = $0 ? action : nil }
                    .help(enabled ? [action.rawValue, action.shortcut].joined(separator: " ") :
                            (action == .clip ? "Open a webpage to clip it" : "Available after the current reply"))
                }
            }
        }
    }

    private func label(_ action: DeskAction) -> String {
        if action == .dot, let dot = store.dot { return "Dot · " + dot.name }
        if action == .split && store.splitActive { return "Exit split screen" }
        if action == .timer && timer.state != .ready { return timer.display }
        if action == .brainstorm { return "Brainstorm" }
        return action.rawValue
    }

    private func run(_ action: DeskAction) {
        if action == .timer { store.runDesk(action); return }
        store.desk.popup = nil
        DispatchQueue.main.async { store.runDesk(action) }
    }
}
