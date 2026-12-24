import SwiftUI

/// Inputs live only in this sheet. Dismissing it discards the excerpts and
/// cancels work. Selecting a skill alone never makes an external request.
@MainActor struct DotSkillSheet: View {
    let skill: DotSkill
    let dot: DotStore
    let cloud: DotCloudStore
    let assistant: AssistantStore
    let store: BrowserStore
    let notebook: AtlasNotebookStore
    let draft: DotDraft
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dotTint) private var tint

    private enum Panel: String, CaseIterable {
        case tabs = "Tabs", pi = "Cloud browser", search = "Search", files = "Local", ci = "GitHub CI", mcp = "MCP"
    }
    @State private var panel = Panel.tabs
    @State private var sources: [DotSkillSource] = []
    @State private var notice: String?
    @State private var review: DotSkillRun?
    @State private var question = ""
    @State private var address = ""
    @State private var links: [URL] = []
    @State private var terms = ""
    @State private var repository = ""
    @State private var service = AtlasResearchTool.web
    @State private var pickingNote = false
    @State private var editing: UUID?
    @State private var work: Task<Void, Never>?
    @State private var activity: String?
    @State private var mcp: DotToolSelection?
    @State private var arguments = ""
    @State private var toolReview: DotActions.Review?

    private var available: Bool {
        !store.isPrivate && dot.storageAvailable && !dot.paused && !dot.isRunning &&
        !draft.actions.active && !draft.fromCloud && draft.skill == skill && dot.additions.skills.contains(skill)
    }
    private var full: Bool { sources.count >= DotSkillRun.maximumSources }
    private var busy: Bool { work != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("/" + skill.name, systemImage: "wand.and.stars")
                    .font(.system(size: 20, weight: .semibold))
                Spacer()
                Text(review == nil ? "\(sources.count) of \(DotSkillRun.maximumSources) sources" : assistant.providerName)
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let review {
                preview(review)
            } else {
                Text(skill.description).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("What should Dot do?", text: $question, axis: .vertical)
                            .lineLimit(2...5).textFieldStyle(.plain).padding(12).background(field)
                        AtlasSegments(items: Panel.allCases.map(\.rawValue), selected: Binding(
                            get: { panel.rawValue },
                            set: { panel = Panel(rawValue: $0) ?? .tabs; notice = nil; toolReview = nil }
                        ))
                        Group {
                            switch panel {
                            case .tabs: tabsPanel
                            case .pi: piPanel
                            case .search: searchPanel
                            case .files: localPanel
                            case .ci: ciPanel
                            case .mcp: mcpPanel
                            }
                        }.disabled(full)
                        if full { Text("Remove a source to add another.").foregroundStyle(.secondary) }
                        if !sources.isEmpty {
                            Divider()
                            ForEach($sources) { $source in
                                sourceRow($source)
                            }
                        }
                    }.padding(.horizontal, 2).padding(.bottom, 8)
                }.disabled(busy || !available)
            }
            if !available { Text("This skill is unavailable. Close this sheet and check your profile or active task.").foregroundStyle(.secondary) }
            else if let activity { HStack { ProgressView().controlSize(.small); Text(activity) } }
            else if let notice { Text(verbatim: notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            Divider()
            HStack {
                Button("Cancel") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let review {
                    Button("Back") { self.review = nil; notice = nil }
                    Button("Send once") { send(review) }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true)).disabled(!available)
                } else {
                    Button("Review with \(assistant.providerName)") { prepare() }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true))
                        .disabled(!available || busy || toolReview != nil)
                }
            }
        }
        .font(.system(size: 13.5)).buttonStyle(SettingsActionButtonStyle())
        .padding(22).frame(width: 610, height: 540)
        .background(DotStyle.bubble)
        .sheet(isPresented: $pickingNote) {
            DotSkillNotebookPicker(notebook: notebook) { title, text in
                append([.init(.note, label: title, text: text)])
            }.preferredColorScheme(.dark)
        }
        .onAppear(perform: configure)
        .onDisappear { stop() }
        .onChange(of: available) { if !available { stop(); dismiss() } }
        .onChange(of: assistant.configuration.provider) { stop(); dismiss() }
        .onChange(of: assistant.groqCredentialID) { stop(); dismiss() }
    }

    private var field: some View {
        RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius).fill(Color.primary.opacity(0.052))
    }

    private func configure() {
        question = draft.text
        guard skill.connectedSkill else { return }
        switch skill.name {
        case "browse":
            panel = .pi
            if let url = AddressResolver.directURL(question), DotSkillBrowserPage.allowed(url) {
                address = question
                question = "Summarise this page and cite its key claims."
            }
        case "research":
            panel = .search
            terms = (try? AtlasSearchQuery.validate(question)) ?? ""
        case "github-ci":
            panel = .ci
            if AtlasSearchQuery.repository(question) != nil {
                repository = question
                question = "Which job failed and what should I check next?"
            }
        case "transcribe", "notebook", "pdf", "meeting-prep": panel = .files
        default: break
        }
        if question.isEmpty {
            switch skill.name {
            case "research": question = "Compare these sources and cite the evidence for each finding."
            case "transcribe": question = "Clean up the transcript without changing the wording."
            case "github-ci": question = "Identify the earliest failing step and suggest a check."
            default: question = skill.description
            }
        }
    }

    private func sourceRow(_ source: Binding<DotSkillSource>) -> some View {
        let item = source.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: item.kind.rawValue + " · " + item.label).lineLimit(1)
                Spacer()
                if item.kind == .audio {
                    DotIcon("doc.on.doc", "Copy local transcript") {
                        NSPasteboard.general.clearContents()
                        if NSPasteboard.general.setString(item.text, forType: .string) { notice = "Copied the local transcript." }
                    }
                }
                DotIcon("pencil", "Edit excerpt") { editing = editing == item.id ? nil : item.id }
                DotIcon("xmark", "Remove source") { sources.removeAll { $0.id == item.id } }
            }
            if let url = item.citation?.publicURL {
                Text(verbatim: url.absoluteString).font(.caption).foregroundStyle(tint).lineLimit(2).textSelection(.enabled)
            }
            if editing == item.id {
                TextEditor(text: source.text).scrollContentBackground(.hidden).frame(height: 116)
                    .onChange(of: source.wrappedValue.text) {
                        if source.wrappedValue.text.utf8.count > 32_768 {
                            source.wrappedValue.text = AppleTextBudget.prefix(source.wrappedValue.text, bytes: 32_768)
                        }
                    }
            } else {
                Text(verbatim: String(item.text.prefix(320))).lineLimit(2).foregroundStyle(.secondary)
            }
        }.padding(11).background(field)
    }

    @ViewBuilder private var tabsPanel: some View {
        let tabs = store.tabs.filter { $0.isWebsite && $0.webView != nil }
        Text("Read an open tab in this window. Only visible-to-Dot pages are eligible. Tab addresses stay on this Mac.")
            .foregroundStyle(.secondary)
        if tabs.isEmpty { Text("No loaded web tabs. Open a page first.").foregroundStyle(.secondary) }
        ForEach(tabs) { tab in
            AtlasMenuRow(icon: "macwindow", title: tab.title, disclosure: "plus") {
                start("Reading the selected tab…") {
                    let source = try await DotSkillTools.tab(tab, store: store, assistant: assistant)
                    append([source])
                }
            }.disabled(!store.library.canRead(tab.url) || !assistant.configuration.allowsPageContext(for: tab.url))
        }
    }

    @ViewBuilder private var localPanel: some View {
        AtlasMenuRow(icon: "book.closed", title: "Choose a Notebook page", disclosure: "chevron.right") { pickingNote = true }
        AtlasMenuRow(icon: "doc.text", title: "Read text, code, PDF or Office files…", disclosure: "chevron.right") { pickFile(false) }
        AtlasMenuRow(icon: "waveform", title: "Transcribe a recording on this Mac…", disclosure: "chevron.right") { pickFile(true) }
        Text("Select text to keep or edit in the source list. Only reviewed text goes to your model. Save the reply to Notebook or PDF from its message.")
            .foregroundStyle(.secondary)
    }

    private func pickFile(_ audio: Bool) {
        start(audio ? "Transcribing on this Mac…" : "Reading file…") {
            guard let file = try await DotSkillFiles.pick(audio: audio) else { return }
            append([.init(file.kind == .transcript ? .audio : .file,
                          label: file.name + (file.truncated ? " · excerpt" : ""), text: file.text)])
        }
    }

    @ViewBuilder private var piPanel: some View {
        Text("Send this public HTTPS address to a temporary, read-only browser session in Dot Cloud. No sign-in or site scripts. Up to 3,600 bytes of page text.")
            .foregroundStyle(.secondary)
        HStack {
            input("https://example.com", text: $address)
            Button("Read in cloud browser") { readPi() }
        }
        ForEach(links, id: \.self) { link in
            AtlasMenuRow(icon: "link", title: link.absoluteString, disclosure: "arrow.up.left") { address = link.absoluteString }
        }
    }

    private func readPi() {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              DotSkillBrowserPage.allowed(url), let owner = cloud.browserOwner else {
            notice = "Connect to Dot Cloud, allow network access and enter a public HTTPS address."
            return
        }
        let browser = draft.browser
        let allowed: @MainActor @Sendable () -> Bool = { [weak store, weak assistant, weak cloud, weak browser] in
            guard let store, let assistant, cloud?.browserOwner == owner, browser?.hasControl == true else { return false }
            return store.library.canRead(url.absoluteString) && assistant.configuration.allowsPageContext(for: url.absoluteString)
        }
        start("Reading the page in Dot Cloud…") {
            guard allowed() else { throw AssistantError.api("Check page visibility and return browser control to Dot first.") }
            let page = try await browser.readForSkill(url, cloud: cloud)
            try Task.checkCancellation()
            links = Array(page.links.prefix(4))
            let ref = ResearchSource(title: AtlasSearchHit.clean(page.title, limit: 160), url: page.url)
            append([.init(.pi, label: page.title, text: page.text, citation: ref, checkAccess: allowed)])
        }
    }

    @ViewBuilder private var searchPanel: some View {
        let services: [AtlasResearchTool] = [.web, .github, .wikipedia]
        AtlasSegments(items: services.map(\.service), selected: Binding(
            get: { service.service }, set: { name in service = services.first { $0.service == name } ?? .web }
        )).frame(maxWidth: 360)
        HStack {
            input("Public keywords", text: $terms)
            Button("Search") {
                let target = service
                start("Searching \(target.service)…") {
                    let query = try AtlasSearchQuery.validate(terms)
                    let clients = try assistant.dotClients(provider: assistant.configuration.provider, keyID: assistant.groqCredentialID)
                    let hits = try await clients.search.search(tool: target, query: query)
                    try Task.checkCancellation()
                    let results = hits.prefix(min(3, DotSkillRun.maximumSources - sources.count))
                    guard !results.isEmpty else { throw AssistantError.api("No results. Try different keywords.") }
                    append(results.map { .init(.web, label: $0.source.title, text: $0.excerpt, citation: $0.source) })
                }
            }
        }
        Text("Only these keywords go to \(service.service). Review up to three results per search.").foregroundStyle(.secondary)
    }

    @ViewBuilder private var ciPanel: some View {
        Text("Ask GitHub for the latest failed public workflow and its failed steps. For private projects, add a redacted log under Local or use a connected MCP tool.")
            .foregroundStyle(.secondary)
        HStack {
            input("owner/repository", text: $repository)
            Button("Check GitHub") {
                start("Checking GitHub Actions…") {
                    let hit = try await AtlasSearchService().failedWorkflow(repository)
                    append([.init(.ci, label: hit.source.title, text: hit.excerpt, citation: hit.source)])
                }
            }
        }
    }

    private func input(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text).textFieldStyle(.plain).padding(10).background(field)
    }

    @ViewBuilder private var mcpPanel: some View {
        if let pending = toolReview {
            Text(verbatim: "\(pending.selection.tool.name) · \(pending.endpoint.absoluteString)").fontWeight(.semibold).textSelection(.enabled)
            Text(verbatim: pending.arguments).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            Text("This server will receive these arguments and may change data. The result stays here until you approve the model request.").foregroundStyle(.secondary)
            HStack {
                Button("Edit") { arguments = pending.arguments; toolReview = nil }
                Spacer()
                Button("Run once") { run(pending) }.buttonStyle(SettingsActionButtonStyle(prominent: true))
            }
        } else if let selection = mcp {
            HStack {
                Text(verbatim: selection.tool.name).fontWeight(.semibold)
                Spacer()
                Button("Change tool") { mcp = nil; arguments = "" }
            }
            Text(verbatim: selection.tool.description).lineLimit(4).foregroundStyle(.secondary)
            TextField("Describe the operation or enter JSON", text: $arguments, axis: .vertical)
                .lineLimit(2...6).textFieldStyle(.plain).padding(10).background(field)
            Text("A description and the tool schema go to \(assistant.providerName) to draft arguments. JSON skips that step. No sources are included.").foregroundStyle(.secondary)
            Button("Review arguments") {
                start("Preparing arguments…") {
                    guard let endpoint = dot.additions.server(for: selection)?.endpoint else { throw DotMCPError.changed }
                    let args = try await DotSkillTools.arguments(arguments, tool: selection.tool, assistant: assistant)
                    try Task.checkCancellation()
                    guard dot.additions.server(for: selection)?.endpoint == endpoint else { throw DotMCPError.changed }
                    toolReview = .init(selection: selection, endpoint: endpoint, arguments: args)
                }
            }
        } else {
            let servers = dot.additions.activeServers
            if servers.isEmpty { Text("Connect an MCP server in Settings → Dot tools first.").foregroundStyle(.secondary) }
            ForEach(servers) { server in
                Text(verbatim: server.name).foregroundStyle(.secondary)
                ForEach(server.tools) { tool in
                    AtlasMenuRow(icon: "network", title: tool.name, disclosure: "chevron.right") {
                        mcp = .init(serverID: server.id, tool: tool)
                    }
                }
            }
        }
    }

    private func run(_ pending: DotActions.Review) {
        guard toolReview != nil, !busy else { return }
        toolReview = nil
        start("Running \(pending.selection.tool.name)…") {
            let source = try await dot.additions.callForSkill(pending)
            append([source])
            mcp = nil
            arguments = ""
        }
    }

    private func append(_ additions: [DotSkillSource]) {
        guard !Task.isCancelled, available else { return }
        let valid = additions.filter { (try? $0.validate()) != nil }
        if valid.count != additions.count { notice = "Skipped an empty, sensitive or inaccessible source." }
        sources += valid.prefix(DotSkillRun.maximumSources - sources.count)
    }

    private func start(_ label: String, execute: @escaping @MainActor () async throws -> Void) {
        guard !busy, available, !full else { return }
        notice = nil
        activity = label
        work = Task { @MainActor in
            do {
                try Task.checkCancellation()
                guard available else { throw CancellationError() }
                try await execute()
            } catch {
                if !Task.isCancelled {
                    notice = (error as? AssistantError)?.localizedDescription ?? (error as? DotMCPError)?.localizedDescription
                        ?? "The operation was interrupted. Check its result before retrying."
                }
            }
            if !Task.isCancelled { activity = nil; work = nil }
        }
    }

    private func stop() {
        work?.cancel()
        work = nil
        activity = nil
    }

    private func prepare() {
        guard available, !busy else { return }
        if question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notice = "Add a question before reviewing."
            return
        }
        notice = nil
        do {
            review = try DotSkillRun(skill: skill, question: question, sources: sources,
                                     provider: assistant.configuration.provider, credential: assistant.groqCredentialID,
                                     effort: DotIntelligence.effort(for: question))
        } catch { notice = error.localizedDescription }
    }

    @ViewBuilder private func preview(_ run: DotSkillRun) -> some View {
        Text(run.trimmed ? "Some sources are shortened to fit. Only the text below goes to the model." :
                "Check the instructions and excerpts before sending this one request.")
            .foregroundStyle(.secondary)
        ScrollView {
            Text(verbatim: run.prompt).textSelection(.enabled).lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }.background(field)
        if let receipt = run.receipt {
            Text("The reply includes \(receipt.sources.count) public source links. Chat history settings apply.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func send(_ run: DotSkillRun) {
        guard available, dot.send(run.question, skill: skill, skillRun: run, canvas: draft.canvas) else {
            notice = dot.error ?? "The skill is unavailable. Review it again."
            return
        }
        draft.text = ""
        draft.clearTools()
        draft.focused = true
        dismiss()
    }
}
