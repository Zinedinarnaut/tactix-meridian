import Foundation
import Observation

/// One instance per unlocked regular profile. Windows only present the state.
/// Only user-created plans may run unattended, with their original tool consent.
@MainActor @Observable final class DotStore {
    typealias Runner = @MainActor (DotRequest, AssistantStore, @escaping @MainActor (DotEvent) -> Void) async throws -> DotReply

    private struct Plan: Codable {
        var name = "Clare"
        var setupComplete: Bool?
        var accentHue: Double?
        var responseMode: DotResponseMode?
        var mailbox: String?
        var memories: [DotMemory] = []
        var automaticMemory: Bool?
        var jobs: [DotJob] = []
        var paused = false
    }

    private struct Turn: Codable, Sendable {
        var question: AssistantMessage?
        var answer: AssistantMessage
        var provider: AssistantProvider?
        var save: Bool
        var unread = false
        var jobID: UUID?
        var receipt: DotReceipt?
        var messages: [AssistantMessage] { [question, answer].compactMap { $0 } }
    }

    private static let planKey = "dot-plan"
    private static let chatKey = "dot-chat"
    private static let reset = Notification.Name("Atlas.DotHistoryReset")
    private struct Appearance: Codable {
        var id = "clare"
        var image: Data?
    }
    private var appearance = Appearance()
    private var appearanceReady = false
    var avatarID: String { appearance.id }
    var avatarImage: Data? { appearance.image }
    let canvases: CanvasLibrary
    let additions: DotAddons
    private var plan = Plan()
    private var turns: [Turn] = []
    private var live: Turn?

    var savesHistory: Bool { assistant?.configuration.saveConversationHistory == true }
    var name: String { plan.name }
    var needsSetup: Bool { storageAvailable && plan.setupComplete == false }
    var accentHue: Double { plan.accentHue ?? 0.943 }
    var responseMode: DotResponseMode { plan.responseMode ?? .adaptive }
    func setResponseMode(_ value: DotResponseMode) {
        guard storageAvailable, !isRunning else { return }
        plan.responseMode = value
        savePlan()
    }
    @discardableResult func configure(name: String, face: DotAvatarStyle, hue: Double) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard storageAvailable, appearanceReady, !clean.isEmpty, clean.count <= 32, clean.utf8.count <= 128,
              !clean.contains(where: \.isNewline), !AtlasSearchQuery.looksSensitive(clean), hue.isFinite,
              (0...1).contains(hue), face != .custom || avatarImage != nil else {
            return reject("Choose a name up to 32 characters and a valid avatar.")
        }
        guard selectAvatar(face.rawValue) else { return false }
        plan.name = clean
        plan.accentHue = hue
        plan.setupComplete = true
        return savePlan()
    }
    var mailbox: String? { plan.mailbox.flatMap(Self.emailAddress) }

    nonisolated static func emailAddress(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard value.utf8.count <= 254, !value.contains(".."), !value.contains(".@"),
              !value.contains(where: \.isNewline),
              value.range(of: #"^[a-z0-9][a-z0-9_+.-]{0,63}@(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#,
                          options: .regularExpression) != nil,
              let domain = value.split(separator: "@").last,
              !["dotmail.com", "dotemail.com"].contains(String(domain)) else { return nil }
        return value
    }

    @discardableResult func setMailbox(_ raw: String?) -> Bool {
        guard storageAvailable else { return false }
        let address = raw.flatMap(Self.emailAddress)
        guard raw == nil || address != nil else { return reject("Enter the dedicated mailbox address for Dot Cloud.") }
        plan.mailbox = address
        error = nil
        return savePlan()
    }

    var memories: [DotMemory] { plan.memories }
    var jobs: [DotJob] { plan.jobs }
    var paused: Bool { plan.paused }
    var archivedMessages: [AssistantMessage] { turns.flatMap(\.messages) }
    var liveMessages: [AssistantMessage] { live?.messages ?? [] }
    var messages: [AssistantMessage] { archivedMessages + liveMessages }
    func lastResult(for id: UUID) -> AssistantMessage? { turns.last { $0.jobID == id }?.answer }
    var lastActive: Date? { turns.last?.answer.createdAt }
    var unread: Int { turns.count(where: \.unread) }
    // Toolbar, presence and call controls only need transitions, not each token.
    private(set) var isRunning = false
    @ObservationIgnored private var readers = Set<UUID>()
    private(set) var activeJobID: UUID?
    private(set) var progress: String?
    private(set) var storageAvailable = false
    private(set) var archiveUnsaved = false
    @ObservationIgnored private var quitting = false
    private(set) var error: String?

    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let runner: Runner
    @ObservationIgnored private let meshRunner: (DotMeshCommand) async throws -> String
    @ObservationIgnored private var assistant: AssistantStore?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var recent: (turn: Turn, credential: UUID?)?

    @ObservationIgnored private weak var receiptCloud: DotCloudStore?

    init(vault: EncryptedVault, receiptCloud: DotCloudStore? = nil,
         now: @escaping () -> Date = Date.init, timeout: Duration = .seconds(180),
         meshRunner: @escaping (DotMeshCommand) async throws -> String = DotMeshCommand.run,
         runner: @escaping Runner = { try await DotRunner.run($0, assistant: $1, update: $2) }) {
        self.vault = vault
        self.receiptCloud = receiptCloud
        self.canvases = CanvasLibrary(vault: vault)
        self.additions = DotAddons(vault: vault)
        self.now = now
        self.runner = runner
        self.meshRunner = meshRunner
        self.timeout = timeout
        // Synchronous, posted by removeHistory on the main actor. A rapid
        // disable/enable in another window must not resurrect old messages.
        observer = NotificationCenter.default.addObserver(forName: Self.reset, object: nil, queue: nil) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.vault === note.object as? EncryptedVault else { return }
                self.forgetHistory(clearLive: note.userInfo?["clearLive"] as? Bool == true)
            }
        }
    }

    deinit {
        alarm?.cancel()
        deadline?.cancel()
        worker?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func start(assistant: AssistantStore) {
        guard !quitting, !storageAvailable else { return }
        assistant.refreshDotConfiguration()
        guard assistant.storageAvailable, vault.state == .ready else {
            error = assistant.storageError ?? vault.state.message ?? "Unlock this profile to open Dot."
            return
        }
        do {
            error = nil
            let existing = try vault.read(Plan.self, key: Self.planKey)
            plan = existing ?? Plan()
            if !plan.memories.isEmpty { DotRecall.shared.warm() }
            if assistant.configuration.saveConversationHistory {
                #if ATLAS_RUST_DOT
                // A stopped store no longer has plaintext to retry. Reopen
                // only what authenticates and tell the user about any failure.
                let previousSaveFailed = !vault.dotArchive.flush()
                let (history, envelope) = try vault.readSnapshot([Turn].self, key: Self.chatKey)
                vault.dotArchive.reset(to: envelope)
                turns = history ?? []
                if previousSaveFailed { error = "Some messages couldn’t be saved before this profile was locked." }
                #else
                turns = try vault.read([Turn].self, key: Self.chatKey) ?? []
                #endif
            } else {
                try Self.eraseArchive(in: vault)
            }
            self.assistant = assistant
            storageAvailable = true
            archiveUnsaved = false
            additions.load()
            do {
                let saved = try vault.read(Appearance.self, key: "dot-appearance")
                appearance = saved ?? Appearance()
                if existing == nil && saved == nil && turns.isEmpty {
                    plan.name = "Dot"
                    plan.setupComplete = false
                    plan.accentHue = 0.58
                    appearance.id = "cloud"
                }
                appearanceReady = true
            } catch { self.error = "Couldn’t load Dot’s appearance. Your saved image has been preserved." }
            tick()
        } catch { storageFailed() }
    }

    @discardableResult func flushChat() -> Bool {
        #if ATLAS_RUST_DOT
        if !vault.dotArchive.flush() {
            archiveFailed()
            return false
        }
        #endif
        return true
    }

    private func archiveFailed() {
        archiveUnsaved = true
        alarm?.cancel()
    }

    func retryArchive() {
        #if ATLAS_RUST_DOT
        guard archiveUnsaved, storageAvailable, !quitting else { return }
        vault.dotArchive.retry()
        archiveUnsaved = false
        saveChat()
        if flushChat() { arm() }
        #endif
    }

    /// Freeze producers before the final barrier. A reply cannot slip between
    /// the unsaved-changes check and asynchronous Chromium shutdown.
    func prepareForQuit() -> Bool {
        quitting = true
        alarm?.cancel()
        discardRun()
        let saved = canvases.flush()
        return flushChat() && saved
    }

    func cancelQuit() {
        quitting = false
        arm()
    }

    func stop() {
        canvases.flush()
        flushChat()
        storageAvailable = false
        alarm?.cancel()
        alarm = nil
        discardRun()
        invalidateMemoryContext()
        assistant = nil
        turns = []
        plan = Plan()
        appearance = Appearance()
        appearanceReady = false
        additions.reset()
    }

    func dismissError() { error = nil }

    @discardableResult func selectAvatar(_ id: String) -> Bool {
        guard id.utf8.count <= 64, id != "custom" || avatarImage != nil else { return false }
        return saveAppearance(.init(id: id, image: avatarImage))
    }

    @discardableResult func setAvatarImage(_ data: Data?) -> Bool {
        guard (data?.count ?? 0) <= 1_048_576 else { return reject("Choose an image up to 1 MB.") }
        return saveAppearance(.init(id: data == nil && avatarID == "custom" ? "clare" : avatarID, image: data))
    }

    private func saveAppearance(_ next: Appearance) -> Bool {
        guard storageAvailable, appearanceReady else { return reject("Unlock Dot’s appearance first.") }
        do {
            try vault.write(next, key: "dot-appearance")
            appearance = next
            error = nil
            return true
        } catch { return reject("Couldn’t save Dot’s appearance.") }
    }

    // Only the same live, ordinary conversation that can supply a follow-up
    // can suggest a query. Never mine archives, task receipts or model output.
    var suggestedSearch: String? {
        guard storageAvailable, !isRunning, let assistant, let recent,
              recent.turn.provider == assistant.configuration.provider,
              recent.credential == (assistant.usesGroq ? assistant.groqCredentialID : nil),
              recent.turn.save == assistant.configuration.saveConversationHistory,
              let question = recent.turn.question?.content,
              DotMemoryLearning.candidate(from: question) == nil,
              (try? AtlasSearchQuery.validate(question)) != nil else { return nil }
        return question
    }

    /// A local action receipt never supplies conversational context to the next model request.
    func receipt(_ question: String?, _ body: String, title: String? = nil) {
        guard storageAvailable, !quitting, !archiveUnsaved, let assistant else { return }
        recent = nil
        let time = now()
        let message = question.map { AssistantMessage(role: .user, content: $0, createdAt: time) }
        let save = assistant.configuration.saveConversationHistory
        append(Turn(question: message,
                    answer: .init(role: .assistant, content: body, createdAt: time, contextTitle: title),
                    save: save, receipt: message == nil ? nil : DotReceipt(readAt: time)))
        if save, let message {
            receiptCloud?.publish(.init(id: message.id, kind: .read), context: receiptCloud?.receiptContext)
        }
    }

    func provider(for message: AssistantMessage) -> AssistantProvider? {
        if live?.answer.id == message.id || live?.question?.id == message.id { return live?.provider }
        return turns.last { $0.answer.id == message.id || $0.question?.id == message.id }?.provider
    }

    @discardableResult func rename(_ name: String) -> Bool {
        guard storageAvailable else { return false }
        error = nil
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 32, text.utf8.count <= 128, !text.contains(where: \.isNewline),
              !AtlasSearchQuery.looksSensitive(text) else { return reject("Choose a short name up to 32 characters.") }
        plan.name = text
        plan.setupComplete = true
        error = nil
        return savePlan()
    }

    var automaticMemoryEnabled: Bool { plan.automaticMemory ?? true }
    private(set) var memoryChange: DotMemoryChange?
    private(set) var memoryRevision = UUID()

    private func invalidateMemoryContext() {
        memoryChange = nil
        memoryRevision = UUID()
        recent = nil
    }

    func setAutomaticMemoryEnabled(_ enabled: Bool) {
        guard storageAvailable, !quitting, enabled != automaticMemoryEnabled else { return }
        invalidateMemoryContext()
        plan.automaticMemory = enabled
        savePlan()
    }

    /// A sidebar window has its own AssistantStore. Match both the encrypted
    /// profile instance and the credential before crossing that boundary.
    func memoryContext(in profile: EncryptedVault, provider: AssistantProvider, credential: UUID?) -> DotMemoryContext? {
        guard profile === vault, storageAvailable, !paused, !quitting, !archiveUnsaved,
              let assistant, assistant.configuration.provider == provider, vault.state == .ready,
              provider != .groq || credential != nil && assistant.groqCredentialID == credential else { return nil }
        let key = provider == .groq ? credential : nil
        let notes = memories.filter {
            $0.provider == provider && $0.credentialID == key && (!$0.isAutomatic || savesHistory)
        }.map(\.text)
        return DotMemoryContext(revision: memoryRevision, provider: provider, credential: key,
                                notes: notes, canLearn: automaticMemoryEnabled && savesHistory)
    }

    func learn(from text: String, context: DotMemoryContext) {
        guard context.canLearn, context.revision == memoryRevision, automaticMemoryEnabled, savesHistory,
              !paused, !quitting, !archiveUnsaved, let candidate = DotMemoryLearning.candidate(from: text),
              let assistant = refresh(), assistant.configuration.saveConversationHistory,
              context.provider == assistant.configuration.provider,
              context.provider != .groq || context.credential == assistant.groqCredentialID else { return }
        _ = storeMemory(candidate, provider: context.provider, credential: context.credential, automatic: true)
    }

    @discardableResult func remember(_ text: String, provider: AssistantProvider? = nil) -> Bool {
        guard !quitting, let assistant = refresh() else { return false }
        error = nil
        let provider = provider ?? assistant.configuration.provider
        guard provider == assistant.configuration.provider else {
            return reject("Switch to the original model before saving this memory.")
        }
        let key = provider == .groq ? assistant.groqCredentialID : nil
        guard provider != .groq || key != nil else { return reject("Connect your cloud model before saving a memory.") }
        return storeMemory(text, provider: provider, credential: key, automatic: false)
    }

    private func storeMemory(_ raw: String, provider: AssistantProvider, credential: UUID?, automatic: Bool) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DotMemoryLearning.isSafe(text), !DotMemoryCommand.normalized(text).isEmpty else {
            return automatic ? false : reject("Use up to 1,000 bytes and leave out passwords, keys and private codes.")
        }
        let topic = DotMemoryLearning.topic(for: text)
        let index = memories.firstIndex { item in
            guard item.provider == provider, item.credentialID == credential else { return false }
            return DotMemoryCommand.normalized(item.text) == DotMemoryCommand.normalized(text) ||
                (topic != nil && DotMemoryLearning.topic(for: item.text) == topic)
        }
        let previous = index.map { memories[$0] }
        if let previous {
            if automatic && !previous.isAutomatic { return false }
            if DotMemoryCommand.normalized(previous.text) == DotMemoryCommand.normalized(text),
               automatic || !previous.isAutomatic { return true }
        }
        guard index != nil || memories.count < 50 else {
            return automatic ? false : reject("Forget a memory before adding another.")
        }
        let item = DotMemory(id: previous?.id ?? UUID(), text: text, provider: provider,
                             credentialID: credential, learned: automatic)
        if let index { plan.memories.remove(at: index) }
        plan.memories.append(item)
        DotRecall.shared.warm()
        guard savePlan() else { return false }
        if previous != nil { recent = nil }
        memoryRevision = UUID()
        memoryChange = DotMemoryChange(saved: item, previous: previous, position: index ?? 0)
        return true
    }

    func dismissMemoryChange() { memoryChange = nil }

    func undoMemoryChange(_ id: UUID) {
        guard storageAvailable, !quitting, let change = memoryChange, change.id == id else { return }
        forget(change.saved.id, restoring: change.previous, at: change.position)
    }

    @discardableResult func updateMemory(_ id: UUID, text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quitting, storageAvailable, let index = memories.firstIndex(where: { $0.id == id }) else { return false }
        let old = memories[index]
        guard DotMemoryLearning.isSafe(text), !DotMemoryCommand.normalized(text).isEmpty else {
            return reject("Use up to 1,000 bytes and leave out passwords, keys and private codes.")
        }
        let topic = DotMemoryLearning.topic(for: text)
        if memories.contains(where: { other in
            other.id != id && other.provider == old.provider && other.credentialID == old.credentialID &&
                (DotMemoryCommand.normalized(text) == DotMemoryCommand.normalized(other.text) ||
                 (topic != nil && DotMemoryLearning.topic(for: other.text) == topic))
        }) { return reject("There’s already a memory for that. Edit the existing one instead.") }
        if isRunning { cancel() }
        invalidateMemoryContext()
        error = nil
        plan.memories[index] = DotMemory(id: id, text: text, provider: old.provider, credentialID: old.credentialID, learned: false)
        return savePlan()
    }

    func forget(_ id: UUID) { forget(id, restoring: nil, at: 0) }

    private func forget(_ id: UUID, restoring previous: DotMemory?, at position: Int) {
        guard storageAvailable, !quitting, memories.contains(where: { $0.id == id }) else { return }
        if isRunning { cancel() }
        invalidateMemoryContext()
        plan.memories.removeAll { $0.id == id }
        if let previous { plan.memories.insert(previous, at: min(position, memories.count)) }
        savePlan()
    }

    func forgetAllMemories() {
        guard storageAvailable, !quitting else { return }
        if isRunning { cancel() }
        invalidateMemoryContext()
        plan.memories.removeAll()
        savePlan()
    }

    private func handle(_ command: DotMemoryCommand, assistant: AssistantStore) -> Bool {
        let provider = assistant.configuration.provider
        let key = provider == .groq ? assistant.groqCredentialID : nil
        let active = memories.filter { $0.provider == provider && $0.credentialID == key }
        error = nil
        let reply: String
        switch command {
        case .save(let note):
            guard remember(note) else { return false }
            reply = "I’ll remember that for future chats."
        case .forget(let target):
            let matches = active.filter { DotMemoryCommand.matches($0.text, target: target) }
            if matches.count == 1, let item = matches.first {
                forget(item.id)
                guard storageAvailable else { return false }
                reply = "I’ve forgotten that memory. Your chat history is unchanged."
            } else {
                reply = matches.isEmpty ? "I couldn’t find that saved memory. You can check the list in Memory." :
                    "More than one memory matches. Open Memory and choose which one to forget."
            }
        case .review:
            reply = active.isEmpty ? "I don’t have any saved memories for this connection." :
                "Open Memory to review the details I’ve saved for you."
        }
        // Avoid duplicating the saved note or a list of private facts in the transcript.
        receipt(nil, reply, title: "Memory")
        return true
    }

    func setViewing(_ id: UUID, active: Bool) {
        if active {
            readers.insert(id)
            markRead()
        } else { readers.remove(id) }
    }

    func markRead() {
        guard storageAvailable, !quitting, !archiveUnsaved, unread > 0 else { return }
        var updated = turns
        for i in updated.indices { updated[i].unread = false }
        turns = updated
        saveChat()
    }

    func clearChat() {
        guard storageAvailable else { return }
        do { try Self.removeHistory(in: vault, clearLive: true) }
        catch { storageFailed() }
    }

    private static func eraseArchive(in vault: EncryptedVault) throws {
        #if ATLAS_RUST_DOT
        vault.dotArchive.discardPending()
        #endif
        try vault.remove(key: chatKey)
        #if ATLAS_RUST_DOT
        vault.dotArchive.reset(to: nil)
        #endif
    }

    static func removeHistory(in vault: EncryptedVault, clearLive: Bool) throws {
        try eraseArchive(in: vault)
        NotificationCenter.default.post(name: reset, object: vault, userInfo: ["clearLive": clearLive])
    }

    private func forgetHistory(clearLive: Bool) {
        archiveUnsaved = false
        invalidateMemoryContext()
        if clearLive {
            discardRun()
            turns.removeAll()
            arm()
        } else {
            for i in turns.indices { turns[i].save = false }
            live?.save = false
        }
    }

    /// A local operation never supplies text to the model or the receipt relay.
    private func runMesh(_ command: DotMeshCommand, text: String, assistant: AssistantStore) {
        recent = nil
        error = nil
        alarm?.cancel()
        let answer = AssistantMessage(role: .assistant, content: "", isStreaming: true, createdAt: now(), contextTitle: "MEN")
        live = Turn(question: .init(role: .user, content: text, createdAt: now()), answer: answer,
                    save: assistant.configuration.saveConversationHistory, receipt: DotReceipt())
        isRunning = true
        progress = command.progress
        worker = Task { [weak self, meshRunner] in
            do {
                try Task.checkCancellation()
                let body = try await meshRunner(command)
                guard let self, !Task.isCancelled, self.live?.answer.id == answer.id else { return }
                self.live?.receipt?.readAt = self.now()
                self.finish(.init(text: body), keepPair: false, credential: nil)
            } catch {
                guard let self, self.live?.answer.id == answer.id else { return }
                self.fail("I couldn’t verify the MEN result. Check the pairing and try /men status.")
            }
        }
    }

    @discardableResult func send(_ prompt: String, options: ResearchOptions = .init(), attachment: PageContext? = nil,
                                 skill: DotSkill? = nil, skillRun: DotSkillRun? = nil, voice: Bool = false,
                                 canvas: CanvasPresentation? = nil, imageJPEG: Data? = nil, fromCloud: Bool = false) -> Bool {
        guard !quitting, !archiveUnsaved else { return false }
        guard !isRunning, !paused else { return reject(paused ? "Resume Dot to send a message." : "Wait for the current task or stop it.") }
        if let command = DotMeshCommand.parse(prompt) {
            guard !fromCloud, !voice, !options.active, attachment == nil, imageJPEG == nil,
                  skill == nil, skillRun == nil else { return reject("Send MEN commands on their own in a regular chat.") }
            guard let assistant = refresh(local: true) else { return false }
            runMesh(command, text: prompt.trimmingCharacters(in: .whitespacesAndNewlines), assistant: assistant)
            return true
        }
        guard let assistant = refresh() else { return false }
        let text = options.question(prompt)
        if !fromCloud, !options.active, attachment == nil, imageJPEG == nil, skill == nil, skillRun == nil,
           let command = DotMemoryCommand.parse(text) {
            return handle(command, assistant: assistant)
        }
        guard validate(text, options: options, assistant: assistant, attachment: attachment) else { return false }
        if imageJPEG != nil, !assistant.usesGroq || options.active || skill != nil || skillRun != nil || attachment != nil || voice {
            return reject("Choose Cloud in Dot settings and send the image on its own.")
        }
        if let run = skillRun {
            guard let skill, !voice else { return reject("Review this skill in chat first.") }
            do { try run.validate(skill: skill, question: text, provider: assistant.configuration.provider, keyID: assistant.groqCredentialID) }
            catch { return reject(error.localizedDescription) }
        }
        if let skill {
            guard !options.active, attachment == nil, additions.skills.contains(skill), !skill.connectedSkill || skillRun != nil else {
                return reject("Select an enabled skill and send it on its own.")
            }
        }
        begin(text, options: options, assistant: assistant, attachment: attachment, skill: skill, skillRun: skillRun, voice: voice, canvas: canvas, imageJPEG: imageJPEG, fromCloud: fromCloud)
        return true
    }

    @discardableResult func schedule(_ prompt: String, at date: Date, cadence: DotCadence,
                                     options: ResearchOptions = .init(), reminder: Bool = false) -> Bool {
        guard let assistant = refresh(local: reminder) else { return false }
        error = nil
        guard jobs.count < 32 else { return reject("Remove a task before scheduling another.") }
        guard date.timeIntervalSinceReferenceDate.isFinite, date > now() else { return reject("Choose a time in the future.") }
        let options = reminder ? ResearchOptions() : options
        let text = options.question(prompt)
        guard validate(text, options: options, assistant: assistant, reminder: reminder) else { return false }
        let provider = assistant.configuration.provider
        let key = provider == .groq && !reminder ? assistant.groqCredentialID : nil
        plan.jobs.append(.init(prompt: text, provider: provider, credentialID: key, at: date,
                               cadence: cadence, options: options, reminder: reminder))
        guard savePlan() else { return false }
        arm()
        return true
    }

    func setPaused(_ value: Bool) {
        guard storageAvailable else { return }
        plan.paused = value
        if value { discardRun() }
        if savePlan() { arm() }
    }

    func toggleJob(_ id: UUID) {
        guard storageAvailable, let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if activeJobID == id { discardRun() }
        plan.jobs[index].paused.toggle()
        if savePlan() { arm() }
    }

    func deleteJob(_ id: UUID) {
        guard storageAvailable else { return }
        if activeJobID == id { discardRun() }
        plan.jobs.removeAll { $0.id == id }
        if savePlan() { arm() }
    }

    func runNow(_ id: UUID) {
        guard storageAvailable, let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard !paused, !isRunning else {
            error = paused ? "Resume Dot before running a task." : "Wait for the current task or stop it."
            return
        }
        run(index)
    }

    func cancel() {
        guard isRunning else { return }
        fail("Stopped", showError: false)
    }

    /// One due job at a time. Recompute against wall time on wake, relaunch
    /// and each completion, with no polling for profiles without schedules.
    func tick() {
        guard storageAvailable, !quitting, !archiveUnsaved, !paused, !isRunning else { return }
        guard let next, jobs[next].nextRun <= now() else { arm(); return }
        run(next)
    }

    private var next: Int? {
        DotPolicy.next(in: jobs)
    }

    private func arm() {
        alarm?.cancel()
        alarm = nil
        guard storageAvailable, !quitting, !archiveUnsaved, !paused, !isRunning, let next else { return }
        let delay = max(0, min(60, jobs[next].nextRun.timeIntervalSince(now())))
        alarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.tick() }
        }
    }

    private func run(_ index: Int) {
        guard !quitting, !archiveUnsaved else { return }
        let job = jobs[index]
        guard let assistant = refresh(local: true) else { return }
        let date = now()
        guard DotPolicy.claim(&plan.jobs[index], at: date, provider: assistant.configuration.provider,
                              credentialID: assistant.groqCredentialID) else {
            if savePlan() { arm() }
            return
        }
        // Persist the claim before dispatch so a restart cannot repeat a metered request.
        guard savePlan() else { return }
        if job.reminder {
            append(Turn(answer: .init(role: .assistant, content: job.prompt, createdAt: date, contextTitle: "Reminder"),
                        save: assistant.configuration.saveConversationHistory, unread: true, jobID: job.id))
            arm()
        } else if validate(job.prompt, options: job.options, assistant: assistant) {
            begin(job.prompt, options: job.options, assistant: assistant, jobID: job.id)
        } else {
            plan.jobs[index].lastError = error
            if savePlan() { arm() }
        }
    }

    private func refresh(local: Bool = false) -> AssistantStore? {
        guard storageAvailable, let assistant else { return nil }
        let provider = assistant.configuration.provider
        let credential = assistant.groqCredentialID
        assistant.refreshDotConfiguration()
        guard assistant.storageAvailable, vault.state == .ready else { storageFailed(); return nil }
        if !local && (provider != assistant.configuration.provider || (provider == .groq && credential != assistant.groqCredentialID)) {
            recent = nil
            error = "The assistant changed. Check the model before continuing."
            return nil
        }
        return assistant
    }

    private func validate(_ text: String, options: ResearchOptions, assistant: AssistantStore,
                          attachment: PageContext? = nil, reminder: Bool = false) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 6_000 else { return reject("Enter a message up to 6,000 bytes.") }
        guard !AtlasSearchQuery.looksSensitive(text) else { return reject("Remove keys and passwords before continuing.") }
        if reminder { return true }
        if let page = attachment, !assistant.configuration.allowsPageContext(for: page.url) {
            return reject("Check page visibility before sharing this excerpt.")
        }
        do { _ = try options.validatedQuery(prompt: text, includesPage: attachment != nil) }
        catch { return reject(error.localizedDescription) }
        if options.tool == .calculator { return true }
        if options.swarm, !assistant.usesGroq { return reject("Choose Cloud in Dot settings to use Swarm.") }
        if let reason = assistant.providerAvailability.reason { return reject(reason) }
        return true
    }

    private func begin(_ text: String, options: ResearchOptions, assistant: AssistantStore,
                       jobID: UUID? = nil, attachment: PageContext? = nil, skill: DotSkill? = nil, skillRun: DotSkillRun? = nil, voice: Bool = false,
                                 canvas: CanvasPresentation? = nil, imageJPEG: Data? = nil, fromCloud: Bool = false) {
        let provider = assistant.configuration.provider
        let key = provider == .groq ? assistant.groqCredentialID : nil
        let chat = !fromCloud && DotRequestPlan.allowsContext(options: options, scheduled: jobID != nil,
                                                attached: attachment != nil || imageJPEG != nil, hasSkill: skill != nil)
        let sameChat = chat && recent?.turn.provider == provider && recent?.credential == key &&
            recent?.turn.save == assistant.configuration.saveConversationHistory
        let history = sameChat ? recent?.turn.messages ?? [] : []
        let memory = chat ? memoryContext(in: vault, provider: provider, credential: key) : nil
        let notes = memory?.notes ?? []
        let request = DotRequest(prompt: text, name: name, provider: provider, options: options, memories: notes,
                                 history: history, scheduled: jobID != nil, attachment: attachment?.sanitizedForAssistant,
                                 skill: skill, skillRun: skillRun, voice: voice, responseMode: DotIntelligence.mode(for: text),
                                 automaticEffort: options.swarm ? .high : DotIntelligence.effort(for: text), imageJPEG: imageJPEG)
        recent = nil
        let question = jobID == nil ? AssistantMessage(role: .user, content: text, createdAt: now(), contextTitle: imageJPEG == nil ? nil : "Image") : nil
        let answer = AssistantMessage(role: .assistant, content: "", isStreaming: true, createdAt: now(),
                                      contextTitle: skill.map { "/" + $0.name } ?? (jobID == nil ? nil : String(text.prefix(96))))
        let relay = receiptCloud?.receiptContext
        live = Turn(question: question, answer: answer, provider: provider, save: assistant.configuration.saveConversationHistory,
                    jobID: jobID, receipt: question == nil || voice ? nil : DotReceipt())
        isRunning = true
        activeJobID = jobID
        error = nil
        progress = "Thinking…"
        alarm?.cancel()
        deadline = Task { [weak self, timeout] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, self?.live?.answer.id == answer.id else { return }
            self?.fail("Time limit reached. Try a shorter task.")
        }
        worker = Task { [weak self, weak canvas, runner] in
            do {
                try Task.checkCancellation()
                var request = request
                if let memory, !notes.isEmpty {
                    request.rankedMemories = await DotRecall.shared.matches(notes, question: text)
                    try Task.checkCancellation()
                    guard self?.memoryRevision == memory.revision else { throw CancellationError() }
                }
                // The model starts on a later actor turn. A different window
                // might have just removed permission to read this page.
                if let page = request.attachment {
                    assistant.refreshDotConfiguration()
                    guard assistant.configuration.allowsPageContext(for: page.url) else {
                        throw AssistantError.api("Visibility changed. Review the page before attaching it again.")
                    }
                }
                if options.tool != .calculator { try assistant.validateWorkspace(provider: provider, keyID: key) }
                if let skill {
                    guard self?.additions.skills.contains(skill) == true else { throw AssistantError.api("This skill was disabled.") }
                    try skillRun?.validate(skill: skill, question: text, provider: provider, keyID: key)
                }
                var lastSnapshot: ContinuousClock.Instant?
                let result = try await runner(request, assistant) { [weak self] event in
                    guard let self, self.live?.answer.id == answer.id else { return }
                    switch event {
                    case .progress(let stage): self.progress = stage
                    case .snapshot(let text):
                        // The final reply always replaces this preview in finish().
                        let instant = ContinuousClock.now
                        if let lastSnapshot, instant - lastSnapshot < .milliseconds(75) { return }
                        lastSnapshot = instant
                        self.recordRead(text, context: relay)
                        if self.progress != nil { self.progress = nil }
                        self.live?.answer.content = text
                    }
                }
                guard let self, self.live?.answer.id == answer.id else { return }
                if options.tool != .calculator { try assistant.validateWorkspace(provider: provider, keyID: key) }
                let persist = self.live?.save == true && assistant.configuration.saveConversationHistory
                self.recordRead(result.text, context: relay)
                if let kind = result.reaction, kind.emoji != nil, let id = self.live?.question?.id,
                   self.live?.receipt?.readAt != nil, self.live?.receipt?.reaction == nil,
                   self.turns.last?.receipt?.reaction != kind {
                    self.live?.receipt?.reaction = kind
                    if persist { self.receiptCloud?.publish(.init(id: id, kind: kind), context: relay) }
                }
                self.finish(result, keepPair: chat, credential: key)
                if let memory, persist, result.research == nil, !result.text.isEmpty {
                    self.learn(from: text, context: memory)
                }
                canvas?.reply(result.text, prompt: text, library: self.canvases, persist: persist)
            } catch {
                guard self?.live?.answer.id == answer.id else { return }
                self?.fail((error as? AssistantError)?.localizedDescription ?? "The task was interrupted. Check the model and try again.")
            }
        }
    }

    func receipt(for id: UUID) -> DotReceipt? {
        if let saved = turns.last(where: { $0.question?.id == id }) { return saved.receipt }
        return live?.question?.id == id ? live?.receipt : nil
    }

    func receiptRelayed(_ id: UUID) -> Bool { receiptCloud?.relayed.contains(id) == true }

    // A progress label or an open socket is not evidence of a read. Wait for
    // the first actual reply, including the final result of a local tool.
    private func recordRead(_ text: String, context: UUID?) {
        guard let id = live?.question?.id, let receipt = live?.receipt, receipt.readAt == nil,
              text.contains(where: { !$0.isWhitespace }) else { return }
        live?.receipt?.readAt = now()
        if live?.save == true { receiptCloud?.publish(.init(id: id, kind: .read), context: context) }
    }

    private func discardRun() {
        worker?.cancel()
        deadline?.cancel()
        worker = nil
        deadline = nil
        live = nil
        isRunning = false
        activeJobID = nil
        progress = nil
    }

    private func fail(_ reason: String, showError: Bool = true) {
        let jobID = activeJobID
        discardRun()
        if showError { error = reason }
        if let jobID, let index = jobs.firstIndex(where: { $0.id == jobID }) {
            plan.jobs[index].lastError = reason
            savePlan()
        }
        arm()
    }

    private func finish(_ result: DotReply, keepPair: Bool, credential: UUID?) {
        guard var turn = live else { return }
        turn.answer.isStreaming = false
        turn.answer.createdAt = now()
        turn.answer.content = AppleTextBudget.prefix(result.text, bytes: 32_768)
        turn.answer.research = result.research
        turn.unread = true
        if keepPair && !AtlasSearchQuery.looksSensitive(turn.answer.content) { recent = (turn, credential) }
        discardRun()
        append(turn)
        arm()
    }

    private func append(_ turn: Turn) {
        var turn = turn
        if !readers.isEmpty { turn.unread = false }
        turns.append(turn)
        if turns.count > 80 { turns.removeFirst(turns.count - 80) }
        saveChat()
    }

    private func saveChat() {
        do {
            // Revalidate on disk even if a different window owns Settings.
            guard try vault.read(AssistantConfiguration.self, key: "assistant-configuration")?.saveConversationHistory != false else {
                if turns.contains(where: \.save) { forgetHistory(clearLive: false) }
                try Self.eraseArchive(in: vault)
                return
            }
            let saved = turns.filter(\.save)
            guard !saved.isEmpty else { try Self.eraseArchive(in: vault); return }
            #if ATLAS_RUST_DOT
            if let cipher = try vault.backgroundCipher(for: Self.chatKey) {
                vault.dotArchive.submit(saved, directory: vault.directory, cipher: cipher) { [weak self] in
                    self?.archiveFailed()
                }
                return
            }
            #endif
            try vault.write(saved, key: Self.chatKey)
        } catch { storageFailed() }
    }

    @discardableResult private func savePlan() -> Bool {
        guard storageAvailable else { return false }
        do { try vault.write(plan, key: Self.planKey); return true }
        catch { storageFailed(); return false }
    }

    private func storageFailed() {
        stop()
        error = vault.state.message ?? "Unlock this profile to use Dot. Existing data has been preserved."
    }

    private func reject(_ reason: String) -> Bool {
        error = reason
        return false
    }
}
