import SwiftUI
import UniformTypeIdentifiers

enum DotLibraryTab: String, CaseIterable {
    case servers = "MCP servers", plugins = "Plugins", skills = "Skills"

    var action: String {
        switch self {
        case .servers: "Add server"
        case .plugins: "Import plugin"
        case .skills: "Import SKILL.md"
        }
    }
}

/// The catalog is part of the current profile’s Settings tab.
/// Only an explicit Use action switches to chat. It never submits the draft.
@MainActor struct DotLibraryView: View {
    let dot: DotStore
    let draft: DotDraft
    @State var tab: DotLibraryTab
    let openChat: () -> Void
    private var library: DotAddons { dot.additions }
    @State private var notice: String?
    @State private var filter = ""
    @State private var editing = false
    @State private var serverName = ""
    @State private var endpoint = ""
    @State private var token = ""
    @State private var pluginName: String?
    @State private var pending: Task<Void, Never>?
    @State private var detail: DotSkill?
    @State private var importing = false
    @State private var importItem: DotPlugin?
    @State private var importSkill: DotSkill?
    @State private var removal: Removal?

    var body: some View {
        content
        .font(.system(size: 13))
        .buttonStyle(SettingsActionButtonStyle())
        .onChange(of: tab) { filter = ""; notice = nil; removal = nil }
        .onDisappear {
            pending?.cancel()
            pending = nil
            token = ""
            importing = false
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes) { result in
            guard case .success(let url) = result else { return }
            readFile(url)
        }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 15) {
            if let message = notice ?? library.error {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if editing {
                card { connection }
            } else if let skill = detail ?? importSkill {
                card { preview(skill) }
            } else if let plugin = importItem {
                card { preview(plugin) }
            } else {
                AtlasSegments(items: DotLibraryTab.allCases.map(\.rawValue), selected: Binding(
                    get: { tab.rawValue },
                    set: { if let value = DotLibraryTab(rawValue: $0) { tab = value } }
                )).disabled(pending != nil)
                toolbar
                if let removal {
                    confirmation(removal)
                } else {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        switch tab {
                        case .skills: skillRows
                        case .plugins: pluginRows
                        case .servers: serverRows
                        }
                    }.disabled(pending != nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search " + tab.rawValue.lowercased(), text: $filter)
                    .textFieldStyle(.plain).disableAutocorrection(true)
                if !filter.isEmpty {
                    ChromeButton(icon: "xmark.circle.fill", label: "Clear search") { filter = "" }
                }
            }
            .padding(.leading, 11).padding(.trailing, 4).frame(height: 32)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            if pending != nil { ProgressView().controlSize(.small) }
            Button {
                notice = nil
                if tab == .servers { connect() } else { importing = true }
            } label: {
                Label(tab.action, systemImage: tab == .servers ? "plus" : "square.and.arrow.down")
            }
            .buttonStyle(SettingsActionButtonStyle(prominent: true))
        }.disabled(!library.ready || pending != nil || removal != nil)
    }

    private func matches(_ text: String) -> Bool { filter.isEmpty || text.localizedCaseInsensitiveContains(filter) }

    @ViewBuilder private var skillRows: some View {
        let skills = library.skills.filter { matches("/" + $0.name + " " + $0.description) }
        caption("Type /name in chat, then choose Sources & tools to review tabs, files, notes and tool results for one reply.")
        if skills.isEmpty {
            empty("wand.and.stars", "No active skills", "Import a SKILL.md file or enable a plugin.")
        }
        ForEach(skills) { skill in
            card {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: "/" + skill.name).fontWeight(.semibold)
                        caption(skill.description)
                    }
                    Spacer()
                    ChromeButton(icon: "info.circle", label: "View instructions") {
                        notice = nil
                        detail = skill
                    }
                    if library.standalone.contains(skill) {
                        ChromeButton(icon: "trash", label: "Remove skill") { removal = .skill(skill) }
                    }
                    Button("Use") { use(.skill(skill)) }
                }
            }
        }
    }

    @ViewBuilder private var pluginRows: some View {
        let plugins = library.plugins.filter { matches($0.name + " " + $0.description) }
        caption("Plugins group skills and optional MCP connections. You choose which tools can run.")
        if plugins.isEmpty { empty("puzzlepiece.extension", "No plugins", "Import a Dot plugin to get started.") }
        ForEach(plugins) { item in
            card {
                HStack {
                    Label(item.name, systemImage: "puzzlepiece.extension").fontWeight(.semibold)
                    Spacer()
                    if library.imported(item) {
                        ChromeButton(icon: "trash", label: "Remove plugin and its connections") { removal = .plugin(item) }
                    }
                    Toggle("Enable \(item.name)", isOn: Binding(
                        get: { library.enabled(item) },
                        set: { enabled in if enabled != library.enabled(item) { library.toggle(item) } }
                    )).toggleStyle(AtlasSwitchStyle(compact: true))
                }
                caption(item.description)
                if library.enabled(item) {
                    ForEach(item.skills) { skill in
                        Button { detail = skill } label: {
                            HStack(spacing: 5) {
                                Text(verbatim: "/" + skill.name)
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                            }
                        }.buttonStyle(.plain).foregroundStyle(Color.accentColor).help("View instructions")
                    }
                    ForEach(item.mcpServers ?? [], id: \.self) { server in
                        HStack {
                            Text(verbatim: server.name)
                            Spacer()
                            if library.servers.contains(where: { $0.endpoint == server.url }) {
                                Button("View server") { tab = .servers }
                            } else {
                                Button("Review connection") { connect(server, plugin: item.name) }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var serverRows: some View {
        let servers = library.servers.filter { server in
            matches(server.name + " " + server.endpoint.absoluteString) ||
                server.tools.contains { matches($0.name + " " + $0.description) }
        }
        if servers.isEmpty {
            empty("server.rack", "No MCP servers", "Add a trusted server to see its tools. You’ll review each action in chat before it runs.")
        } else {
            caption("Choose a tool, describe your request in chat and review the arguments before it runs.")
        }
        ForEach(servers) { server in
            let showAll = matches(server.name + " " + server.endpoint.absoluteString)
            let enabled = library.activeServers.contains(server)
            card {
                HStack {
                    Label(server.name, systemImage: "server.rack").fontWeight(.semibold)
                    Spacer()
                    ChromeButton(icon: "arrow.clockwise", label: "Refresh tools") { discover(server) }.disabled(!enabled)
                    ChromeButton(icon: "trash", label: "Disconnect server") { removal = .server(server) }
                }
                caption(server.endpoint.absoluteString)
                if !enabled { caption("Plugin disabled") }
                else if server.tools.isEmpty { caption("No tools advertised") }
                else {
                    ForEach(server.tools.filter { showAll || matches($0.name + " " + $0.description) }) { tool in
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: tool.name).fontWeight(.medium)
                                caption(tool.description).lineLimit(3)
                            }
                            Spacer()
                            Button("Use") { use(.mcp(.init(serverID: server.id, tool: tool))) }
                        }
                    }
                }
            }
        }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connect an MCP server", systemImage: "server.rack").font(.system(size: 15, weight: .semibold))
            caption("Use a trusted HTTPS or local loopback address. Connecting sends the optional token to this address to list tools. Connection details are encrypted in this profile.")
            field("Server name") { TextField("Name", text: $serverName) }
            field("Endpoint") { TextField("https://example.org/mcp", text: $endpoint) }
            field("Bearer token") { SecureField("Optional", text: $token).privacySensitive() }
            HStack {
                Button("Cancel") {
                    pending?.cancel()
                    pending = nil
                    editing = false
                    token = ""
                    notice = nil
                }
                Spacer()
                if pending != nil { ProgressView().controlSize(.small) }
                Button("Connect") { discover() }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(serverName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || endpoint.isEmpty || pending != nil)
            }
        }
    }

    private func field<Content: View>(_ name: String, @ViewBuilder input: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.system(size: 12, weight: .medium))
            input().textFieldStyle(.plain).disableAutocorrection(true)
                .padding(.horizontal, 11).frame(height: 34)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).strokeBorder(AtlasTheme.line))
                .disabled(pending != nil).accessibilityLabel(name)
        }
    }

    private func connect(_ server: DotPlugin.Server? = nil, plugin: String? = nil) {
        serverName = server?.name ?? ""
        endpoint = server?.url.absoluteString ?? ""
        pluginName = plugin
        token = ""
        notice = nil
        editing = true
    }

    private func discover(_ old: DotServer? = nil) {
        guard pending == nil else { return }
        guard let url = old?.endpoint ?? URL(string: endpoint) else { notice = "Check the server address."; return }
        let secret = old == nil ? (token.isEmpty ? nil : token) : old?.token
        let name = old?.name ?? serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        let owner = old == nil ? pluginName : old?.plugin
        notice = nil
        pending = Task {
            defer { if !Task.isCancelled { pending = nil } }
            do {
                try Task.checkCancellation()
                try DotMCPClient.validate(endpoint: url, token: secret)
                let list = try await DotMCPClient(endpoint: url, token: secret).tools()
                try Task.checkCancellation()
                guard dot.storageAvailable, library.ready else { return }
                try library.save(.init(id: old?.id ?? UUID(), name: name, endpoint: url, token: secret, tools: list, plugin: owner), replacing: old)
                tab = .servers
                filter = ""
                editing = false
                token = ""
            } catch { if !Task.isCancelled { notice = error.localizedDescription } }
        }
    }

    private var importTypes: [UTType] {
        tab == .skills ? [UTType(filenameExtension: "md") ?? .plainText, .plainText] : [.json]
    }

    private func readFile(_ url: URL) {
        let skill = tab == .skills
        pending = Task {
            defer { if !Task.isCancelled { pending = nil } }
            do {
                let item = try await DotLibraryImport.read(url, skill: skill)
                try Task.checkCancellation()
                guard dot.storageAvailable, library.ready else { return }
                switch item {
                case .skill(let skill): importSkill = skill
                case .plugin(let plugin): importItem = plugin
                }
            } catch {
                if !Task.isCancelled { notice = (error as? AssistantError)?.localizedDescription ?? "Couldn’t read the selected file." }
            }
        }
    }

    private func use(_ selection: DotLibraryChoice) {
        guard selection.prepare(draft: draft, dot: dot) else {
            notice = "Check that the tool is enabled and finish any pending action, research or attachment in chat."
            return
        }
        openChat()
    }

    private func preview(_ skill: DotSkill) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "/" + skill.name).font(.system(size: 16, weight: .semibold))
            caption(skill.description)
            Divider()
            Text(verbatim: skill.instructions).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Back") { detail = nil; importSkill = nil; notice = nil }
                Spacer()
                if importSkill != nil {
                    Button("Import skill") {
                        do { try library.install(skill); importSkill = nil; notice = nil; filter = "" }
                        catch { notice = error.localizedDescription }
                    }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                } else {
                    Button("Use in chat") { use(.skill(skill)) }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                }
            }
        }
    }

    private func preview(_ plugin: DotPlugin) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: plugin.name).font(.system(size: 16, weight: .semibold))
            caption(plugin.description)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(plugin.skills) { skill in
                    Divider()
                    Text(verbatim: "/" + skill.name).fontWeight(.semibold)
                    Text(verbatim: skill.instructions).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(plugin.mcpServers ?? [], id: \.self) { caption($0.url.absoluteString) }
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            HStack {
                Button("Back") { importItem = nil; notice = nil }
                Spacer()
                Button("Import plugin") {
                    do { try library.install(plugin); importItem = nil; notice = nil; filter = "" }
                    catch { notice = error.localizedDescription }
                }.buttonStyle(SettingsActionButtonStyle(prominent: true))
            }
        }
    }

    private enum Removal {
        case server(DotServer), skill(DotSkill), plugin(DotPlugin)

        var question: String {
            switch self {
            case .server(let server): "Disconnect \(server.name) and forget its saved token?"
            case .skill(let skill): "Remove /\(skill.name) from this profile?"
            case .plugin(let plugin): "Remove \(plugin.name), its skills and its MCP connections?"
            }
        }
    }

    private func confirmation(_ item: Removal) -> some View {
        card {
            Text(verbatim: item.question).fontWeight(.medium)
            HStack {
                Spacer()
                Button("Cancel") { removal = nil }
                Button("Remove", role: .destructive) {
                    switch item {
                    case .server(let server): library.remove(server)
                    case .skill(let skill): library.remove(skill)
                    case .plugin(let plugin): library.remove(plugin)
                    }
                    removal = nil
                }.buttonStyle(SettingsActionButtonStyle(destructive: true))
            }
        }
    }

    private func empty(_ icon: String, _ title: String, _ message: String) -> some View {
        card {
            VStack(spacing: 10) {
                Image(systemName: filter.isEmpty ? icon : "magnifyingglass")
                    .font(.system(size: 23, weight: .light)).foregroundStyle(.secondary)
                Text(filter.isEmpty ? title : "No matches").font(.system(size: 14, weight: .semibold))
                caption(filter.isEmpty ? message : "Try a different search.")
                    .multilineTextAlignment(.center).frame(maxWidth: 340)
            }.frame(maxWidth: .infinity).padding(.vertical, 24)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AtlasTheme.line).allowsHitTesting(false))
    }
}

enum DotLibraryChoice {
    case skill(DotSkill), mcp(DotToolSelection)

    @MainActor func prepare(draft: DotDraft, dot: DotStore) -> Bool {
        let tools = dot.additions
        guard dot.storageAvailable, tools.ready, !dot.isRunning, !draft.actions.active, !draft.options.active,
              !draft.fromCloud, !draft.visual.active, draft.attachment == nil, draft.pendingHomeMessage == nil else { return false }
        switch self {
        case .skill(let skill):
            guard tools.skills.contains(skill) else { return false }
            draft.clearTools()
            draft.skill = skill
        case .mcp(let choice):
            guard tools.activeServers.contains(where: { $0.id == choice.serverID && $0.tools.contains(choice.tool) }) else { return false }
            draft.clearTools()
            draft.mcp = choice
        }
        draft.focused = true
        return true
    }
}

enum DotLibraryImport: Sendable {
    case skill(DotSkill), plugin(DotPlugin)

    static func read(_ url: URL, skill: Bool) async throws -> Self {
        try Task.checkCancellation()
        let limit = 256 * 1_024
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true else {
            throw AssistantError.api("Choose a regular file.")
        }
        let tooLarge = AssistantError.api("Choose a file up to 256 KB.")
        guard (attributes.fileSize ?? 0) <= limit else { throw tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes = Data()
        while let data = try handle.read(upToCount: limit + 1 - bytes.count), !data.isEmpty {
            try Task.checkCancellation()
            guard bytes.count + data.count <= limit else { throw tooLarge }
            bytes.append(data)
        }
        try Task.checkCancellation()
        if skill {
            guard let raw = String(data: bytes, encoding: .utf8) else { throw AssistantError.api("Choose a UTF-8 SKILL.md file.") }
            return .skill(try DotSkill.markdown(raw))
        }
        return .plugin(try DotPlugin.decode(bytes))
    }
}
