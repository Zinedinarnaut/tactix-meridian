import SwiftUI
import AppKit

/// A window-local draft. Only the profile's DotStore may persist conversations.
@MainActor @Observable final class DotDraft {
    let canvas = CanvasPresentation()
    let visual = DotVisualDraft()
    let browser = DotBrowserTabs()
    let actions = DotActions()
    var skill: DotSkill?
    var mcp: DotToolSelection?
    var text = ""
    var options = ResearchOptions()
    var attachment: PageContext?
    var attachmentProvider: AssistantProvider?
    var credential: UUID?
    var fromCloud = false
    var focused = false
    let call = DotCallSession()
    var voice: Bool { call.active }
    var pendingHomeMessage: UUID?
    var notice: String?
    var route: DotRoute?
    var target: UUID?
    let dictation = DictationService()
    let reader = AssistantReader()

    func clearTools() {
        visual.clear()
        skill = nil; mcp = nil
        options = .init()
        attachment = nil
        credential = nil
        attachmentProvider = nil
    }
    func stopVoice() {
        dictation.stop()
        reader.stop()
        call.end()
    }
    func listen() {
        reader.stop()
        let existing = text.trimmingCharacters(in: .whitespacesAndNewlines)
        dictation.toggle { [weak self] spoken in
            self?.text = existing.isEmpty ? spoken : existing + " " + spoken
        }
    }
    func voiceChat() {
        stopVoice()
        route = .call
    }
    func openBrowser(_ url: URL? = nil) {
        dictation.stop()
        if !browser.open(url) {
            if !browser.connected { route = .cloud; notice = "Connect to Dot Cloud and open the link again." }
            else if !browser.hasControl { notice = "Return control to open a link from chat." }
            else { notice = "Check the link or close a cloud browser tab." }
        }
    }
    func startSchedule(pi: Bool = false, repository: Bool = false) {
        route = nil
        if text.isEmpty {
            clearTools()
            text = repository ? "Watch GitHub " : pi ? "On Dot Cloud, remind me " : "Remind me "
        }
        focused = true
    }
}

enum DotRoute: Identifiable {
    case call, setup, avatars, settings, cloud, memory, email, devices
    var id: String {
        switch self {
        case .call: "call"
        case .setup: "setup"
        case .avatars: "avatars"
        case .settings: "settings"
        case .cloud: "cloud"
        case .memory: "memory"
        case .email: "email"
        case .devices: "devices"
        }
    }
}

@MainActor struct DotPage: View {
    let dot: DotStore
    let cloud: DotCloudStore
    let store: BrowserStore
    let assistant: AssistantStore
    let notebook: AtlasNotebookStore
    @State private var showingProfile = true
    @State private var compactProfile = false
    @State private var confirmClear = false
    @State private var showActions = false
    @State private var advanced = false
    @State private var activity = false
    @State private var readerID = UUID()
    @Environment(\.openWindow) private var openWindow
    @State private var manualWidth: CGFloat?
    @State private var initialDragWidth: CGFloat?
    @State private var hoveringEdge = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var active
    private var draft: DotDraft { store.dotDraft }

    private var content: some View {
        @Bindable var draft = draft
        return GeometryReader { size in
            let browser = draft.browser
            let split = browser.isPresented
            let compact = split && size.size.width < 716
            let reading = split ? (compact ? size.size.width : DotSplit.width(available: size.size.width,
                         requested: manualWidth, expanded: browser.expanded)) : 0
            let side = !split && size.size.width >= 905
            let panel = side && showingProfile ? min(324, max(282, size.size.width * 0.245)) : 0
            let width = max(0, size.size.width - (compact ? 0 : reading) - (panel == 0 ? 0 : panel + 16))
            let inset = split ? 15 : width > 710 ? min(width * 0.097, 110) : max(12, width * 0.042)
            ZStack(alignment: .topTrailing) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        DotTranscript(dot: dot, cloud: cloud, draft: draft, notebook: notebook, assistant: assistant,
                                      width: min(880, width - inset * 2))
                        DotComposer(dot: dot, cloud: cloud, assistant: assistant, store: store, notebook: notebook, draft: draft)
                            .padding(.horizontal, inset).frame(maxWidth: 880 + 2 * inset)
                            .padding(.top, 12).padding(.bottom, 16)
                    }
                    .frame(width: width)
                    if panel > 0 {
                        profile(maxHeight: size.size.height - 68)
                            .frame(width: panel).padding(.top, 53).padding(.trailing, 16)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                LinearGradient(colors: [DotStyle.canvas, DotStyle.canvas.opacity(0.92), DotStyle.canvas.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(width: width, height: split ? 153 : 88)
                    .frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(false)
                topBar(width: split ? width : size.size.width, side: side)
                    .frame(width: split ? width : size.size.width)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if split {
                    DotBrowserPanel(tabs: browser, name: dot.name, store: store, canExpand: !compact)
                    .frame(width: reading, height: size.size.height)
                    .background(DotStyle.canvas)
                    .overlay(alignment: .leading) {
                        if !compact { resizeHandle(reading: reading, available: size.size.width).offset(x: -6) }
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(DotStyle.canvas).clipped()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: split)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: browser.expanded)
                .onChange(of: split) { if split { compactProfile = false } else { initialDragWidth = nil } }
                .onChange(of: browser.expanded) { manualWidth = nil }
        }
        .foregroundStyle(.white)
        .tint(dot.tint)
        .environment(\.colorScheme, .dark)
        .sheet(item: $draft.route) { route in
            sheet(route).buttonStyle(SettingsActionButtonStyle()).preferredColorScheme(.dark)
        }
        .dotAppearance(dot)
        .environment(\.dotTint, dot.tint)
        .sheet(isPresented: $confirmClear) {
            AtlasConfirmation(title: "Clear the conversation with \(dot.name)?",
                              detail: "Saved memories, schedules and cloud results will stay in place.",
                              actionTitle: "Clear conversation", destructive: true) {
                draft.stopVoice()
                draft.actions.reset()
                dot.clearChat()
            }
        }
    }

    private var visibleContent: some View {
        content
        .onAppear {
            assistant.refreshDotConfiguration()
            if !dot.storageAvailable { dot.start(assistant: assistant) }
            dot.setViewing(readerID, active: active != .inactive)
        }
        .onChange(of: dot.needsSetup, initial: true) {
            if dot.needsSetup && draft.route == nil { draft.route = .setup }
        }
        .onChange(of: draft.route?.id) {
            if draft.route != nil { draft.dictation.stop(); compactProfile = false }
        }
        .onChange(of: active) {
            dot.setViewing(readerID, active: active != .inactive)
            if active != .inactive { cloud.markRead() } else { draft.dictation.stop() }
        }
        .onChange(of: cloud.unread, initial: true) {
            if active != .inactive { cloud.markRead() }
        }
        .onDisappear { dot.setViewing(readerID, active: false) }
        .onChange(of: dot.paused) { if dot.paused { draft.actions.reset(); draft.stopVoice() } }
        .onChange(of: dot.storageAvailable) { if !dot.storageAvailable { draft.visual.clear(); draft.actions.reset(); draft.stopVoice() } }
    }

    var body: some View {
        visibleContent
        .onChange(of: cloud.browserOwner, initial: true) {
            let access = store.isPrivate ? nil : cloud.browserAccess()
            if draft.browser.owner != access?.owner && draft.attachment != nil { draft.clearTools() }
            draft.browser.bind(access)
        }
        .onChange(of: cloud.identity) {
            draft.visual.clear()
            // A result handoff from a different account must not survive sign-out.
            draft.actions.reset()
            if draft.fromCloud { draft.text = ""; draft.fromCloud = false }
        }
        .onChange(of: cloud.agentOwner, initial: true) {
            if let owner = draft.actions.agentOwner, owner != cloud.agentOwner { draft.actions.reset() }
        }
        .onChange(of: assistant.configuration.provider) { draft.actions.reset(); draft.clearTools(); draft.stopVoice() }
        .onChange(of: assistant.groqCredentialID) { draft.actions.reset(); draft.clearTools(); draft.stopVoice() }
        .onDisappear { draft.stopVoice(); draft.route = nil; draft.focused = false }
    }

    @ViewBuilder private func sheet(_ route: DotRoute) -> some View {
        switch route {
        case .call:
            DotCallView(call: draft.call, dot: dot, assistant: assistant, cloud: cloud)
        case .setup:
            DotSetup(dot: dot).interactiveDismissDisabled(dot.needsSetup)
        case .avatars:
            DotAvatarPicker(dot: dot)
        case .cloud:
            DotCloudView(cloud: cloud, draft: draft, open: { draft.openBrowser($0) }) { result in
                draft.clearTools()
                if !draft.text.isEmpty { draft.text += "\n\n" }
                draft.fromCloud = true
                draft.text += result
                draft.focused = true
            }
        case .settings, .memory:
            DotPreferences(dot: dot, cloud: cloud, assistant: assistant, draft: draft, memoryOnly: route.id == "memory",
                           openTools: {
                               draft.route = nil
                               DispatchQueue.main.async { store.openSettings(.dotTools) }
                           })
        case .devices:
            DotDeviceDetails(dot: dot, store: store)
        case .email:
            DotShareSheet(dot: dot)
        }
    }

    private func profile(maxHeight: CGFloat) -> some View {
        DotProfile(dot: dot, cloud: cloud, draft: draft, maxHeight: max(150, maxHeight)) {
            compactProfile = false
            DispatchQueue.main.async { activity = true }
        }
    }

    private func topBar(width: CGFloat, side: Bool) -> some View {
        ZStack(alignment: .top) {
            if width >= 520 || draft.browser.isPresented {
                Button { draft.route = .avatars } label: {
                    VStack(spacing: -2) {
                        DotAvatar(size: 56, working: dot.isRunning).zIndex(1)
                        Text(verbatim: dot.name).font(.system(size: 16, weight: .medium))
                            .lineLimit(1).padding(.horizontal, 19).frame(minWidth: 92, maxWidth: 164, minHeight: 29)
                            .fixedSize(horizontal: true, vertical: false)
                            .background(DotStyle.canvas, in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.65))
                            .overlay(alignment: .trailing) {
                                DotPresenceLight(dot: dot, cloud: cloud, draft: draft).padding(.trailing, 6)
                            }
                    }
                }.buttonStyle(.plain).help("Choose an avatar").padding(.top, draft.browser.isPresented ? 46 : 6)
            }
            HStack(spacing: 1) {
                if width < 520 && !draft.browser.isPresented {
                    Button { draft.route = .avatars } label: {
                        DotAvatar(size: 36).overlay(alignment: .bottomTrailing) {
                            DotPresenceLight(dot: dot, cloud: cloud, draft: draft)
                        }
                    }
                        .buttonStyle(.plain).accessibilityLabel("Customize Dot")
                }
                Spacer(minLength: 0)
                DotIcon(draft.voice ? "phone.down.fill" : "phone", draft.voice ? "End call" : "Call \(dot.name)",
                        active: draft.voice) { draft.voiceChat() }
                DotIcon("clock.arrow.circlepath", "Activity and schedules", active: activity) { activity.toggle() }
                    .popover(isPresented: $activity, arrowEdge: .bottom) {
                        DotActivity(dot: dot, draft: draft, cloud: cloud).preferredColorScheme(.dark)
                    }
                DotIcon("slider.horizontal.3", "Customize Dot") { draft.route = .settings }
                DotIcon("ellipsis", "More actions", active: showActions) { showActions.toggle() }
                    .popover(isPresented: $showActions) {
                        VStack(spacing: 1) {
                            choice("macwindow.badge.plus", "Open in new window") {
                                var request = BrowserWindowRequest(profileID: UUID(uuidString: store.profileIdentifier) ?? BrowserProfile.legacyID)
                                request.opensDot = true
                                openWindow(id: "browser", value: request)
                            }
                            Divider().padding(.vertical, 5)
                            choice("safari", "Open \(dot.name)’s browser") { draft.openBrowser() }
                            choice(dot.paused ? "play.circle" : "pause.circle", dot.paused ? "Resume" : "Pause") { dot.setPaused(!dot.paused) }
                            AtlasMenuRow(icon: "gearshape", title: "Advanced",
                                         disclosure: advanced ? "chevron.up" : "chevron.down") { advanced.toggle() }
                            if advanced {
                                Divider().padding(.vertical, 4)
                                choice("slider.horizontal.3", "Dot settings") { store.openSettings(.assistant) }
                                choice("puzzlepiece.extension", "Dot tools") { store.openSettings(.dotTools) }
                                choice("brain", "Memory") { draft.route = .memory }
                                choice("cloud", "Dot Cloud activity") { draft.route = .cloud }
                                AtlasMenuRow(icon: "trash", title: "Clear conversation…", destructive: true) {
                                    showActions = false
                                    DispatchQueue.main.async { confirmClear = true }
                                }
                            }
                        }.padding(8).frame(width: 246).preferredColorScheme(.dark).onDisappear { advanced = false }
                    }
                DotIcon("sidebar.right", "Dot profile", active: side && showingProfile) {
                    if side {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.21)) { showingProfile.toggle() }
                    } else { compactProfile.toggle() }
                }
                .popover(isPresented: $compactProfile) {
                    profile(maxHeight: 440).frame(width: 300).preferredColorScheme(.dark)
                }
            }.padding(.trailing, 16).padding(.leading, 8).padding(.top, 9)
        }
    }

    private func resizeHandle(reading: CGFloat, available: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(hoveringEdge || initialDragWidth != nil ? dot.tint.opacity(0.85) : .white.opacity(0.14))
                .frame(width: hoveringEdge ? 2 : 1)
            Capsule().fill(.white.opacity(hoveringEdge ? 0.64 : 0.25)).frame(width: 3, height: 34)
        }
        .frame(width: 12).contentShape(Rectangle())
        .onHover { hover in
            guard hover != hoveringEdge else { return }
            hoveringEdge = hover
            if hover { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .onDisappear { if hoveringEdge { hoveringEdge = false; NSCursor.pop() } }
        .onTapGesture(count: 2) { manualWidth = nil; draft.browser.expanded = false }
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { drag in
                let start = initialDragWidth ?? reading
                initialDragWidth = start
                manualWidth = DotSplit.width(available: available, requested: start - drag.translation.width, expanded: false)
            }.onEnded { _ in initialDragWidth = nil })
        .accessibilityElement().accessibilityLabel("Browser width")
        .accessibilityValue("\(Int(reading)) points")
        .accessibilityAdjustableAction { step in
            manualWidth = DotSplit.width(available: available, requested: reading + (step == .increment ? 44 : -44), expanded: false)
        }
    }

    private func choice(_ icon: String, _ text: String, action: @escaping () -> Void) -> some View {
        AtlasMenuRow(icon: icon, title: text) { showActions = false; DispatchQueue.main.async { action() } }
    }
}

enum DotSplit {
    static func width(available: CGFloat, requested: CGFloat?, expanded: Bool) -> CGFloat {
        min(max(0, available - 312), max(352, requested ?? available * (expanded ? 0.72 : 0.45)))
    }
}
