import AppKit
import SwiftUI

@MainActor struct BrowserAddressBar: View {
    let store: BrowserStore
    let assistant: AssistantStore
    @FocusState private var focused: Bool
    @State private var draft: String?
    @State private var hovered = false
    @State private var suggestions = AddressSuggestions()
    @State private var selection: UUID?

    private var history: [LibraryEntry] {
        focused ? AddressSuggestions.history(for: store) : []
    }
    private var text: Binding<String> {
        Binding(get: { draft ?? store.selectedTab.url }, set: { value in
            // AppKit echoes the current value at focus and again at Return.
            // Only a real edit should filter the list or clear a keyboard pick.
            guard focused, value != (draft ?? store.selectedTab.url) else { return }
            draft = value
            selection = nil
        })
    }

    var body: some View {
        let rows = focused && !history.isEmpty ? suggestions.matches(draft ?? "") : []
        let internalPage = focused ? nil : store.selectedTab.internalPage
        let shape = RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius, style: .continuous)
        let quiet = store.selectedTab.isHome && !focused && !hovered
        HStack(spacing: 4) {
            if !focused && store.selectedTab.isWebsite {
                SiteInfoControl(store: store, assistant: assistant)
            } else {
                Image(systemName: internalPage?.symbol ?? "magnifyingglass").font(.system(size: 13))
                    .foregroundStyle(.secondary).frame(width: AtlasMetrics.controlSize)
                    .onTapGesture { focused = true }
            }
            TextField("Address and search", text: text, prompt: internalPage.map { Text($0.rawValue).foregroundColor(.primary) } ?? Text("Search or enter address"))
                .textFieldStyle(.plain).font(.system(size: 13))
                .frame(maxWidth: .infinity).focused($focused)
                .onSubmit {
                    if let item = rows.first(where: { $0.id == selection }) { open(item) }
                    else { store.navigate(text.wrappedValue); dismiss() }
                }
                .accessibilityLabel("Address and search")
            if !focused && !store.isPrivate && store.selectedTab.isWebsite {
                let saved = store.library.isBookmarked(store.selectedTab.url)
                ChromeButton(icon: saved ? "star.fill" : "star", label: "Bookmark this tab (⌘D)", active: saved) {
                    store.toggleBookmark()
                }
            }
        }
        .padding(.horizontal, 3).frame(maxWidth: .infinity).frame(height: 32)
        .background(focused ? AtlasTheme.canvas : Color.primary.opacity(hovered ? 0.062 : 0.04), in: shape)
        .overlay {
            shape.strokeBorder(focused ? store.atlasAccent.opacity(0.72) : Color.clear,
                               lineWidth: focused ? 1.5 : 0.5).allowsHitTesting(false)
        }
        .opacity(quiet ? 0 : 1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.14), value: quiet)
        .background {
            if focused {
                AddressSuggestionAnchor(rows: rows, selection: selection, accent: store.atlasAccent,
                    focusToken: store.addressFocusToken, choose: open, dismiss: dismiss,
                    move: { selection = AddressSuggestions.move(selection, down: $0, in: rows) })
            }
        }
        .onExitCommand { dismiss() }
        .onChange(of: history) { _, entries in
            suggestions = AddressSuggestions(history: entries)
            selection = nil
        }
        .onChange(of: focused) { _, active in if !active { dismiss() } }
        .onChange(of: store.selection) { dismiss() }
        .onChange(of: store.addressFocusToken) { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if focused, let window = note.object as? NSWindow, window === store.browserWindow { dismiss() }
        }
    }

    private func open(_ suggestion: AddressSuggestion) {
        store.navigateToURL(suggestion.destination(using: store.searchProvider).absoluteString)
        dismiss()
    }

    private func dismiss() {
        focused = false
        draft = nil
        selection = nil
    }
}

private struct AddressSuggestionList: View {
    let rows: [AddressSuggestion]
    let selection: UUID?
    let accent: Color
    let choose: (AddressSuggestion) -> Void
    @State private var hovered: UUID?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 1) {
            group("Recent searches", searches: true)
            if rows.first?.isSearch == true && rows.last?.isSearch == false {
                Divider().padding(.horizontal, 10).padding(.vertical, 4)
            }
            group("History", searches: false)
        }
        .padding(6)
        .background(AtlasTheme.canvas, in: shape)
        .overlay { shape.strokeBorder(AtlasTheme.line) }
    }

    @ViewBuilder private func group(_ label: String, searches: Bool) -> some View {
        let items = rows.filter { $0.isSearch == searches }
        if !items.isEmpty {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 11).frame(height: 25)
            ForEach(items) { item in
                let selected = selection == item.id
                Button { choose(item) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: searches ? "clock.arrow.circlepath" : "globe")
                            .font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 17)
                        Text(verbatim: item.title).font(.system(size: 13)).lineLimit(1)
                        if let host = item.page?.host {
                            Text(verbatim: host).font(.system(size: 11.5)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        }
                        Spacer(minLength: 0)
                        if selected || hovered == item.id {
                            Image(systemName: "return").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 33).contentShape(Rectangle())
                    .background(selected ? accent.opacity(0.13) : Color.primary.opacity(hovered == item.id ? 0.06 : 0),
                                in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                }.buttonStyle(.plain)
                    .onHover { over in
                        if over { hovered = item.id } else if hovered == item.id { hovered = nil }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Chromium is a native child view. A non-key child panel keeps suggestions
/// above it without moving focus away from the address field.
private struct AddressSuggestionAnchor: NSViewRepresentable {
    let rows: [AddressSuggestion]
    let selection: UUID?
    let accent: Color
    let focusToken: Int
    let choose: (AddressSuggestion) -> Void
    let dismiss: () -> Void
    let move: (Bool) -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.update(self) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        private var model: AddressSuggestionAnchor?
        private var panel: NSPanel?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { detach(); return }
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.handle(event) == true }
                return handled ? nil : event
            }
            positionPanel()
        }

        func update(_ value: AddressSuggestionAnchor) {
            if model?.focusToken != value.focusToken {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let editor = window?.firstResponder as? NSTextView,
                          editor.isFieldEditor, !editor.hasMarkedText(),
                          bounds.intersects(convert(editor.bounds, from: editor)) else { return }
                    editor.selectAll(nil)
                }
            }
            model = value
            guard !value.rows.isEmpty else { hidePanel(); return }
            let list = AddressSuggestionList(rows: value.rows, selection: value.selection, accent: value.accent, choose: value.choose)
            if let host = panel?.contentView as? NSHostingView<AddressSuggestionList> {
                host.rootView = list
            } else {
                let panel = SuggestionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                            backing: .buffered, defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = true
                panel.isReleasedWhenClosed = false
                panel.animationBehavior = .none
                let host = NSHostingView(rootView: list)
                host.sizingOptions = [.intrinsicContentSize]
                panel.contentView = host
                self.panel = panel
            }
            positionPanel()
        }

        override func layout() { super.layout(); positionPanel() }
        private func positionPanel() {
            guard let panel, let window, bounds.width > 0, let host = panel.contentView else { return }
            let field = window.convertToScreen(convert(bounds, to: nil))
            panel.appearance = effectiveAppearance
            let height = ceil(host.fittingSize.height)
            let frame = NSRect(x: field.minX, y: field.minY - 5 - height, width: field.width, height: height)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let model, let window, event.window === window else { return false }
            if event.type != .keyDown {
                if !bounds.contains(convert(event.locationInWindow, from: nil)) { model.dismiss() }
                return false
            }
            // Preserve modifier shortcuts and input methods' candidate navigation.
            guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                  !editor.hasMarkedText(), bounds.intersects(convert(editor.bounds, from: editor)) else { return false }
            switch event.keyCode {
            case 53: model.dismiss()
            case 125, 126:
                guard !model.rows.isEmpty else { return false }
                model.move(event.keyCode == 125)
            default: return false
            }
            return true
        }

        private func hidePanel() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.panel = nil
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            hidePanel()
            model = nil
        }
    }

    private final class SuggestionPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
