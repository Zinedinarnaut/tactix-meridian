import SwiftUI
import AppKit

@MainActor enum DotPageConnection {
    static func allowed(_ store: BrowserStore, assistant: AssistantStore) -> Bool {
        let tab = store.selectedTab
        return !store.isPrivate && tab.isWebsite && !tab.isLoading && tab.error == nil &&
            assistant.storageAvailable && assistant.configuration.pageContextEnabled &&
            store.library.canRead(tab.url) && assistant.configuration.allowsPageContext(for: tab.url)
    }
}

struct AssistantPanel: View {
    var store: BrowserStore
    @Bindable var assistant: AssistantStore
    @State private var includePage = true
    @State private var visual = DotVisualDraft()
    @State private var includeVisual = false
    @State private var omitSnapshot = false
    @State private var routing: Task<Void, Never>?
    @State private var pendingTool: ToolReview?
    private struct ToolReview: Identifiable {
        let id = UUID()
        let prompt: String
        let tab: UUID
        let revision: UInt64
        let provider: AssistantProvider
        let key: UUID?
        let choice: DotToolCatalog.Choice
    }
    private struct PageScope {
        let tab: UUID
        let url: String
        let revision: UInt64
        let keyID: UUID?
        let excerpt: Bool
        let visual: Bool
    }
    @State private var showChatOptions = false
    @State private var showTools = false
    @State private var pendingRequestID: UUID?
    @State private var dictation = DictationService()
    @State private var reader = AssistantReader()
    @State private var composerFocused = false
    @AppStorage(WritingPreferences.checkSpellingKey) private var checkSpelling = true
    @AppStorage(WritingPreferences.automaticCorrectionKey) private var automaticCorrection = true
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        panelContent
            .sheet(item: $pendingTool) { item in
                switch item.choice {
                case .desk(let action):
                    AtlasConfirmation(title: "Open " + action.rawValue + "?",
                                      detail: "Dot will open the control. Its contents stay on this Mac.",
                                      actionTitle: "Open") {
                        guard current(item) else { return }
                        assistant.draft = ""
                        store.runDesk(action)
                    }
                case .research(let options):
                    AtlasConfirmation(title: options.tool.searches ? "Search " + options.tool.service + "?" : "Ask two reviewers?",
                                      detail: options.tool.searches ? "Only these public keywords will be searched.\n\n" + options.keywords : "Two separate replies will be combined into one answer.",
                                      actionTitle: options.tool.searches ? "Search" : "Continue") {
                        guard current(item) else { return }
                        if item.provider == .groq {
                            send(item.prompt, provider: item.provider, includeCurrentPage: false, scope: nil, options: options)
                        } else { handOff(item.prompt, options: options) }
                    }
                default: EmptyView()
                }
            }
    }
    private var panelContent: some View {
        assistantContent
            .onDisappear { reader.stop(); dictation.stop(); pendingRequestID = nil; clearAttachment() }
            .onChange(of: store.selection) { reader.stop(); includePage = true; clearAttachment() }
            .onChange(of: assistant.workspaceRoute?.id) {
                clearAttachment()
                if assistant.workspaceRoute != nil { composerFocused = false; reader.stop(); dictation.stop() }
            }
            .onChange(of: store.writingRequest?.id) { clearAttachment() }
            .onChange(of: assistant.draft) { if routing != nil { clearAttachment() } }
            .onChange(of: assistant.messages.first?.id) { reader.stop() }
            .onChange(of: dictation.isRecording) { if dictation.isRecording { reader.stop() } }
            .onChange(of: store.selectedTab.url) { includePage = true; clearAttachment() }
            .onChange(of: store.selectedTab.isLoading) { if store.selectedTab.isLoading { clearAttachment() } }
            .onChange(of: assistant.configuration.provider) { reader.stop(); clearAttachment() }
            .onChange(of: assistant.groqCredentialID) { clearAttachment() }
    }
    private var assistantContent: some View {
        VStack(spacing: 0) {
            HStack {
                ChromeButton(icon: "arrow.left.to.line", label: "Close assistant") { store.showAssistant = false }
                if !store.isPrivate, let dot = store.dot {
                    Button { store.runDesk(.ask) } label: {
                        HStack(spacing: 6) {
                            DotAvatar(size: 23, working: assistant.isSending).dotAppearance(dot)
                            Text(dot.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).help("Open Dot conversation")
                } else {
                    Text("Dot").font(.headline)
                }
                Spacer(minLength: 2)
                ChromeButton(icon: "line.3.horizontal.decrease", label: "Chat options", active: showChatOptions) { showChatOptions.toggle() }
                    .popover(isPresented: $showChatOptions, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Chat options").font(.headline)
                            Button("New chat") { resetConversation(); showChatOptions = false }
                            Button("Dot Settings…") { showAssistantSettings(); showChatOptions = false }
                        }.font(.system(size: 13)).buttonStyle(.plain).padding(16).frame(width: 290, alignment: .leading)
                    }
            }.padding(.horizontal, 9).frame(height: 40)
            if store.isPrivate {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "eye.slash").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("You're browsing privately").font(.headline)
                    Text("Page assistance and browser memories are off in this window.").font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding(28)
                Spacer()
            } else {
                if assistant.messages.isEmpty {
                    GeometryReader { bounds in
                        ScrollView { welcome.frame(minHeight: bounds.size.height) }
                    }
                }
                else { transcript }
                if let error = assistant.error {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.circle")
                        Text(error).textSelection(.enabled)
                        Button { assistant.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    }.font(.system(size: 11)).foregroundStyle(.red).padding(12)
                }
                composer
            }
        }.background(AtlasTheme.chrome.opacity(0.35))
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            AssistantMark(size: 27).foregroundStyle(.secondary).padding(.bottom, 18)
            Text(store.selectedTab.isWebsite ? "Ask about this page" : "What can I help with?").font(.system(size: 22, weight: .medium)).padding(.bottom, 8)
            Text("Get a little clarity, explore an idea, or find your next step.").font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(3).padding(.bottom, 22)
            if !store.selectedTab.isWebsite {
                quickAction("Brainstorm ideas", icon: "lightbulb", prompt: "Help me brainstorm ideas for a weekend project.")
                quickAction("Plan my day", icon: "calendar", prompt: "Help me plan my day. Ask me about my priorities first.")
            } else {
                ForEach([AssistantPageAction.summary, .explain, .checklist]) { action in
                    quickAction(action.rawValue, icon: action.icon, prompt: action.prompt)
                        .disabled(!canRunPageAction)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                if !assistant.canSend { Text(assistant.userFacingStatus).font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(2) }
                if !assistant.canSend {
                    Button("Dot Settings…", action: showAssistantSettings).font(.system(size: 12)).buttonStyle(.plain).foregroundStyle(Color.accentColor)
                }
            }.padding(.bottom, 15)
        }.padding(.horizontal, 23).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func quickAction(_ title: String, icon: String, prompt: String) -> some View {
        Button { runPreset(prompt, needsPage: store.selectedTab.isWebsite) } label: {
            HStack(spacing: 10) { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18); Text(title).font(.system(size: 13)); Spacer(); Image(systemName: "arrow.up.left").font(.system(size: 10)).foregroundStyle(.tertiary) }.frame(height: 40).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(requestInFlight || store.writingRequest != nil)
    }

    private var canRunPageAction: Bool {
        !requestInFlight && store.writingRequest == nil && canIncludePage
    }

    private func runPreset(_ prompt: String, needsPage: Bool) {
        guard !requestInFlight, !store.isPrivate, store.writingRequest == nil, !needsPage || canRunPageAction else { return }
        // A page shortcut never authorizes an agent to navigate or publishes the unfinished draft.
        assistant.mode = .chat
        submit(prompt, needsPage: needsPage, preserveDraft: true)
    }

    private var pageActions: some View {
        Menu {
            ForEach(AssistantPageAction.allCases) { action in
                Button(action.rawValue, systemImage: action.icon) { runPreset(action.prompt, needsPage: true) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "bolt")
                Text("Actions")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            }.font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 8).padding(.vertical, 7)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .disabled(!canRunPageAction)
            .accessibilityLabel("Page actions").help("Summarize, review claims or make study cards from this page")
    }
    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(assistant.messages) { message in
                        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 7) {
                            if let context = message.contextTitle {
                                Label(context, systemImage: "doc.text").font(.system(size: 10.5)).lineLimit(1).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.vertical, 7).background(Color.accentColor.opacity(0.055), in: Capsule())
                            }
                            if message.role == .tool {
                                Label(message.content, systemImage: "cursorarrow.rays").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.vertical, 4)
                            } else if message.role == .user {
                                if let emoji = message.dotReaction?.emoji {
                                    Text(emoji).font(.system(size: 16)).frame(maxWidth: .infinity, alignment: .trailing)
                                }
                                Text(message.content).font(.system(size: 13)).lineSpacing(4).textSelection(.enabled).padding(.horizontal, 13).padding(.vertical, 10).background(Color.accentColor.opacity(0.065), in: RoundedRectangle(cornerRadius: 20)).frame(maxWidth: .infinity, alignment: .trailing)
                            } else {
                                if message.content.isEmpty && message.isStreaming {
                                    AtlasThinkingStatus(status: assistant.progressText, started: message.createdAt)
                                } else if !message.content.isEmpty {
                                    AssistantMessageBody(text: message.content, store: store).frame(maxWidth: .infinity, alignment: .leading)
                                        .environment(\.atlasCitations, message.research?.sources.map(\.publicURL) ?? [])
                                }
                                if !message.isStreaming, let receipt = message.research {
                                    AtlasResearchSources(receipt: receipt) { store.newTab(url: $0.absoluteString) }
                                }
                                if !message.isStreaming && !message.content.isEmpty {
                                    HStack(spacing: 12) {
                                        ChromeButton(icon: "doc.on.doc", label: "Copy response") { copyResponse(message.content) }
                                            .contextMenu {
                                                Button("Copy Markdown") { copyResponse(message.content) }
                                                Button("Copy plain text") { copyResponse(MarkdownDocument(message.content).plainText) }
                                            }
                                        ChromeButton(icon: reader.messageID == message.id ? "stop.fill" : "speaker.wave.2",
                                                     label: reader.messageID == message.id ? "Stop reading" : "Read aloud",
                                                     active: reader.messageID == message.id) {
                                            dictation.stop()
                                            reader.toggle(message)
                                        }
                                        ChromeButton(icon: "note.text.badge.plus", label: "Save answer") {
                                            assistant.showWorkspace(saving: message)
                                        }.disabled(requestInFlight)
                                        ChromeButton(icon: "square.and.pencil", label: "Use response as draft") {
                                            assistant.draft = message.content
                                            composerFocused = true
                                        }
                                        if let request = store.writingRequest, request.editable, request.tabID == store.selection, request.url == store.selectedTab.url {
                                            Button { store.insertWriting(message.content) } label: { Label("Insert", systemImage: "arrow.up.left").font(.system(size: 13)).padding(.horizontal, 8).frame(height: AtlasMetrics.controlHeight).contentShape(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius)) }.buttonStyle(.plain).foregroundStyle(Color.accentColor).help("Replace the selected writing on the page")
                                        }
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading).id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.padding(.horizontal, 17).padding(.top, 16).padding(.bottom, 22)
            }.onChange(of: assistant.messages.last?.content) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: assistant.messages.count) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) } }
        }
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !store.isPrivate, let dot = store.dot {
                DotMemoryNotice(dot: dot, assistant: assistant)
            }
            if routing != nil {
                HStack { ProgressView().controlSize(.small); Text("Choosing tools…").font(.caption) }
            }
            if visual.active {
                DotVisualChip(visual: visual)
            } else if store.selectedTab.isWebsite {
                HStack(spacing: 6) {
                    Button {
                        includePage.toggle()
                        includeVisual = false
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: canIncludePage ? (willCapture ? "viewfinder" : "doc.text") : "eye.slash")
                            Text(pageLabel).lineLimit(1)
                            Image(systemName: canIncludePage ? "xmark" : "plus").font(.system(size: 8))
                        }.font(.system(size: 10.5)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 7).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).disabled(!pageAllowed || requestInFlight)
                        .help(assistant.usesGroq ? "When connected, Send includes page text or a visible snapshot for visual questions. Click to disconnect." : "Include this page with your message")
                    if canIncludePage && assistant.usesGroq && store.writingRequest == nil {
                        ChromeButton(icon: "viewfinder", label: "Include a snapshot of the visible page", active: willCapture) {
                            if willCapture { includeVisual = false; omitSnapshot = true }
                            else { includeVisual = true; omitSnapshot = false }
                        }.disabled(requestInFlight)
                    }
                    if store.writingRequest == nil { pageActions }
                }
            }
            if assistant.mode == .agent {
                HStack { Label("Agent mode", systemImage: "cursorarrow.rays").font(.system(size: 11)).foregroundStyle(Color.accentColor); Spacer(); Text("Research & navigate").font(.system(size: 10)).foregroundStyle(.tertiary) }
            }
            HStack(alignment: .bottom, spacing: 9) {
                ChromeButton(icon: "plus", label: "Tools", active: showTools) { showTools.toggle() }
                    .popover(isPresented: $showTools, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 14) {
                            AtlasMenuRow(icon: "photo", title: "Attach image…") {
                                showTools = false
                                visual.choose(using: assistant)
                                composerFocused = true
                            }.disabled(!canAttachImage)
                            DraftWritingTools(text: $assistant.draft, canImprove: !requestInFlight && assistant.canSend) { draft in
                                showTools = false
                                assistant.mode = .chat
                                submit(WritingAssistance.prompt(for: "rewrite", text: draft), includeCurrentPage: false)
                            }
                            Divider()
                            if !assistant.usesGroq {
                                AtlasMenuRow(icon: "cursorarrow.rays", title: "Allow tab navigation", toggle: assistant.mode == .agent) {
                                    assistant.mode = assistant.mode == .agent ? .chat : .agent
                                    showTools = false
                                }.disabled(requestInFlight)
                            }
                            Button("New chat") { resetConversation(); showTools = false }
                            Button("Dot Settings…") { showAssistantSettings(); showTools = false }
                        }.font(.system(size: 13)).buttonStyle(.plain).padding(16).frame(width: 290, alignment: .leading)
                    }
                SpellingDraftEditor(text: $assistant.draft, placeholder: assistant.messages.isEmpty ? "Ask anything" : "Follow up…",
                                    checkSpelling: checkSpelling, automaticCorrection: checkSpelling && automaticCorrection,
                                    fontSize: 13.5, minLines: 1, maxLines: 6, focused: $composerFocused,
                                    onPasteImage: { data in
                                        guard canAttachImage else { assistant.error = "Finish the current task before adding an image."; return }
                                        visual.attach(.paste(data), using: assistant)
                                    }, onSubmit: { submit(assistant.draft) })
                    .padding(.vertical, 6).accessibilityLabel("Ask anything")
                ChromeButton(icon: dictation.isRecording ? "stop.circle" : "mic", label: dictation.isRecording ? "Stop dictation" : "Dictate", active: dictation.isRecording) { dictation.toggle { assistant.draft = $0 } }
                Button {
                    if requestInFlight { cancelRequest() } else { submit(assistant.draft) }
                } label: { Image(systemName: requestInFlight ? "stop.fill" : "arrow.up").font(.system(size: requestInFlight ? 10 : AtlasMetrics.iconSize, weight: .semibold)).foregroundStyle(AtlasTheme.canvas).frame(width: AtlasMetrics.controlSize, height: AtlasMetrics.controlSize).background(Color.primary, in: Circle()) }
                    .buttonStyle(.plain).disabled(!requestInFlight && (visual.active ? visual.picture == nil : assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)).help(requestInFlight ? "Stop response" : "Send message")
            }
            if let error = dictation.error { Text(error).font(.caption2).foregroundStyle(.secondary) }
            if let note = assistant.contextTrimNote {
                Label(note, systemImage: "info.circle").font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 15).padding(.top, 12).padding(.bottom, 15)
            .background(AtlasTheme.canvas.opacity(0.7)).overlay(alignment: .top) { Rectangle().fill(AtlasTheme.line).frame(height: 0.5) }
    }
    private var canAttachImage: Bool {
        !store.isPrivate && !requestInFlight && store.writingRequest == nil && assistant.mode == .chat
    }
    private var willCapture: Bool {
        assistant.usesGroq && canIncludePage && store.writingRequest == nil && !omitSnapshot &&
            (includeVisual || DotVisualIntent.matches(assistant.draft))
    }
    private var pageLabel: String {
        if !pageAllowed { return "Page context unavailable" }
        guard canIncludePage else { return "Connect page" }
        if assistant.usesGroq {
            return (willCapture ? "Cloud · snapshot · " : "Cloud · ") + store.selectedTab.host
        }
        return "Connected · " + store.selectedTab.host
    }
    private var canIncludePage: Bool { pageAllowed && includePage }
    private var pageAllowed: Bool { DotPageConnection.allowed(store, assistant: assistant) }
    private var requestInFlight: Bool { assistant.isSending || pendingRequestID != nil || routing != nil }
    private func copyResponse(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private func showAssistantSettings() {
        BrowserCommandTarget.shared.presentSettings(.assistant, from: store, using: openWindow)
    }
    private func clearAttachment() {
        routing?.cancel()
        routing = nil
        pendingTool = nil
        visual.clear()
        includeVisual = false
        omitSnapshot = false
    }
    private func cancelRequest() {
        clearAttachment()
        pendingRequestID = nil
        assistant.cancel()
        store.cancelAgentSession()
    }
    private func resetConversation() {
        store.writingRequest = nil
        cancelRequest()
        assistant.reset()
    }
    private func submit(_ prompt: String, includeCurrentPage: Bool = true, needsPage: Bool = false, preserveDraft: Bool = false) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestInFlight, !store.isPrivate else { return }
        if visual.active && !preserveDraft {
            guard canAttachImage, let jpeg = visual.payload(for: assistant) else {
                assistant.error = "Check the cloud connection and attach the image again."
                return
            }
            reader.stop()
            dictation.stop()
            send(prompt.isEmpty ? "Describe this image." : prompt, provider: .groq, includeCurrentPage: false,
                 scope: nil, imageJPEG: jpeg)
            return
        }
        guard !prompt.isEmpty else { return }
        reader.stop()
        dictation.stop()
        let provider = assistant.configuration.provider
        // MEN commands stay local and never need an excerpt or a snapshot.
        if includeCurrentPage, !needsPage, !preserveDraft, store.writingRequest == nil,
           assistant.mode == .chat, store.dot != nil, DotMeshCommand.parse(prompt) != nil {
            handOff(prompt)
            return
        }
        let snapshot = includeCurrentPage && !preserveDraft && willCapture
        if includeCurrentPage, !snapshot, !needsPage, !preserveDraft, store.writingRequest == nil, assistant.mode == .chat, let dot = store.dot {
            if DotMemoryCommand.parse(prompt) != nil {
                handOff(prompt)
                return
            }
            if store.dotDraft.canvas.handle(prompt, library: dot.canvases, persist: assistant.configuration.saveConversationHistory,
                                            previous: assistant.messages.last { $0.role == .assistant && !$0.isStreaming }?.content) {
                assistant.draft = ""
                return
            }
            // A page is never part of a planner request. Page questions
            // stay here and use the current-site visibility checks below.
            if DotWebSearch.followUp(prompt) {
                guard let previous = assistant.messages.last(where: { $0.role == .user }),
                      previous.contextTitle == nil, DotMemoryLearning.candidate(from: previous.content) == nil,
                      let options = DotWebSearch.lookup(prompt, previous: previous.content) else {
                    assistant.error = "What public terms should I search for?"
                    return
                }
                runSearch(prompt, provider: provider, options: options)
                return
            }
            let refersToPage = canIncludePage && prompt.range(of: #"(?i)\b(?:this|here|article|on (?:the|this) page|page|tab|above|website|it)\b"#, options: .regularExpression) != nil
            let navigation = DotNavigation.parse(prompt, provider: store.searchProvider, assistantName: dot.name)
            let desk = DotIntelligence.workspaceRequest(prompt)
            if !refersToPage || desk {
                if prompt.hasPrefix("/") || DotPlanner.isRequest(prompt) ||
                   (!desk && DotIntelligence.preferBrowser(prompt, navigation: navigation)) {
                    handOff(prompt)
                    return
                }
                if let formula = DotIntelligence.expression(prompt) {
                    if assistant.usesGroq {
                        assistant.mode = .chat
                        send(formula, provider: provider, includeCurrentPage: false, scope: nil, options: .init(tool: .calculator))
                    } else { handOff(prompt) }
                    return
                }
                let tools = DotToolCatalog.tools(dot.additions)
                let skills = dot.additions.skills
                if DotIntelligence.candidate(prompt, names: skills.map(\.name) + tools.map(\.tool.name)) {
                    selectTool(DotToolCatalog(prompt: prompt, cloud: assistant.usesGroq, skills: skills, tools: tools), dot: dot)
                    return
                }
            }
        }
        let excerpt = includeCurrentPage && canIncludePage && store.writingRequest == nil
        if provider == .groq && (excerpt || store.writingRequest != nil) {
            let tab = store.selectedTab
            guard pageAllowed, store.writingRequest.map({ $0.url == tab.url && $0.tabID == tab.id }) ?? true else {
                assistant.error = "Allow page context for this site before sharing text."; return
            }
            let scope = PageScope(tab: tab.id, url: tab.url, revision: tab.lifecycleRevision,
                                  keyID: assistant.groqCredentialID, excerpt: excerpt, visual: snapshot)
            send(prompt, provider: provider, includeCurrentPage: excerpt, scope: scope, preserveDraft: preserveDraft)
            return
        }
        send(prompt, provider: provider, includeCurrentPage: excerpt, scope: nil, preserveDraft: preserveDraft)
    }
    private func current(_ item: ToolReview) -> Bool {
        let tab = store.selectedTab
        return !store.isPrivate && !requestInFlight && store.writingRequest == nil && assistant.mode == .chat &&
            item.tab == tab.id && item.revision == tab.lifecycleRevision && assistant.configuration.provider == item.provider &&
            item.key == assistant.groqCredentialID && assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines) == item.prompt
    }

    // Skills and Pi tasks use the full conversation's existing source and
    // approval sheets. Do not copy any implicit page context across.
    private func handOff(_ prompt: String, skill: DotSkill? = nil, mcp: DotToolSelection? = nil, options: ResearchOptions = .init()) {
        if store.askDot(prompt) {
            store.dotDraft.skill = skill
            store.dotDraft.mcp = mcp
            store.dotDraft.options = options
            assistant.draft = ""
        } else { assistant.error = store.transientError }
    }

    private func runSearch(_ prompt: String, provider: AssistantProvider, options: ResearchOptions) {
        if provider == .groq {
            send(prompt, provider: provider, includeCurrentPage: false, scope: nil, options: options)
        } else { handOff(prompt, options: options) }
    }

    private func selectTool(_ catalog: DotToolCatalog, dot: DotStore) {
        let provider = assistant.configuration.provider
        let key = assistant.groqCredentialID
        let tab = store.selectedTab.id
        let revision = store.selectedTab.lifecycleRevision
        routing = Task { @MainActor in
            let choice = (try? await catalog.resolve(with: assistant)) ?? .answer
            guard !Task.isCancelled else { return }
            routing = nil
            let item = ToolReview(prompt: catalog.prompt, tab: tab, revision: revision,
                                  provider: provider, key: key, choice: choice)
            guard current(item) else { return }
            switch choice {
            case .answer:
                // A fallback never silently adds an excerpt to the request.
                send(catalog.prompt, provider: provider, includeCurrentPage: false, scope: nil)
            case .desk(let action):
                if action.supported(isPrivate: store.isPrivate, website: store.selectedTab.isWebsite) {
                    pendingTool = item
                } else { assistant.error = "Open a webpage to use this action." }
            case .research(let options):
                if DotWebSearch.permits(options, for: catalog.prompt) {
                    runSearch(catalog.prompt, provider: provider, options: options)
                } else { pendingTool = item }
            case .skill(let skill):
                guard dot.additions.skills.contains(skill) else { return }
                if skill.connectedSkill { handOff(catalog.prompt, skill: skill) }
                else if store.askDot(catalog.prompt, submit: false) {
                    store.dotDraft.skill = skill
                    store.dotDraft.notice = "Send again to use /\(skill.name), or remove it to chat."
                    assistant.draft = ""
                } else { assistant.error = store.transientError }
            case .mcp(let selection):
                guard dot.additions.server(for: selection) != nil else { return }
                handOff(catalog.prompt, mcp: selection)
            }
        }
    }

    private func isCurrent(_ share: PageScope) -> Bool {
        let tab = store.selectedTab
        return assistant.usesGroq && assistant.groqCredentialID == share.keyID && pageAllowed &&
            tab.id == share.tab && tab.url == share.url && tab.lifecycleRevision == share.revision
    }
    private func send(_ prompt: String, provider: AssistantProvider, includeCurrentPage: Bool, scope: PageScope?,
                      options: ResearchOptions = .init(), preserveDraft: Bool = false, imageJPEG: Data? = nil) {
        guard !requestInFlight, !store.isPrivate, assistant.configuration.provider == provider,
              scope.map(isCurrent) ?? true else { return }
        let requestID = UUID()
        pendingRequestID = requestID
        let tabID = store.selection
        let revision = store.selectedTab.lifecycleRevision
        let token = store.beginAgentSession()
        let credential = assistant.groqCredentialID
        Task {
            defer {
                store.endAgentSession(token)
                if pendingRequestID == requestID { pendingRequestID = nil }
            }
            guard pendingRequestID == requestID, scope.map(isCurrent) ?? true else { return }
            var jpeg = imageJPEG
            let captured: PageContext?
            if scope?.visual == true {
                guard let snapshot = await store.currentVisual(assistant: assistant) else {
                    if pendingRequestID == requestID {
                        assistant.error = "Can’t share this view. Check page access, or attach a cropped image."
                    }
                    return
                }
                jpeg = snapshot
                let tab = store.selectedTab
                // Bind the image to this site without sending any other page text.
                captured = PageContext(title: tab.title, url: tab.url, text: "Visible page snapshot attached.")
            } else {
                captured = includeCurrentPage && pageAllowed ? await store.currentContext() : nil
            }
            guard pendingRequestID == requestID, store.activeAgentSessionID == token,
                  !store.isPrivate, store.selection == tabID, !assistant.isSending,
                  assistant.configuration.provider == provider, assistant.groqCredentialID == credential,
                  scope.map(isCurrent) ?? true else { return }
            if includeCurrentPage,
               (!pageAllowed || store.selectedTab.lifecycleRevision != revision || captured?.url != store.selectedTab.url ||
                captured?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false) {
                assistant.error = "This page changed or can’t be read. Try attaching it again."; return
            }
            let context = includeCurrentPage && pageAllowed ? captured : nil
            let previous = assistant.messages.last?.id
            let persist = assistant.configuration.saveConversationHistory
            if imageJPEG != nil {
                guard visual.payload(for: assistant) == imageJPEG else { return }
                visual.clear()
            }
            if !preserveDraft { includeVisual = false; omitSnapshot = false }
            assistant.directChatDot = store.dot
            await assistant.send(prompt: prompt, context: context, expectedProvider: provider,
                                 sharePageWithGroq: scope?.excerpt == true, containsSelectedWriting: scope != nil || store.writingRequest != nil,
                                 research: options, preserveDraft: preserveDraft, automaticEffort: true, imageJPEG: jpeg,
                                 validateSource: {
                                     guard pendingRequestID == requestID, !store.isPrivate,
                                           scope.map(isCurrent) ?? true else { throw CancellationError() }
                                 })
            guard pendingRequestID == requestID, store.selection == tabID, assistant.error == nil,
                  let dot = store.dot, let message = assistant.messages.last, message.id != previous,
                  message.role == .assistant, !message.isStreaming else { return }
            store.dotDraft.canvas.reply(message.content, prompt: prompt, library: dot.canvases,
                                        persist: persist && assistant.configuration.saveConversationHistory)
        }
    }
}
