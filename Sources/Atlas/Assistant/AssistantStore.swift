import Foundation
import Observation

private struct GroqCredential: Codable {
    let id: UUID
    let key: String
}

extension Notification.Name {
    static let atlasProviderChanged = Notification.Name("Atlas.ProviderChanged")
}

@MainActor @Observable
final class AssistantStore {
    var workspaceRoute: WorkspaceRoute?
    var messages: [AssistantMessage] = []
    var draft = ""
    var mode: AssistantMode = .chat
    var error: String?
    private(set) var isSending = false
    private(set) var progressText: String?
    private(set) var conversations: [AssistantConversation] = []
    private(set) var memories: [BrowserMemory] = []
    private(set) var contextTrimNote: String?
    private(set) var storageError: String?
    private(set) var storageAvailable = false
    private var availabilityRevision = 0

    // Each browser window owns an AssistantStore. Unsaved edits never enter
    // the Codable settings, chat transcript or prompts sent to the model.
    struct ReplyDraft: Equatable {
        let original: AssistantReplySettings
        let edited: AssistantReplySettings
    }
    private var replyDrafts: [AssistantProvider: ReplyDraft] = [:]

    private(set) var groqCredentialID: UUID?
    #if os(macOS)
    private(set) var groqUsage: GroqUsageStore?
    #endif
    var groqConfigured: Bool { groqCredentialID != nil && storageAvailable }
    var usesGroq: Bool { configuration.provider == .groq }
    var providerName: String { configuration.provider.title }
    var providerAvailability: AssistantProviderAvailability {
        _ = availabilityRevision
        if usesGroq {
            return groqConfigured ? .available : .unavailable("Connect a cloud API key in settings or switch to Apple Intelligence.")
        }
        return appleClient.availability
    }
    var canSend: Bool { providerAvailability.isAvailable && !isSending }
    var userFacingStatus: String {
        providerAvailability.reason ?? (usesGroq
            ? "Your cloud provider receives your message, reply preferences and last cloud exchange. Connected pages can include text or a snapshot for visual questions."
            : "Runs on this device with Apple Intelligence.")
    }

    var configuration: AssistantConfiguration {
        didSet {
            if !isReloading { persistConfigurationChanges(from: oldValue) }
            if configuration.provider != oldValue.provider {
                providerDidChange()
            }
            let tightened = oldValue.pageContextEnabled && !configuration.pageContextEnabled
                || oldValue.browserMemoriesEnabled && !configuration.browserMemoriesEnabled
                || !configuration.disabledContextHosts.isSubset(of: oldValue.disabledContextHosts)
            if tightened || (oldValue.saveConversationHistory && !configuration.saveConversationHistory) {
                discardReplyDrafts()
            }
            if tightened, isSending { cancel() }
            if !isReloading, oldValue.saveConversationHistory && !configuration.saveConversationHistory { removeSavedChats() }
        }
    }

    var browserToolHandler: (@MainActor (String, String) async throws -> String)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private let appleClient: any AppleAssistantResponding
    @ObservationIgnored private let groqClient: any AppleAssistantResponding
    @ObservationIgnored private let searchClient: any AtlasSearchProviding
    // Live follow-ups only. A reopened archive, a page answer or a local chat
    // can never become a cloud prompt simply because the provider changed.
    @ObservationIgnored private var recentGroqPair: [AssistantMessage] = []
    @ObservationIgnored private var conversationProvider: AssistantProvider?
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    #if os(macOS)
    @ObservationIgnored weak var directChatDot: DotStore?
    @ObservationIgnored private var directPair: (answer: UUID, revision: UUID, provider: AssistantProvider, key: UUID?)?
    #endif
    @ObservationIgnored private var activeRunID: UUID?
    @ObservationIgnored private var conversationID = UUID()
    @ObservationIgnored private var historyResetToken: String?
    @ObservationIgnored private var isReloading = false

    init(defaults: UserDefaults = .standard, vault: EncryptedVault? = nil,
         appleClient: (any AppleAssistantResponding)? = nil, groqClient: (any AppleAssistantResponding)? = nil,
         searchClient: any AtlasSearchProviding = AtlasSearchService()) {
        self.defaults = defaults
        let storage = vault ?? .shared
        self.vault = storage
        self.searchClient = searchClient
        self.groqClient = groqClient ?? GroqAssistantClient {
            guard let key = try storage.read(GroqCredential.self, key: "assistant-groq-credential")?.key else {
                throw AssistantError.api("Connect a cloud API key in settings.")
            }
            return key
        }
        self.appleClient = appleClient ?? AppleAssistantClient()
        configuration = AssistantConfiguration()
        historyResetToken = defaults.string(forKey: "Atlas.assistant.historyReset")
        reloadArchives()
    }

    func reloadConfiguration() {
        availabilityRevision &+= 1
        synchronizePrivacyState()
    }

    func showWorkspace(saving message: AssistantMessage? = nil) {
        guard !isSending else { return }
        reloadConfiguration()
        if let message, message.role == .assistant, !message.isStreaming, !message.content.isEmpty {
            let question = messages.prefix { $0.id != message.id }.last { $0.role == .user }?.content
            workspaceRoute = .save(message, question: question)
        } else {
            workspaceRoute = WorkspaceRoute()
        }
    }

    func makeWorkspace() -> AssistantWorkspace {
        AssistantWorkspace(assistant: self, library: WorkspaceLibrary(vault: vault), apple: appleClient,
                           groq: groqClient, search: searchClient)
    }

    #if os(macOS)
    // Dot shares this profile's configured clients and usage ledger. It owns
    // its own conversation and never mutates an open Ask Atlas session.
    func dotClients(provider: AssistantProvider, keyID: UUID?) throws
        -> (model: any AppleAssistantResponding, search: any AtlasSearchProviding) {
        try validateWorkspace(provider: provider, keyID: keyID)
        return (provider == .groq ? groqClient : appleClient, searchClient)
    }
    #endif

    // Re-check the encrypted record at each request boundary, including
    // after a public lookup, in case a different window replaced the key.
    func validateWorkspace(provider: AssistantProvider, keyID: UUID?) throws {
        try Task.checkCancellation()
        guard storageAvailable, vault.state == .ready, !isSending,
              configuration.provider == provider,
              (try vault.read(AssistantConfiguration.self, key: "assistant-configuration") ?? configuration).provider == provider
        else { throw CancellationError() }
        if provider == .groq {
            guard let keyID, keyID == groqCredentialID,
                  try vault.read(GroqCredential.self, key: "assistant-groq-credential")?.id == keyID
            else { throw CancellationError() }
        }
    }

    func insertWorkspaceDraft(_ text: String) {
        guard !isSending else { return }
        mode = .chat
        draft = draft.isEmpty ? text : draft + "\n\n" + text
    }

    private static func looksLikeKey(_ text: String) -> Bool {
        text.range(of: #"gsk_[a-zA-Z0-9_-]{16,}"#, options: .regularExpression) != nil
    }

    private func providerDidChange() {
        if isSending { cancel() }
        recentGroqPair = []
        if usesGroq { mode = .chat }
        error = nil
        contextTrimNote = nil
    }

    private func updateCredentialID(_ id: UUID?) {
        guard groqCredentialID != id else { return }
        discardReplyDrafts()
        groqCredentialID = id
        #if os(macOS)
        groqUsage = GroqUsageStore.connect(credentialID: id, vault: vault)
        (groqClient as? GroqAssistantClient)?.usageStore = groqUsage
        #endif
        if usesGroq { providerDidChange() }
    }

    func selectProvider(_ provider: AssistantProvider) {
        synchronizePrivacyState()
        guard storageAvailable, provider == .apple || groqConfigured else { return }
        configuration.provider = provider
        NotificationCenter.default.post(name: .atlasProviderChanged, object: vault)
    }

    func chooseEffort(_ effort: ReasoningEffort) {
        guard !isSending, usesGroq, storageAvailable else { return }
        configuration.reasoningEffort = effort
        NotificationCenter.default.post(name: .atlasProviderChanged, object: vault)
    }

    func replyDraft(for provider: AssistantProvider) -> ReplyDraft? {
        guard provider == configuration.provider, storageAvailable, vault.state == .ready else { return nil }
        return replyDrafts[provider]
    }

    func editReplies(_ settings: AssistantReplySettings, for provider: AssistantProvider) {
        guard provider == configuration.provider, storageAvailable, vault.state == .ready else { return }
        let original = replyDrafts[provider]?.original ?? configuration.currentReplies
        replyDrafts[provider] = settings == original ? nil : ReplyDraft(original: original, edited: settings)
    }

    func discardReplyDrafts(for provider: AssistantProvider? = nil) {
        if let provider { replyDrafts[provider] = nil } else { replyDrafts.removeAll() }
    }

    func saveReplySettings(_ settings: AssistantReplySettings, for provider: AssistantProvider,
                           replacing previous: AssistantReplySettings) throws {
        if let issue = settings.validationIssue { throw AssistantError.api(issue) }
        let pending = replyDraft(for: provider)
        let key = groqCredentialID
        synchronizePrivacyState()
        guard storageAvailable else { throw AssistantError.api("Unlock this profile to change replies.") }
        guard provider == configuration.provider, previous == configuration.currentReplies,
              key == groqCredentialID, pending == replyDraft(for: provider) else {
            throw AssistantError.api("The provider or preferences changed in another window. Check the current settings and try again.")
        }
        var clean = settings
        clean.instructions = clean.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.currentReplies = clean
        guard storageAvailable else { throw AssistantError.api("Couldn’t save your reply preferences.") }
        discardReplyDrafts(for: provider)
        NotificationCenter.default.post(name: .atlasProviderChanged, object: vault)
    }

    func connectGroq(_ input: String, validate: @MainActor (String) async throws -> Void = { value in
        try await GroqAssistantClient(apiKey: { value }).validateKey()
    }) async throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("gsk_"), (20...1024).contains(key.utf8.count),
              key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AssistantError.api("Paste a cloud API key starting with gsk_.")
        }
        let before = groqCredentialID
        guard storageAvailable else { throw AssistantError.api("Unlock this profile to connect a cloud account.") }
        try await validate(key)
        try Task.checkCancellation()
        let saved = GroqCredential(id: UUID(), key: key)
        guard try vault.read(GroqCredential.self, key: "assistant-groq-credential")?.id == before else {
            throw AssistantError.api("Your cloud key changed in another window. Try again.")
        }
        try vault.write(saved, key: "assistant-groq-credential")
        updateCredentialID(saved.id)
        selectProvider(.groq)
        guard storageAvailable && usesGroq else { throw AssistantError.api("Unlock this profile and select the cloud model again.") }
    }

    func disconnectGroq() throws {
        guard try vault.read(GroqCredential.self, key: "assistant-groq-credential")?.id == groqCredentialID else {
            reloadConfiguration()
            throw AssistantError.api("The cloud key changed. Check the profile and try again.")
        }
        guard storageAvailable else { throw AssistantError.api("Unlock this profile to remove the cloud key.") }
        try vault.remove(key: "assistant-groq-credential")
        updateCredentialID(nil)
        selectProvider(.apple)
    }

    func send(prompt: String, context: PageContext? = nil, expectedProvider: AssistantProvider? = nil,
              sharePageWithGroq: Bool = false, containsSelectedWriting: Bool = false,
              research: ResearchOptions = .init(), preserveDraft: Bool = false,
              automaticEffort: Bool = false, imageJPEG: Data? = nil,
              validateSource: (@MainActor @Sendable () throws -> Void)? = nil) async {
        let provider = expectedProvider ?? configuration.provider
        let credentialID = groqCredentialID
        synchronizePrivacyState()
        guard provider == configuration.provider, provider != .groq || credentialID == groqCredentialID else {
            error = "The assistant changed. Check the selected model and send again."
            return
        }
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isSending, !Task.isCancelled else { return }
        guard providerAvailability.isAvailable else { error = providerAvailability.reason; return }
        guard !Self.looksLikeKey(prompt) else {
            error = "This message may contain a cloud API key. Enter keys only in settings."
            return
        }
        #if os(macOS)
        let turnEffort = automaticEffort ? (research.swarm ? .high : DotIntelligence.effort(for: prompt)) : configuration.reasoningEffort
        #else
        let turnEffort = configuration.reasoningEffort
        #endif
        if imageJPEG != nil, !usesGroq || research.active || mode != .chat || !storageAvailable {
            error = "Use Cloud chat without tools for images."
            return
        }
        var query: String?
        if research.active {
            guard usesGroq, mode == .chat else { error = "Choose the cloud model to use research tools."; return }
            do {
                query = try research.validatedQuery(prompt: prompt, includesPage: context != nil || sharePageWithGroq || containsSelectedWriting)
                if research.tool == .calculator {
                    let result = try AtlasCalculator.calculate(prompt)
                    recentGroqPair = []
                    if messages.isEmpty { conversationProvider = provider }
                    else if conversationProvider != provider { conversationProvider = nil }
                    messages.append(AssistantMessage(role: .user, content: prompt))
                    messages.append(AssistantMessage(role: .assistant, content: result,
                        research: .init(tool: .calculator, sources: [], swarm: false)))
                    error = nil; draft = ""; contextTrimNote = nil
                    persistConversation()
                    return
                }
            } catch { self.error = error.localizedDescription; return }
        }
        // Keep formatting defaults out of public lookup terms, agent tools,
        // specialist prompts and the question recorded in chat history.
        let personalize = mode == .chat && !research.active && storageAvailable
        let modelPrompt = personalize ? configuration.currentReplies.applying(to: prompt) : prompt
        #if os(macOS)
        // Page, image, writing, agent and tool prompts never inherit personal notes.
        let direct = automaticEffort && personalize && !preserveDraft && !containsSelectedWriting &&
            context == nil && !sharePageWithGroq && imageJPEG == nil
        let dot = direct ? directChatDot : nil
        let memory = dot?.memoryContext(in: vault, provider: provider, credential: credentialID)
        #endif
        if usesGroq {
            guard mode == .chat else { error = "Switch to Apple Intelligence to use Agent mode."; return }
            guard modelPrompt.utf8.count <= min(GroqAssistantClient.maxPromptBytes, 6_950 - turnEffort.responseTokens) else {
                error = "Shorten the message or your reply preferences to fit the free plan limits."; return
            }
            if context != nil || sharePageWithGroq {
                guard sharePageWithGroq, let context, configuration.allowsPageContext(for: context.url),
                      !context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !Self.looksLikeKey(context.text) else {
                    error = "This page couldn’t be shared. Check its visibility and remove any API keys."; return
                }
            }
        } else if modelPrompt.count > 2_000 || modelPrompt.utf8.count > 6_000 {
            error = "Shorten your request or reply preferences for Apple's on-device model. Page excerpts are attached separately."
            return
        }
        if mode == .agent {
            guard storageAvailable else { error = storageError ?? "Unlock encrypted browsing data before using the research agent."; return }
            guard configuration.pageContextEnabled else { error = "Enable page context in Settings to use the research agent."; return }
            guard browserToolHandler != nil else { error = AssistantError.noBrowserTools.localizedDescription; return }
        }
        error = nil
        if !preserveDraft { draft = "" }
        contextTrimNote = nil
        isSending = true
        progressText = usesGroq && turnEffort == .high ? "Thinking deeply…" : "Thinking…"
        let runID = UUID()
        activeRunID = runID
        let allowedContext = context.flatMap { storageAvailable && configuration.allowsPageContext(for: $0.url) ? $0.sanitizedForAssistant : nil }
        var history = usesGroq ? (research.active || imageJPEG != nil ? [] : recentGroqPair) : messages
        #if os(macOS)
        // An answer can quote a private note. Limit continuity to the last
        // successful direct pair on this connection and memory revision.
        if directChatDot != nil || directPair != nil {
            if let memory, let pair = directPair, history.last?.id == pair.answer,
               memory.revision == pair.revision, memory.provider == pair.provider,
               memory.credential == pair.key {
                history = Array(history.suffix(2))
            } else { history = [] }
            directPair = nil
        }
        #endif
        recentGroqPair = []
        if messages.isEmpty { conversationProvider = provider }
        else if conversationProvider != provider { conversationProvider = nil }
        var request = AppleAssistantRequest(prompt: modelPrompt, history: history, context: allowedContext,
            memories: !usesGroq && storageAvailable && configuration.browserMemoriesEnabled ? memories.filter { configuration.allowsPageContext(for: $0.url) } : [], agent: mode == .agent)
        request.effort = turnEffort
        request.imageJPEG = imageJPEG
        #if os(macOS)
        request.fastConversation = automaticEffort && usesGroq && mode == .chat && context == nil && !containsSelectedWriting &&
            !research.active && turnEffort == .low
        #endif
        request.validate = { [weak self] in
            guard let self else { throw CancellationError() }
            try validateRun(runID)
            try validateSource?()
            #if os(macOS)
            if let memory, dot?.memoryRevision != memory.revision { throw CancellationError() }
            #endif
            if let allowedContext, !configuration.allowsPageContext(for: allowedContext.url) { throw CancellationError() }
        }
        messages.append(AssistantMessage(role: .user, content: prompt, contextTitle: allowedContext?.title ?? (imageJPEG == nil ? nil : "Image")))
        requestTask = Task { @MainActor [weak self] in
            #if os(macOS)
            if let memory, !memory.notes.isEmpty {
                let ranked = await DotRecall.shared.matches(memory.notes, question: prompt)
                let limit = provider == .groq ? min(GroqAssistantClient.maxPromptBytes, 6_950 - turnEffort.responseTokens) : 1_700
                if dot?.memoryRevision == memory.revision {
                    request.prompt = DotRunner.memoryPrefix(memory.notes, question: prompt, base: modelPrompt,
                        byteLimit: limit, groq: provider == .groq, ranked: ranked) + modelPrompt
                }
            }
            #endif
            await self?.perform(runID: runID, request: request, provider: provider, containsSelectedWriting: containsSelectedWriting,
                                research: research, query: query) {
                #if os(macOS)
                if let memory, let dot, memory.revision == dot.memoryRevision, let answer = self?.messages.last?.id {
                    if self?.configuration.saveConversationHistory == true { dot.learn(from: prompt, context: memory) }
                    self?.directPair = (answer, dot.memoryRevision, memory.provider, memory.credential)
                }
                #endif
            }
        }
        await requestTask?.value
    }

    func cancel() { synchronizeHistoryReset(); stopRequest(persist: true) }
    func reset() {
        cancel()
        recentGroqPair = []
        messages.removeAll()
        conversationID = UUID()
        draft = ""
        error = nil
        contextTrimNote = nil
    }
    func openConversation(_ conversation: AssistantConversation) {
        cancel()
        recentGroqPair = []
        conversationProvider = conversation.provider
        conversationID = conversation.id
        messages = conversation.messages
        error = nil
        contextTrimNote = nil
    }
    func deleteConversation(_ id: UUID) {
        synchronizePrivacyState()
        guard storageAvailable else { return }
        if id == conversationID { reset() }
        let updated = conversations.filter { $0.id != id }
        if write(updated, record: "assistant-conversations") { conversations = updated }
    }
    func clearConversationHistory() {
        guard storageAvailable else { return }
        do {
            try vault.remove(key: "assistant-conversations")
            stopRequest(persist: false)
            discardReplyDrafts()
            recentGroqPair = []
            messages.removeAll(); conversations.removeAll(); conversationID = UUID()
            historyResetToken = UUID().uuidString
            defaults.set(historyResetToken, forKey: "Atlas.assistant.historyReset")
            #if os(macOS)
            try DotStore.removeHistory(in: vault, clearLive: true)
            #endif
        } catch { storageFailed(error) }
    }
    func setPageVisibility(_ allowed: Bool, for host: String) {
        synchronizePrivacyState()
        guard storageAvailable else { return }
        let host = AssistantConfiguration.normalizedHost(host)
        guard !host.isEmpty else { return }
        if allowed { configuration.disabledContextHosts.remove(host) }
        else {
            configuration.disabledContextHosts.insert(host)
            let updated = memories.filter {
                let value = AssistantConfiguration.normalizedHost(URL(string: $0.url)?.host ?? "")
                return value != host && !value.hasSuffix("." + host)
            }
            if storageAvailable, write(updated, record: "assistant-memories") { memories = updated }
        }
    }
    func remember(_ context: PageContext, note: String) {
        synchronizePrivacyState()
        guard storageAvailable, configuration.browserMemoriesEnabled,
              configuration.allowsPageContext(for: context.url), !note.isEmpty else { return }
        let context = context.sanitizedForAssistant
        var updated = memories.filter { $0.url != context.url }
        updated.append(BrowserMemory(title: context.title, url: context.url, note: String(note.prefix(500))))
        updated = Array(updated.suffix(80))
        if write(updated, record: "assistant-memories") { memories = updated }
    }
    func forgetMemory(_ id: UUID) {
        synchronizePrivacyState()
        guard storageAvailable else { return }
        if isSending { cancel() }
        let updated = memories.filter { $0.id != id }
        if write(updated, record: "assistant-memories") { memories = updated }
    }
    func clearMemories() {
        guard storageAvailable else { return }
        if isSending { cancel() }
        do { try vault.remove(key: "assistant-memories"); memories.removeAll() }
        catch { storageFailed(error) }
    }

    private func perform(runID: UUID, request: AppleAssistantRequest, provider: AssistantProvider, containsSelectedWriting: Bool,
                         research: ResearchOptions, query: String?, onSuccess: () -> Void) async {
        guard activeRunID == runID else { return }
        defer {
            if activeRunID == runID {
                isSending = false; activeRunID = nil; requestTask = nil; progressText = nil
                finishStreamingMessages(); persistConversation()
            }
        }
        let messageID = UUID()
        messages.append(AssistantMessage(id: messageID, role: .assistant, content: "", isStreaming: true))
        do {
            try validateRun(runID)
            let handler: (@MainActor (String, String) async throws -> String)?
            if request.agent {
                handler = { [weak self] name, arguments in
                    guard let self else { throw CancellationError() }
                    return try await executeTool(runID: runID, name: name, arguments: arguments)
                }
            } else { handler = nil }
            let client = provider == .groq ? groqClient : appleClient
            var prepared = request
            if research.active {
                let coordinator = ResearchCoordinator(model: groqClient, search: searchClient)
                prepared = try await coordinator.prepare(request, options: research, query: query) { [weak self] status, receipt in
                    guard let self, activeRunID == runID, let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
                    progressText = status
                    messages[index].research = receipt
                }
                try validateRun(runID)
            }
            try await client.respond(request: prepared, toolHandler: handler, onSnapshot: { [weak self] text in
                guard let self else { return }
                synchronizePrivacyState(reloadStorage: false)
                guard activeRunID == runID, let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
                var message = messages.remove(at: index)
                message.content = text
                if text.isEmpty { messages.insert(message, at: min(index, messages.count)) }
                else { messages.append(message) }
            }, onContextNote: { [weak self] note in
                guard let self, activeRunID == runID else { return }
                contextTrimNote = note
            })
            try validateRun(runID)
            if let index = messages.firstIndex(where: { $0.id == messageID }) {
                messages[index].isStreaming = false
                if !messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onSuccess() }
                #if os(macOS)
                if !research.active && !request.agent && !containsSelectedWriting && request.imageJPEG == nil &&
                    request.context == nil && index > 0 && messages[index - 1].role == .user &&
                    !messages[index].content.isEmpty && DotReaction.allows(configuration.currentReplies.instructions) {
                    let prior = messages[..<(index - 1)].last { $0.role == .user }?.dotReaction
                    let reaction = DotReaction.automatic(for: messages[index - 1].content, previous: prior)
                    if let reaction, messages[index - 1].dotReaction == nil { messages[index - 1].dotReaction = reaction }
                }
                #endif
                if provider == .groq {
                    if request.context == nil, request.imageJPEG == nil, !containsSelectedWriting, index > 0, !Self.looksLikeKey(messages[index].content) {
                        recentGroqPair = [messages[index - 1], messages[index]]
                    }
                } else if let context = request.context { remember(context, note: messages[index].content) }
            }
        } catch is CancellationError { }
        catch {
            guard activeRunID == runID, !Task.isCancelled else { return }
            self.error = provider == .groq
                ? (error as? AssistantError)?.localizedDescription ?? "The cloud model could not answer. Try again or switch to Apple Intelligence."
                : AppleAssistantClient.userFacingError(error)
        }
    }
    private func executeTool(runID: UUID, name: String, arguments: String) async throws -> String {
        try validateRun(runID)
        guard configuration.pageContextEnabled else { throw AssistantError.api("Page context is disabled. The research agent has stopped.") }
        guard ["read_page", "list_links", "navigate"].contains(name), let handler = browserToolHandler else { throw AssistantError.noBrowserTools }
        if name == "navigate" {
            let object = try? JSONDecoder().decode([String: String].self, from: Data(arguments.utf8))
            guard let destination = object?["url"], let url = URL(string: destination), url.user == nil, url.password == nil,
                  configuration.allowsPageContext(for: destination) else { throw AssistantError.api("The requested destination is invalid or disabled for page context.") }
        }
        let statusID = UUID()
        messages.append(AssistantMessage(id: statusID, role: .tool, content: Self.toolStatus(name, arguments), isStreaming: true, toolName: name))
        do {
            let result = try await handler(name, arguments)
            try validateRun(runID)
            if let index = messages.firstIndex(where: { $0.id == statusID }) {
                messages[index].content = Self.toolStatus(name, arguments, completed: true); messages[index].isStreaming = false
            }
            return result
        } catch {
            if activeRunID == runID, let index = messages.firstIndex(where: { $0.id == statusID }) {
                messages[index].content = Task.isCancelled ? "Stopped browser action" : "Browser action failed: \(error.localizedDescription)"
                messages[index].isStreaming = false
            }
            throw error
        }
    }
    private func validateRun(_ runID: UUID) throws {
        synchronizePrivacyState()
        try Task.checkCancellation()
        guard activeRunID == runID else { throw CancellationError() }
    }
    private func stopRequest(persist: Bool) {
        requestTask?.cancel(); requestTask = nil; activeRunID = nil; isSending = false; progressText = nil
        finishStreamingMessages()
        if persist { persistConversation() }
    }
    private func finishStreamingMessages() {
        for index in messages.indices {
            if messages[index].role == .tool, messages[index].isStreaming { messages[index].content = "Stopped browser action" }
            messages[index].isStreaming = false
        }
        messages.removeAll { $0.role == .assistant && $0.content.isEmpty && $0.research?.sources.isEmpty != false }
    }
    private func synchronizeHistoryReset() {
        let token = defaults.string(forKey: "Atlas.assistant.historyReset")
        if token != historyResetToken {
            historyResetToken = token; stopRequest(persist: false)
            discardReplyDrafts()
            recentGroqPair = []
            messages.removeAll(); conversations.removeAll(); conversationID = UUID(); draft = ""; error = nil
        }
    }
    #if os(macOS)
    // Dot owns its own history. Re-read permissions and the key identity without
    // decoding unrelated workspace archives on every prompt or call turn.
    func refreshDotConfiguration() {
        guard storageAvailable, vault.state == .ready, !isSending else { reloadConfiguration(); return }
        synchronizePrivacyState(reloadStorage: false, refreshCredential: true)
    }
    #endif

    private func synchronizePrivacyState(reloadStorage: Bool = true, refreshCredential: Bool = false) {
        synchronizeHistoryReset()
        if reloadStorage { reloadArchives() }
        else {
            do {
                if let stored = try vault.read(AssistantConfiguration.self, key: "assistant-configuration"), stored != configuration {
                    isReloading = true; configuration = stored; isReloading = false
                }
                if refreshCredential || (usesGroq && isSending) {
                    updateCredentialID(try vault.read(GroqCredential.self, key: "assistant-groq-credential")?.id)
                }
            } catch { storageFailed(error) }
        }
    }
    private func reloadArchives() {
        do {
            let preferences = try migrate(AssistantConfiguration.self, record: "assistant-configuration", legacy: "configuration") ?? configuration
            let chats = try migrate([AssistantConversation].self, record: "assistant-conversations", legacy: "conversations") ?? []
            let notes = try migrate([BrowserMemory].self, record: "assistant-memories", legacy: "memories") ?? []
            let ids = Set(notes.map(\.id))
            let removed = memories.contains { !ids.contains($0.id) }
            let id = try vault.read(GroqCredential.self, key: "assistant-groq-credential")?.id
            conversations = chats; memories = notes; storageAvailable = true; storageError = nil
            updateCredentialID(id)
            isReloading = true; configuration = preferences; isReloading = false
            if isSending, removed { cancel() }
        } catch { storageFailed(error) }
    }
    private func migrate<T: Codable>(_ type: T.Type, record: String, legacy: String) throws -> T? {
        try vault.readMigrating(type, key: record,
            legacyData: { defaults.data(forKey: "Atlas.assistant." + legacy) },
            removeLegacy: { defaults.removeObject(forKey: "Atlas.assistant." + legacy) })
    }
    private func persistConversation() {
        synchronizeHistoryReset()
        guard storageAvailable, configuration.saveConversationHistory,
              let first = messages.first(where: { $0.role == .user }) else { return }
        do {
            // Another window may have disabled saving without changing this
            // store's current chat. Closing it must not recreate the archive.
            guard try vault.read(AssistantConfiguration.self, key: "assistant-configuration")?.saveConversationHistory != false else {
                conversations.removeAll(); return
            }
            var updated = try vault.read([AssistantConversation].self, key: "assistant-conversations") ?? []
            updated.removeAll { $0.id == conversationID }
            updated.insert(AssistantConversation(id: conversationID, title: String(first.content.prefix(72)), messages: messages, updatedAt: Date(), provider: conversationProvider), at: 0)
            updated = Array(updated.prefix(50))
            if write(updated, record: "assistant-conversations") { conversations = updated }
        } catch { storageFailed(error) }
    }
    private func removeSavedChats() {
        guard storageAvailable else { return }
        do {
            try vault.remove(key: "assistant-conversations")
            conversations.removeAll()
            #if os(macOS)
            try DotStore.removeHistory(in: vault, clearLive: false)
            #endif
        } catch { storageFailed(error) }
    }
    private func persistConfigurationChanges(from previous: AssistantConfiguration) {
        guard storageAvailable else { return }
        do {
            var latest = try vault.read(AssistantConfiguration.self, key: "assistant-configuration") ?? previous
            if configuration.provider != previous.provider { latest.provider = configuration.provider }
            if configuration.reasoningEffort != previous.reasoningEffort { latest.reasoningEffort = configuration.reasoningEffort }
            if configuration.appleReplies != previous.appleReplies { latest.appleReplies = configuration.appleReplies }
            if configuration.groqReplies != previous.groqReplies { latest.groqReplies = configuration.groqReplies }
            if configuration.pageContextEnabled != previous.pageContextEnabled { latest.pageContextEnabled = configuration.pageContextEnabled }
            if configuration.browserMemoriesEnabled != previous.browserMemoriesEnabled { latest.browserMemoriesEnabled = configuration.browserMemoriesEnabled }
            if configuration.saveConversationHistory != previous.saveConversationHistory { latest.saveConversationHistory = configuration.saveConversationHistory }
            latest.disabledContextHosts.formUnion(configuration.disabledContextHosts.subtracting(previous.disabledContextHosts))
            latest.disabledContextHosts.subtract(previous.disabledContextHosts.subtracting(configuration.disabledContextHosts))
            try vault.write(latest, key: "assistant-configuration")
            if latest != configuration {
                isReloading = true; configuration = latest; isReloading = false
            }
        } catch { storageFailed(error) }
    }
    private func write<T: Encodable>(_ value: T, record: String) -> Bool {
        guard storageAvailable else { return false }
        do { try vault.write(value, key: record); return true }
        catch { storageFailed(error); return false }
    }
    private func storageFailed(_ error: Error) {
        discardReplyDrafts()
        storageAvailable = false
        if usesGroq { stopRequest(persist: false); recentGroqPair = [] }
        storageError = vault.state.message ?? "Encrypted assistant data is unavailable. Existing archives have been preserved."
    }
    private static func toolStatus(_ name: String, _ arguments: String, completed: Bool = false) -> String {
        switch name {
        case "navigate":
            let args = try? JSONDecoder().decode([String: String].self, from: Data(arguments.utf8))
            let host = args?["url"].flatMap { URL(string: $0)?.host } ?? "a page"
            return completed ? "Opened \(host)" : "Opening \(host)…"
        case "list_links": return completed ? "Read page links" : "Reading page links…"
        default: return completed ? "Read current page" : "Reading current page…"
        }
    }
}
