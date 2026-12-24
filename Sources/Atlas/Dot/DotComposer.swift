import SwiftUI

enum DotIntent: Equatable {
    case schedule, memory, cloud

    /// Draft affordances never execute an action.
    static func proposal(for text: String) -> Self? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("remember that ") || value.hasPrefix("remember this ") { return .memory }
        if value.hasPrefix("watch ") && value.contains("github") { return .cloud }
        if value.hasPrefix("remind me ") || value.hasPrefix("schedule ") ||
            value.range(of: #"\b(every (day|week|hour|morning|evening)|daily at|weekly at)\b"#, options: .regularExpression) != nil {
            return .schedule
        }
        return nil
    }
}

@MainActor struct DotComposer: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    let cloud: DotCloudStore
    let assistant: AssistantStore
    let store: BrowserStore
    let notebook: AtlasNotebookStore
    @Bindable var draft: DotDraft
    @State private var tools = false
    @State private var routingText = ""
    @State private var routing: Task<Void, Never>?
    @State private var skipSuggestion: String?
    @State private var deskProposal: DeskAction?
    private var working: Bool { routing != nil || dot.isRunning }
    @State private var reviewing: DotSkill?
    @AppStorage(WritingPreferences.checkSpellingKey) private var spelling = true
    @AppStorage(WritingPreferences.automaticCorrectionKey) private var automatic = true

    private var empty: Bool {
        draft.visual.active ? draft.visual.picture == nil : draft.options.question(draft.text).isEmpty
    }
    private var canAttach: Bool {
        !working && !dot.paused && !draft.actions.active && !store.isPrivate && draft.attachment == nil &&
            !draft.options.active && draft.skill == nil && draft.mcp == nil && !draft.fromCloud
    }
    private func paste(_ data: Data) {
        guard canAttach else { draft.notice = "Finish the current task before adding an image."; return }
        draft.visual.attach(.paste(data), using: assistant)
    }
    private var tool: AtlasResearchTool { draft.options.tool }
    var body: some View {
        VStack(spacing: 8) {
            DotMemoryNotice(dot: dot, assistant: assistant) { draft.route = .memory }
            if dot.archiveUnsaved && dot.storageAvailable {
                HStack {
                    Text("Some messages aren’t saved. Retry or copy them before quitting.")
                        .font(.system(size: 12.5)).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Retry") { dot.retryArchive() }.buttonStyle(SettingsActionButtonStyle())
                }
            }
            if let notice = dot.error ?? draft.dictation.error ?? draft.notice {
                HStack {
                    Text(verbatim: notice).font(.system(size: 12.5)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    DotIcon("xmark", "Dismiss") { dot.dismissError(); draft.dictation.error = nil; draft.notice = nil }
                }.foregroundStyle(DotStyle.muted)
            }
            if !dot.storageAvailable {
                HStack {
                    Text("Dot needs access to this profile’s encrypted data.")
                    Spacer()
                    Button("Retry") { dot.start(assistant: assistant) }
                }
            } else if dot.paused {
                HStack { Text("Dot is paused on this Mac."); Spacer(); Button("Resume") { dot.setPaused(false) } }
            } else if !draft.visual.active && draft.text.hasPrefix("/") && draft.skill == nil && !draft.text.contains(" ") && draft.mcp == nil {
                if "/agent".hasPrefix(draft.text.lowercased()), canAttach {
                    Button {
                        draft.text = "/agent "
                        draft.focused = true
                    } label: {
                        HStack {
                            Text("/agent").foregroundStyle(dotTint)
                            Text("Run a task in a temporary terminal").foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                ForEach(dot.additions.skills.filter { $0.name != "agent" && ("/" + $0.name).hasPrefix(draft.text.lowercased()) }.prefix(5)) { skill in
                    Button {
                        draft.clearTools(); draft.text = ""; draft.skill = skill; draft.focused = true
                    } label: {
                        HStack {
                            Text(verbatim: "/" + skill.name).foregroundStyle(dotTint)
                            Text(verbatim: skill.description).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if let action = deskProposal {
                HStack {
                    Label(action.rawValue, systemImage: action.symbol)
                    Spacer()
                    Button("Cancel") { deskProposal = nil; skipSuggestion = draft.text }
                    Button("Open") {
                        deskProposal = nil
                        draft.text = ""
                        store.runDesk(action)
                    }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                }.font(.callout)
            }
            if working, let progress = routing == nil ? dot.progress : "Choosing tools…" {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress).lineLimit(1)
                    Spacer()
                }.font(.system(size: 12.5)).foregroundStyle(DotStyle.muted)
            }
            VStack(spacing: 0) {
                if draft.visual.active {
                    DotVisualChip(visual: draft.visual).padding(.horizontal, 10).padding(.top, 8)
                }
                if draft.options.active || draft.attachment != nil || draft.skill != nil || draft.mcp != nil { selectedTools }
                HStack(spacing: 8) {
                    DotIcon("plus", "Add tools or schedule", active: tools) { tools.toggle() }
                        .popover(isPresented: $tools, arrowEdge: .top) { toolsMenu.preferredColorScheme(.dark) }
                    SpellingDraftEditor(text: $draft.text, placeholder: draft.dictation.isRecording ? "Listening…" : (draft.actions.awaitingSchedule ? "Reply or change the schedule" : draft.mcp != nil ? "Describe the task or paste JSON" : draft.options.placeholder ?? "Send a message"),
                                        checkSpelling: spelling, automaticCorrection: spelling && automatic, fontSize: 14.5,
                                        minLines: 1, maxLines: 5, focused: $draft.focused, onPasteImage: paste, onSubmit: submit)
                        .accessibilityLabel("Send a message to \(dot.name)")
                        .background {
                            Color.clear.contentShape(Rectangle()).onTapGesture { draft.focused = true }
                        }
                    DotIcon(draft.dictation.isRecording ? "stop.circle.fill" : "mic",
                            draft.dictation.isRecording ? "Stop dictation" : "Dictate") { draft.listen() }
                        .foregroundStyle(draft.dictation.isRecording ? dotTint : Color.white)
                    Button {
                        if routing != nil { stopRouting() } else if dot.isRunning { dot.cancel() } else { submit() }
                    } label: {
                        Image(systemName: working ? "stop.fill" : "arrow.up")
                            .font(.system(size: working ? 11 : 15, weight: .semibold))
                            .foregroundStyle(Color.black.opacity(0.86))
                            .frame(width: 29, height: 29).background(dotTint, in: Circle())
                    }.buttonStyle(.plain).disabled(!working && (empty || dot.paused || draft.actions.busy))
                        .opacity(!working && (empty || dot.paused || draft.actions.busy) ? 0.44 : 1)
                        .accessibilityLabel(working ? "Stop task" : "Send message")
                        .keyboardShortcut(.return, modifiers: .command)
                }.padding(.horizontal, 10).padding(.vertical, 8)
            }
            .background(DotStyle.field, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(.white.opacity(draft.focused ? 0.19 : 0.095), lineWidth: 0.7).allowsHitTesting(false))
        }
        .onDisappear { stopRouting() }
        .onChange(of: assistant.groqCredentialID) { draft.visual.clear() }
        .onChange(of: assistant.configuration.provider) { draft.visual.clear() }
        .onChange(of: draft.text) {
            if draft.pendingHomeMessage == nil && draft.text != routingText { stopRouting() }
            skipSuggestion = nil
            deskProposal = nil
        }
        .onChange(of: dot.paused) { if dot.paused { stopRouting() } }
        .onChange(of: draft.pendingHomeMessage, initial: true) {
            guard draft.pendingHomeMessage != nil else { return }
            draft.pendingHomeMessage = nil
            guard !dot.needsSetup, draft.route == nil, store.selectedTab.internalPage == .dot else { return }
            submit()
        }
        .buttonStyle(SettingsActionButtonStyle())
        .sheet(item: $reviewing) { skill in
            DotSkillSheet(skill: skill, dot: dot, cloud: cloud, assistant: assistant, store: store,
                          notebook: notebook, draft: draft)
                .preferredColorScheme(.dark)
        }
    }

    private var selectedTools: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if let skill = draft.skill {
                    Label("/" + skill.name, systemImage: "wand.and.stars")
                } else if let selection = draft.mcp {
                    Label(selection.tool.name, systemImage: "network").lineLimit(1)
                } else if let page = draft.attachment {
                    Label((assistant.usesGroq ? "Cloud · " : "") + page.title, systemImage: "doc.text").lineLimit(1)
                } else if tool != .none {
                    Label(tool.service, systemImage: tool.symbol)
                }
                if draft.options.swarm { Label("Swarm", systemImage: "person.2") }
                Spacer()
                DotIcon("xmark", "Remove all tools") {
                    skipSuggestion = draft.text
                    draft.clearTools()
                    draft.notice = nil
                }
            }.foregroundStyle(dotTint)
            if draft.mcp != nil {
                Text("Your model prepares the arguments. Paste JSON to skip the model. Review before running.")
                    .foregroundStyle(.secondary)
            } else if let skill = draft.skill {
                HStack {
                    Button { reviewing = skill } label: {
                        Label("Sources & tools", systemImage: "plus.circle")
                    }.buttonStyle(SettingsActionButtonStyle())
                    .disabled(dot.isRunning || draft.actions.active || dot.paused)
                    Text(skill.connectedSkill ? "Review before running" : assistant.providerName + " · one reply")
                        .lineLimit(1).foregroundStyle(.secondary)
                }
            } else if tool.searches {
                TextField("Public keywords · leave blank to search your message", text: $draft.options.keywords)
                    .textFieldStyle(.plain).padding(.horizontal, 9).frame(height: 28)
                    .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit(submit)
                Text(draft.options.keywords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "\(tool.service) will receive your message." : "\(tool.service) will receive only the keywords above.")
                    .foregroundStyle(.secondary)
            }
        }.font(.system(size: 12)).padding(.horizontal, 16).padding(.top, 8)
    }

    private var toolsMenu: some View {
        VStack(alignment: .leading, spacing: 1) {
            row("photo", "Attach image…") {
                guard canAttach else { return }
                draft.visual.choose(using: assistant)
                draft.focused = true
            }.disabled(!canAttach)
            if draft.browser.isPresented {
                row("viewfinder", "Attach browser snapshot") {
                    guard canAttach, draft.browser.hasControl, draft.browser.connected,
                          draft.browser.isPresented, let frame = draft.browser.selected?.frame else {
                        draft.notice = "Return control and wait for the browser to load."
                        return
                    }
                    draft.visual.attach(.browser(frame), using: assistant)
                    draft.focused = true
                }.disabled(!canAttach || !draft.browser.hasControl)
            }
            row("safari", "Open \(dot.name)’s browser") { draft.openBrowser() }
            row("terminal", "Agent task…") {
                guard canAttach else { return }
                if DotAgentCommand.prompt(draft.text) == nil { draft.text = "/agent " + draft.text }
                draft.focused = true
            }.disabled(!canAttach)
            Divider().padding(.vertical, 5)
            row("brain", "Memory") { draft.route = .memory }
            row("calendar.badge.plus", "Schedule in chat") { draft.startSchedule() }
        }.padding(9).frame(width: 267)
    }

    private func row(_ icon: String, _ title: String, checked: Bool = false, action: @escaping () -> Void) -> some View {
        AtlasMenuRow(icon: icon, title: title, checked: checked) {
            tools = false
            DispatchQueue.main.async { action() }
        }
    }

    private func submit() {
        guard !store.isPrivate, !empty, !working, deskProposal == nil, !dot.paused, !draft.actions.busy, dot.storageAvailable else { return }
        draft.dictation.stop()
        send()
    }

    private func send(planned: Bool = false) {
        if !planned, let prompt = DotAgentCommand.prompt(draft.text) {
            draft.reader.stop()
            dot.dismissError()
            draft.actions.prepareAgent(prompt, cloud: cloud, draft: draft, isPrivate: store.isPrivate)
            return
        }
        let provider = assistant.configuration.provider
        let credential = assistant.groqCredentialID
        assistant.refreshDotConfiguration()
        guard provider == assistant.configuration.provider, credential == assistant.groqCredentialID else {
            draft.notice = "The assistant changed. Check the selected model before sending."
            return
        }
        if let page = draft.attachment {
            guard draft.attachmentProvider == provider, draft.credential == credential,
                  store.library.canRead(page.url), assistant.configuration.allowsPageContext(for: page.url) else {
                draft.clearTools()
                draft.notice = "Page access or the model changed. Review the excerpt again."
                return
            }
        }
        draft.reader.stop()
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 6_000, !AtlasSearchQuery.looksSensitive(text) else {
            draft.notice = "Use up to 6,000 bytes and leave out keys and passwords."
            return
        }
        if draft.visual.active {
            guard canAttach, let image = draft.visual.payload(for: assistant) else {
                draft.notice = "Check the cloud connection and attach the image again."
                return
            }
            guard dot.send(text.isEmpty ? "Describe this image." : text, canvas: draft.canvas, imageJPEG: image) else { return }
            draft.text = ""
            draft.notice = nil
            draft.clearTools()
            draft.focused = true
            return
        }
        if draft.actions.active && (draft.attachment != nil || draft.options.active || draft.skill != nil || draft.mcp != nil || draft.fromCloud) {
            draft.notice = "Finish or dismiss the current action first."
            return
        }
        draft.notice = nil
        dot.dismissError()
        if !planned, DotMeshCommand.parse(text) != nil {
            guard !store.isPrivate, !draft.fromCloud, draft.attachment == nil, !draft.options.active,
                  draft.skill == nil, draft.mcp == nil, !draft.actions.active else {
                draft.notice = "Send MEN commands on their own in a regular chat."
                return
            }
            guard dot.send(text) else { return }
            draft.text = ""
            draft.focused = true
            return
        }
        if draft.attachment == nil && !draft.options.active && draft.skill == nil && !draft.fromCloud {
            if draft.mcp == nil, !draft.actions.active, let command = DotMemoryCommand.parse(text) {
                if command == .review { draft.route = .memory }
                else if !dot.send(text) { return }
                draft.text = ""
                draft.focused = true
                return
            }
            if !planned, draft.mcp == nil, !draft.actions.active, !text.hasPrefix("/"), skipSuggestion != draft.text {
                if draft.canvas.handle(text, library: dot.canvases, persist: dot.savesHistory,
                                       previous: dot.archivedMessages.last { $0.role == .assistant }?.content) {
                    draft.text = ""
                    return
                }
                if let expression = DotIntelligence.expression(text) {
                    if dot.send(expression, options: .init(tool: .calculator)) { draft.text = "" }
                    return
                }
                let navigation = DotNavigation.parse(text, provider: store.searchProvider, assistantName: dot.name)
                if DotWebSearch.followUp(text) {
                    guard let search = DotWebSearch.lookup(text, previous: dot.suggestedSearch) else {
                        draft.notice = "What public terms should I search for?"
                        return
                    }
                    draft.options = search
                    send(planned: true)
                    return
                }
                let tools = DotToolCatalog.tools(dot.additions)
                let skills = dot.additions.skills
                if !DotPlanner.isRequest(text), DotIntelligence.workspaceRequest(text) || !DotIntelligence.preferBrowser(text, navigation: navigation),
                   DotIntelligence.candidate(text, names: skills.map(\.name) + tools.map(\.tool.name)) {
                    plan(text, skills: skills, tools: tools)
                    return
                }
            }
            if (draft.mcp != nil || draft.actions.active || (!planned && skipSuggestion != draft.text)), (!text.hasPrefix("/") || draft.mcp != nil || draft.actions.active),
               draft.actions.handle(text, dot: dot, cloud: cloud, assistant: assistant, draft: draft, searchProvider: store.searchProvider) {
                guard draft.notice == nil else { return }
                draft.text = ""; draft.clearTools(); draft.focused = true
                return
            }
            if text.hasPrefix("/") {
                let parts = text.dropFirst().split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                guard let name = parts.first, let skill = dot.additions.skills.first(where: { $0.name == name.lowercased() }) else {
                    draft.notice = "Enable a skill in Settings → Dot tools, then type / and its name."
                    return
                }
                draft.skill = skill
                draft.text = parts.count > 1 ? String(parts[1]) : ""
                if draft.text.isEmpty && !skill.connectedSkill { draft.focused = true; return }
            }
        }
        if let skill = draft.skill, skill.connectedSkill {
            reviewing = skill
            return
        }
        guard dot.send(draft.text, options: draft.options, attachment: draft.attachment, skill: draft.skill, canvas: draft.canvas, fromCloud: draft.fromCloud) else { return }
        draft.notice = nil
        draft.text = ""; draft.fromCloud = false; draft.clearTools(); draft.focused = true
    }

    private func stopRouting() {
        routing?.cancel()
        routing = nil
    }

    private func plan(_ text: String, skills: [DotSkill], tools: [DotToolSelection]) {
        let catalog = DotToolCatalog(prompt: text, cloud: assistant.usesGroq, skills: skills, tools: tools)
        let original = draft.text
        routingText = original
        let key = assistant.groqCredentialID
        let provider = assistant.configuration.provider
        routing = Task { @MainActor in
            let choice = (try? await catalog.resolve(with: assistant)) ?? .answer
            guard !Task.isCancelled else { return }
            routing = nil
            guard draft.text == original, provider == assistant.configuration.provider,
                  key == assistant.groqCredentialID, !dot.isRunning, dot.storageAvailable, !dot.paused,
                  draft.route == nil, !draft.actions.active, !draft.fromCloud, draft.mcp == nil,
                  draft.skill == nil, draft.attachment == nil, !draft.options.active else { return }
            switch choice {
            case .answer:
                send(planned: true)
            case .desk(let action):
                guard action.supported(isPrivate: store.isPrivate, website: store.selectedTab.isWebsite) else {
                    draft.notice = "Ask from the side panel on a webpage to use this action."
                    return
                }
                deskProposal = action
            case .research(let options):
                draft.options = options
                if DotWebSearch.permits(options, for: text) {
                    send(planned: true)
                    return
                }
                draft.notice = options.tool.searches ? "Check the public search terms below, then send once." : "Send again to ask two reviewers."
                draft.focused = true
            case .skill(let skill):
                guard dot.additions.skills.contains(skill) else { draft.notice = "That skill changed. Try again."; return }
                draft.skill = skill
                if skill.connectedSkill { reviewing = skill }
                else { draft.notice = "Send again to use /\(skill.name), or remove it to chat." }
            case .mcp(let selection):
                guard dot.additions.server(for: selection) != nil else { draft.notice = "This tool is no longer available."; return }
                draft.mcp = selection
                send(planned: true)
            }
        }
    }
}
