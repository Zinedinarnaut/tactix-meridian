import CryptoKit
import Foundation
import Observation

@MainActor @Observable final class DotCloudStore {
    typealias Exchange = @Sendable (CTOSAccountEndpoint, String, DotCloudCommand) async throws -> DotCloudState
    struct AgentTransport {
        var send: @Sendable (CTOSAccountEndpoint, String, DotAgentCommand) async throws -> DotAgentResult = { endpoint, token, command in
            try await CTOSAccountClient(endpoint: endpoint).dotAgent(command, bearer: token)
        }
    }

    struct BrowserTransport {
        var open: @Sendable (CTOSAccountEndpoint, String, UUID) async throws -> DotBrowserConnection = { endpoint, bearer, id in
            try await CTOSAccountClient(endpoint: endpoint).dotBrowserStream(id, bearer: bearer)
        }
        var close: @Sendable (CTOSAccountEndpoint, String, UUID) async throws -> Void = { endpoint, bearer, id in
            try await CTOSAccountClient(endpoint: endpoint).closeDotBrowser(id, bearer: bearer)
        }
        var read: @Sendable (CTOSAccountEndpoint, String, DotSkillBrowserCommand) async throws -> DotSkillBrowserFrame = { endpoint, bearer, command in
            try await CTOSAccountClient(endpoint: endpoint).dotBrowserRead(command, bearer: bearer)
        }
    }

    private final class Desktop {
        let owner: DotBrowserAccess.Owner
        var opening: Task<DotBrowserConnection, Error>?
        var reading: Task<DotSkillBrowserPage, Error>?
        weak var stream: (any DotBrowserStream & AnyObject)?
        init(owner: DotBrowserAccess.Owner) { self.owner = owner }
        func cancel() { opening?.cancel(); reading?.cancel(); stream?.cancel() }
    }

    private struct Preferences: Codable {
        var enabled = false
        var seen = Set<UUID>()
        var browserNetworkAllowed: Bool?
        var relayReceipts: Bool?
    }
    private struct ManualRun {
        let sent = Date()
        let previousOutput: UUID?
        let previousRun: Date?
    }

    private let account: CTOSAccountStore
    private let vault: EncryptedVault
    @ObservationIgnored private let exchange: Exchange
    @ObservationIgnored private let agentTransport: AgentTransport
    @ObservationIgnored private let browserTransport: BrowserTransport
    @ObservationIgnored private var desktops: [UUID: Desktop] = [:]
    @ObservationIgnored private var cleanup: Task<Void, Never>?
    private var browserGeneration = UUID()
    private(set) var closingBrowsers = false
    private(set) var browserNotice: String?
    func dismissBrowserNotice() { browserNotice = nil }

    @ObservationIgnored private var running = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let enableEvents: Bool
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var eventSocket: DotReceiptSocket?
    @ObservationIgnored private var eventAuth: UUID?
    @ObservationIgnored private var eventGeneration = UUID()
    @ObservationIgnored private var awaitingEcho = Set<UUID>()
    private(set) var relayed: [UUID] = []
    private var failures = 0

    private var owner: String?
    private var prefs = Preferences()
    private var state = DotCloudState()
    private var manualRuns: [UUID: ManualRun] = [:]
    private(set) var busy = false
    private(set) var lastSeen: Date?
    private(set) var message: String?

    init(account: CTOSAccountStore, vault: EncryptedVault, browserTransport: BrowserTransport = .init(), enableEvents: Bool = false,
         agentTransport: AgentTransport = .init(),
         exchange: @escaping Exchange = { endpoint, token, command in
             try await CTOSAccountClient(endpoint: endpoint).dotRequest(command, bearer: token)
         }) {
        self.account = account
        self.vault = vault
        self.exchange = exchange
        self.agentTransport = agentTransport
        self.browserTransport = browserTransport
        self.enableEvents = enableEvents
    }

    // Hide even in-memory results synchronously while the window processes
    // sign-out or another account signs in to this browser profile.
    @ObservationIgnored private var cachedIdentity: (origin: String, user: String, record: String)?
    var identity: String? {
        guard let user = account.user, let endpoint = account.endpoint,
              [.connected, .offline, .unavailable].contains(account.state),
              !account.hasPendingRevocation, vault.state == .ready else { return nil }
        // The browser checks ownership on every input and frame. Cache only
        // the derived record name, never the live authorization checks above.
        if let cachedIdentity, cachedIdentity.origin == endpoint.origin, cachedIdentity.user == user.id {
            return cachedIdentity.record
        }
        let hash = SHA256.hash(data: Data((endpoint.origin + "\n" + user.id).utf8))
        let record = "dot-cloud-" + hash.map { String(format: "%02x", $0) }.joined()
        cachedIdentity = (endpoint.origin, user.id, record)
        return record
    }
    var enabled: Bool { owner != nil && owner == identity && prefs.enabled }
    var agentOwner: DotAgentOwner? {
        guard running, enabled, let owner else { return nil }
        return DotAgentOwner(identity: owner, authentication: account.authenticationContext, connection: generation)
    }

    func agentRequest(_ command: DotAgentCommand, owner: DotAgentOwner) async throws -> DotAgentResult {
        // Allow best-effort cleanup after Cloud has been switched off, but
        // never authenticate a previous account's request as a new user.
        func permitted() -> Bool {
            if case .cancel = command {
                return identity == owner.identity && account.authenticationContext == owner.authentication
            }
            return owner == agentOwner
        }
        guard permitted() else { throw CancellationError() }
        let result = try await account.withAuthenticatedSession { endpoint, bearer in
            try Task.checkCancellation()
            guard permitted() else { throw CancellationError() }
            do { return try await self.agentTransport.send(endpoint, bearer, command) }
            catch CTOSAccountError.unauthorized {
                // Account refresh can replay a closure. A terminal submission
                // has side effects and must only be issued once per approval.
                if case .start = command { throw CTOSAccountError.forbidden }
                throw CTOSAccountError.unauthorized
            }
        }
        guard permitted() else {
            // Opt-out may have happened after acceptance but before the ID
            // arrived. Clean up that task without revealing the reply.
            if case .start = command, result.message == nil {
                _ = try? await agentRequest(.cancel(result.id), owner: owner)
            }
            throw CancellationError()
        }
        return result
    }
    var browserNetworkAllowed: Bool { prefs.browserNetworkAllowed ?? true }
    var browserOwner: DotBrowserAccess.Owner? {
        guard running, enabled, browserNetworkAllowed, let owner else { return nil }
        return .init(identity: owner, authentication: account.authenticationContext, connection: browserGeneration)
    }

    func browserAccess() -> DotBrowserAccess? {
        guard let owner = browserOwner else { return nil }
        return DotBrowserAccess(owner: owner, current: { [weak self] in self?.browserOwner == owner },
            close: { [weak self] session in
                guard let self, browserOwner == owner else { return }
                do {
                    try await closeDesktop(session, for: owner)
                    if browserOwner == owner { desktops[session] = nil }
                } catch { /* Keep the tab ID in case network access is revoked. */ }
            },
            didClose: { [weak self] session in
                guard let self, browserOwner == owner else { return }
                desktops[session] = nil
            },
            connect: { [weak self] session in
                guard let self, browserOwner == owner else { throw CancellationError() }
                return try await openDesktop(session, for: owner)
            })
    }

    // Hiding a tab drops its stream but keeps its desktop on the Pi. Remember
    // the ID across reconnects without retaining pixels, cookies or credentials.
    private func openDesktop(_ id: UUID, for owner: DotBrowserAccess.Owner) async throws -> DotBrowserConnection {
        try Task.checkCancellation()
        let tab = Desktop(owner: owner)
        desktops.updateValue(tab, forKey: id)?.cancel()
        let opening = Task {
            try await account.withAuthenticatedSession { endpoint, bearer in
                guard self.browserOwner == owner, self.desktops[id] === tab else { throw CancellationError() }
                return try await self.browserTransport.open(endpoint, bearer, id)
            }
        }
        tab.opening = opening
        defer { tab.opening = nil }
        let result = try await withTaskCancellationHandler {
            try await opening.value
        } onCancel: { opening.cancel() }
        guard browserOwner == owner, desktops[id] === tab, !Task.isCancelled else {
            result.stream.cancel()
            throw CancellationError()
        }
        tab.stream = result.stream as? (any DotBrowserStream & AnyObject)
        return result
    }

    // Keep the disposable reader in the same revocation registry as the
    // streamed desktops. Never reuse a desktop's session or signed-in state.
    func skillReader(_ url: URL, session: UUID, owner: DotBrowserAccess.Owner) throws -> Task<DotSkillBrowserPage, Error> {
        guard browserOwner == owner, desktops[session] == nil else { throw CancellationError() }
        let tab = Desktop(owner: owner)
        desktops[session] = tab
        let reader = Task {
            defer { tab.reading = nil }
            return try await DotSkillBrowserPage.read(url, session: session) { command in
                try await self.account.withAuthenticatedSession { endpoint, bearer in
                    try Task.checkCancellation()
                    guard self.browserOwner == owner, self.desktops[session] === tab else { throw CancellationError() }
                    return try await self.browserTransport.read(endpoint, bearer, command)
                }
            }
        }
        tab.reading = reader
        return reader
    }

    // Closing must remain possible after revocation. Validate the original
    // principal again inside every authenticated operation, including retries.
    private func closeDesktop(_ id: UUID, for owner: DotBrowserAccess.Owner) async throws {
        try await account.withAuthenticatedSession { endpoint, bearer in
            guard self.running, self.enabled, self.identity == owner.identity,
                  self.account.authenticationContext == owner.authentication else { throw CancellationError() }
            try await self.browserTransport.close(endpoint, bearer, id)
        }
    }

    func setBrowserNetworkAllowed(_ value: Bool) {
        guard running, enabled, !closingBrowsers, let key = owner, browserNetworkAllowed != value else { return }
        let previous = browserOwner
        var next = prefs
        next.browserNetworkAllowed = value
        browserNotice = nil
        do { try vault.write(next, key: key) }
        catch {
            browserNotice = value ? "Couldn’t save the setting. Network access is still off." :
                "Network access is off for now. TACTIX Meridian couldn’t save the change to your profile."
            if value { return }
        }
        // Rotate only the browser capability. Cloud reminders, polling and chat
        // must continue through this change, including in other Atlas windows.
        prefs = next
        browserGeneration = UUID()
        guard !value, let previous else { return }
        let targets = desktops.compactMap { id, tab in tab.owner == previous ? id : nil }
        desktops.values.forEach { $0.cancel() }
        desktops.removeAll()
        guard !targets.isEmpty else { return }
        closingBrowsers = true
        let run = generation
        cleanup = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == run { closingBrowsers = false; cleanup = nil }
            }
            var failed = false
            for id in targets {
                guard !Task.isCancelled, generation == run, identity == previous.identity,
                      account.authenticationContext == previous.authentication else { return }
                do { try await closeDesktop(id, for: previous) }
                catch { failed = true }
            }
            guard failed, generation == run, identity == previous.identity,
                  account.authenticationContext == previous.authentication else { return }
            let message = "Couldn’t confirm that all cloud browser sessions closed. Any remaining sessions expire after 10 minutes of inactivity."
            browserNotice = [browserNotice, message].compactMap { $0 }.joined(separator: " ")
        }
    }

    var isConnected: Bool { enabled && lastSeen != nil && failures == 0 && account.state == .connected }
    var jobs: [DotCloudJob] { enabled ? state.jobs : [] }
    var canSummarize: Bool { enabled && state.canSummarize == true }
    var outputs: [DotCloudOutput] { enabled ? state.outputs : [] }
    var latestUpdate: String? { outputs.first.map { String($0.prompt.prefix(80)) } }
    var unread: Int { outputs.filter { !prefs.seen.contains($0.id) }.count }
    func awaitingResult(_ id: UUID) -> Bool { enabled && manualRuns[id] != nil }

    func start() {
        running = true
        accountChanged()
    }

    func stop() {
        running = false
        reset()
    }

    private func reset() {
        stopEvents()
        generation = UUID()
        browserGeneration = UUID()
        cleanup?.cancel()
        cleanup = nil
        closingBrowsers = false
        browserNotice = nil
        desktops.values.forEach { $0.cancel() }
        desktops.removeAll()
        alarm?.cancel()
        alarm = nil
        pending?.cancel()
        pending = nil
        failures = 0
        state = DotCloudState()
        manualRuns = [:]
        prefs = Preferences()
        owner = nil
        busy = false
        message = nil
        lastSeen = nil
    }

    func accountChanged() {
        guard running, owner != identity else { return }
        reset()
        guard let key = identity else { return }
        do {
            prefs = try vault.read(Preferences.self, key: key) ?? Preferences()
            owner = key
            if enabled { submit(.state) }
        } catch { message = "Unlock encrypted storage to load your Dot Cloud preferences." }
    }

    func setEnabled(_ value: Bool) {
        guard running, let owner, owner == identity, !busy else { return }
        var next = prefs
        next.enabled = value
        do {
            try vault.write(next, key: owner)
            reset()
            accountChanged()
        } catch { message = "Couldn’t save your Dot Cloud preferences on this Mac." }
    }

    func markRead() {
        guard enabled, let owner, unread > 0 else { return }
        var next = prefs
        next.seen = Set(outputs.map(\.id))
        let changed = next.seen.subtracting(prefs.seen)
        do {
            try vault.write(next, key: owner)
            prefs = next
            for id in changed { publish(.init(id: id, kind: .viewed), context: receiptContext) }
        } catch { message = "Couldn’t save the read status on this Mac." }
    }

    var relayReceipts: Bool { prefs.relayReceipts ?? true }

    func setRelayReceipts(_ value: Bool) {
        guard running, enabled, let owner, value != relayReceipts else { return }
        var next = prefs
        next.relayReceipts = value
        do {
            try vault.write(next, key: owner)
            prefs = next
            if value { startEvents() } else { stopEvents() }
        } catch {
            message = "Couldn’t save your receipt preference."
        }
    }

    // A separate metadata socket keeps receipts independent of browser
    // streaming and never replays a send across account or profile changes.
    var receiptContext: UUID? {
        guard running, enabled, enableEvents, relayReceipts, account.authenticationContext == eventAuth else { return nil }
        return eventGeneration
    }

    private func stopEvents() {
        eventGeneration = UUID()
        eventAuth = nil
        eventTask?.cancel()
        eventTask = nil
        eventSocket?.cancel()
        eventSocket = nil
        awaitingEcho.removeAll()
        relayed.removeAll()
    }

    private func startEvents() {
        guard enableEvents, running, enabled, relayReceipts else { return }
        let auth = account.authenticationContext
        if eventAuth != auth { stopEvents() }
        guard eventTask == nil else { return }
        eventAuth = auth
        let run = eventGeneration
        eventTask = Task { [weak self, account] in
            defer {
                if let self, self.eventGeneration == run, self.eventAuth == auth {
                    self.eventTask = nil
                    self.eventSocket = nil
                    self.awaitingEcho.removeAll()
                }
            }
            do {
                let socket = try await account.withAuthenticatedSession { endpoint, bearer in
                    guard self?.receiptContext == run else { throw CancellationError() }
                    let request = try await CTOSAccountClient(endpoint: endpoint).dotEventRequest(bearer: bearer)
                    let socket = DotReceiptSocket(request: request)
                    try await socket.connect()
                    return socket
                }
                defer { socket.cancel() }
                guard !Task.isCancelled, self?.receiptContext == run else { return }
                self?.eventSocket = socket
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let event = try await socket.next()
                        guard self?.receiptContext == run, self?.eventSocket === socket else { return }
                        self?.receive(event)
                    }
                } onCancel: { socket.cancel() }
            } catch { /* Reconnect on the next successful Pi refresh. */ }
        }
    }

    func publish(_ event: DotSignal, context: UUID?) {
        guard let context, context == receiptContext, let socket = eventSocket else { return }
        if event.kind == .read {
            guard awaitingEcho.count < 80 else { return }
            awaitingEcho.insert(event.id)
        }
        Task { [weak self] in
            guard self?.receiptContext == context, self?.eventSocket === socket else { return }
            do { try await socket.send(event) } catch { socket.cancel() }
        }
    }

    private func receive(_ event: DotSignal) {
        if event.kind == .read, awaitingEcho.remove(event.id) != nil {
            relayed.append(event.id)
            if relayed.count > 80 { relayed.removeFirst() }
        }
        // Only shared Pi outputs can be marked viewed by another live device.
        // A peer can never manufacture a Dot read or reaction on this Mac.
        guard event.kind == .viewed, let owner, !prefs.seen.contains(event.id),
              outputs.contains(where: { $0.id == event.id }) else { return }
        var next = prefs
        next.seen = next.seen.intersection(outputs.map(\.id))
        next.seen.insert(event.id)
        do {
            try vault.write(next, key: owner)
            prefs = next
        } catch { message = "Couldn’t save the read status on this Mac." }
    }

    /// At most one operation per profile. A failed write is never replayed by
    /// polling. Only the account client's authenticated 401 retry is permitted.
    func submit(_ command: DotCloudCommand, failure: (@MainActor (String) -> Void)? = nil,
                success: (@MainActor () -> Void)? = nil) {
        guard running, enabled, !busy else { return }
        let run = generation
        let context = account.authenticationContext
        alarm?.cancel()
        busy = true
        pending = Task { [weak self] in
            guard let self, run == generation, !Task.isCancelled else { return }
            let result: Result<DotCloudState, Error>
            do {
                result = .success(try await account.withAuthenticatedSession { endpoint, bearer in
                    guard run == self.generation, self.enabled, self.account.authenticationContext == context else { throw CancellationError() }
                    return try await self.exchange(endpoint, bearer, command)
                })
            } catch { result = .failure(error) }
            guard run == generation else { return }
            busy = false
            pending = nil
            guard !Task.isCancelled, enabled, account.authenticationContext == context else {
                reset()
                accountChanged()
                return
            }
            var delay: TimeInterval
            switch result {
            case .success(let response):
                if case .run(let id, _) = command {
                    manualRuns[id] = ManualRun(previousOutput: outputs.first { $0.jobID == id }?.id,
                                               previousRun: jobs.first { $0.id == id }?.lastRun)
                }
                if case .pause(let id, true) = command { manualRuns[id] = nil }
                state = response
                manualRuns = manualRuns.filter { id, run in
                    guard let job = response.jobs.first(where: { $0.id == id }),
                          run.sent.timeIntervalSinceNow > -90,
                          job.lastError == nil || job.lastRun == run.previousRun else { return false }
                    return response.outputs.first(where: { $0.jobID == id })?.id == run.previousOutput
                }
                failures = 0
                lastSeen = .now
                message = nil
                let next = jobs.filter { !$0.paused }.map(\.nextRun).min()
                delay = next.map { min(90, max(20, $0.timeIntervalSinceNow + 8)) } ?? 180
                if !manualRuns.isEmpty { delay = 8 }
                startEvents()
                success?()
            case .failure(let error):
                failures = min(failures + 1, 5)
                delay = min(600, Double(30 << failures))
                message = Self.describe(error)
                failure?(Self.describe(error))
            }
            guard run == generation, enabled else { return }
            alarm = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.submit(.state)
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error as? CTOSAccountError {
        case .http(400), .http(422): "Check the task details and schedule."
        case .http(404): "Dot Cloud couldn’t find this task or service. Refresh to check again."
        case .http(409): "The task changed or Dot Cloud is at its task limit. Refresh to check again."
        case .rateLimited: "Please wait a moment before trying again."
        case .forbidden: "This account hasn’t been enabled for Dot Cloud."
        case .unauthorized: "Sign in to TACTIX Meridian again to see cloud tasks."
        case .invalidResponse, .responseTooLarge: "Dot Cloud returned unreadable task data."
        default: "Couldn’t confirm the latest Dot Cloud activity. Refresh before repeating a change."
        }
    }
}
