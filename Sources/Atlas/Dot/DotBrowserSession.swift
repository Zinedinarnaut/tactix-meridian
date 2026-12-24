import Foundation
import CoreGraphics
import Observation
import QuartzCore

enum DotBrowserPolicy {
    static func destination(_ input: String, provider: SearchProvider) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = AddressResolver.directURL(text) { return allowed(url) ? url : nil }
        guard !text.contains("://"), URLComponents(string: text)?.scheme == nil,
              let terms = try? AtlasSearchQuery.validate(text) else { return nil }
        let url = provider.url(for: terms)
        return allowed(url) ? url : nil
    }

    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              !url.absoluteString.lowercased().contains("ctos_"),
              let decoded = url.absoluteString.removingPercentEncoding,
              !decoded.lowercased().contains("ctos_"), !AtlasSearchQuery.looksSensitive(decoded) else { return false }
        return ResearchSource(title: "", url: url).publicURL != nil
    }
}

/// The worker counts frame acknowledgements and input against the same
/// 256 commands/s ceiling. Budget 120 for input, allowing a short burst to
/// finish clicks or keystrokes. Idle time never accumulates extra credit.
struct DotBrowserInputPace {
    private static let interval = Duration.nanoseconds(8_333_334)
    private var next = ContinuousClock.now

    /// A nil deadline reserves this slot. Otherwise retry at the given time.
    mutating func reserve(at now: ContinuousClock.Instant, urgent: Bool) -> ContinuousClock.Instant? {
        let ready = urgent ? next.advanced(by: .milliseconds(-33)) : next
        guard ready <= now else { return ready }
        next = max(now, next).advanced(by: Self.interval)
        return nil
    }
}

/// Each outer tab owns one temporary desktop. Switching away drops the socket,
/// focus and pixels. Reconnecting never replays pointer, key or text input.
@MainActor @Observable final class DotBrowserSession {
    let identifier = UUID()
    private(set) var title: String?
    private(set) var expired = false
    private(set) var loading = false
    private(set) var revision = 0
    private(set) var message: String?
    private(set) var requestedURL: URL?
    private var presented = false
    // Decoded frames update the active surface directly. A captured image
    // remains available for explicit attachments without driving SwiftUI.
    @ObservationIgnored private weak var display: CALayer?
    @ObservationIgnored private var image: CGImage? {
        didSet { display?.contents = image }
    }
    private let access: DotBrowserAccess?
    private let lifetime: Duration
    private let retryDelay: Duration
    private let heartbeatInterval: Duration
    private let heartbeatTimeout: Duration
    private var stream: (any DotBrowserStream)?
    @ObservationIgnored private var previouslyAttached = false
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var expiryDeadline = ContinuousClock.now
    @ObservationIgnored private var inputWake: Task<Void, Never>?
    @ObservationIgnored private var pace = DotBrowserInputPace()
    @ObservationIgnored private var outgoing: [DotBrowserCommand] = []
    @ObservationIgnored private var pendingURL: URL?
    @ObservationIgnored private var assistantControl = true
    @ObservationIgnored private var started = false
    @ObservationIgnored private var attempts = 0

    init(access: DotBrowserAccess? = nil, lifetime: Duration = .seconds(600), retryDelay: Duration = .milliseconds(750),
         heartbeatInterval: Duration = .seconds(12), heartbeatTimeout: Duration = .seconds(6)) {
        self.access = access
        self.lifetime = lifetime
        self.retryDelay = retryDelay
        self.heartbeatInterval = heartbeatInterval
        self.heartbeatTimeout = heartbeatTimeout
    }

    var connected: Bool { access?.current() == true }
    var live: Bool { stream != nil && presented && connected }
    var frame: CGImage? { connected && presented ? image : nil }
    // The stream is installed only after a validated handshake frame. Don't
    // subscribe input focus or controls to each subsequent image replacement.
    var acceptsInput: Bool { live && !loading }

    func attachDisplay(_ layer: CALayer) {
        if display !== layer {
            display?.contents = nil
            display = layer
        }
        layer.contents = frame
    }

    func detachDisplay(_ layer: CALayer) {
        guard display === layer else { return }
        layer.contents = nil
        display = nil
    }

    func show(assistantControl: Bool) {
        guard !presented else { return }
        presented = true
        self.assistantControl = assistantControl
        if !expired { reconnect() }
    }

    func hide() {
        guard presented else { return }
        presented = false
        pendingURL = nil
        disconnect()
    }

    func reset() {
        presented = false
        expiry?.cancel()
        expiry = nil
        let socket = stream
        let shouldClose = started && connected
        disconnect(cancel: !shouldClose)
        if shouldClose, let access {
            let id = identifier
            Task {
                defer { socket?.cancel() }
                guard access.current() else { return }
                if let socket, (try? await socket.send(.close)) != nil { access.didClose?(id); return }
                await access.close(id)
            }
        }
        started = false
        previouslyAttached = false
        expired = false
        requestedURL = nil
        pendingURL = nil
        title = nil
        message = nil
    }

    private func disconnect(cancel: Bool = true) {
        revision &+= 1
        reader?.cancel()
        reader = nil
        heartbeat?.cancel()
        heartbeat = nil
        inputWake?.cancel()
        inputWake = nil
        pace = DotBrowserInputPace()
        writer?.cancel()
        writer = nil
        if cancel { stream?.cancel() }
        stream = nil
        outgoing.removeAll()
        image = nil
        loading = false
    }

    @discardableResult func open(_ url: URL) -> Bool {
        guard assistantControl, presented, connected, DotBrowserPolicy.allowed(url) else { return false }
        requestedURL = url
        if acceptsInput {
            enqueue(.navigate(url))
        } else {
            pendingURL = url
            if !loading { reconnect() }
        }
        restartExpiry()
        return true
    }

    func setControl(_ assistant: Bool) {
        guard assistantControl != assistant else { return }
        assistantControl = assistant
        pendingURL = nil
        outgoing.removeAll()
        guard acceptsInput else { return }
        enqueue(assistant ? .giveBack : .takeOver)
        restartExpiry()
    }

    /// Called only by the focused view or a direct mouse event. A hover alone
    /// never takes control and background input cannot reach a different tab.
    func input(_ event: DotBrowserCommand) {
        guard !assistantControl, acceptsInput else { return }
        switch event {
        case .pointer, .scroll, .key, .text: break
        default: return
        }
        enqueue(event)
        if case .pointer(_, _, .move, _) = event { return }
        restartExpiry()
    }

    func reconnect() {
        guard presented, connected else { return }
        attempts = 0
        expired = false
        restartExpiry()
        start()
    }

    private func start(after delay: Duration = .zero) {
        disconnect()
        guard let access, presented, access.current() else { return }
        let ticket = revision
        let id = identifier
        started = true
        loading = true
        message = nil
        reader = Task { [weak self] in
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                try Task.checkCancellation()
                guard access.current() else { return }
                let connection = try await access.connect(id)
                guard !Task.isCancelled, self?.revision == ticket, access.current() else {
                    connection.stream.cancel()
                    return
                }
                try self?.accept(connection.first, first: connection.stream)
                for try await next in connection.stream.frames(session: id) {
                    guard self?.revision == ticket, !Task.isCancelled else { return }
                    guard access.current() else { self?.disconnect(); return }
                    try self?.accept(next)
                }
                guard self?.revision == ticket, !Task.isCancelled else { return }
                self?.failed(CTOSAccountError.offline)
            } catch {
                guard self?.revision == ticket, !Task.isCancelled else { return }
                self?.failed(error)
            }
        }
    }

    private func accept(_ frame: DotBrowserFrame, first: (any DotBrowserStream)? = nil) throws {
        guard frame.session == identifier else { throw CTOSAccountError.invalidResponse }
        image = frame.image
        if let name = frame.title, name != title { title = name }
        guard let first else { attempts = 0; return }
        stream = first
        previouslyAttached = true
        let ticket = revision
        heartbeat = Task { [weak self, heartbeatInterval, heartbeatTimeout] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: heartbeatInterval)
                    guard self?.revision == ticket else { return }
                    guard self?.connected == true else { self?.disconnect(); return }
                    // A still desktop deliberately sends no frames. Detect a
                    // lost link via pong instead of timing out quiet pages.
                    // The deadline cancels the socket even if ping never returns.
                    let deadline = Task { [weak self] in
                        do { try await Task.sleep(for: heartbeatTimeout) } catch { return }
                        guard !Task.isCancelled, self?.revision == ticket else { return }
                        self?.failed(CTOSAccountError.offline)
                    }
                    defer { deadline.cancel() }
                    try await first.ping()
                } catch {
                    if self?.revision == ticket, !Task.isCancelled { self?.failed(CTOSAccountError.offline) }
                    return
                }
            }
        }
        loading = false
        enqueue(assistantControl ? .giveBack : .takeOver)
        if assistantControl, let pendingURL { enqueue(.navigate(pendingURL)) }
        pendingURL = nil
    }

    private func enqueue(_ event: DotBrowserCommand) {
        guard stream != nil, presented, connected else { return }
        // Coalesce only consecutive movement. Never discard, reorder or merge
        // a button transition with a move or a keyboard action.
        switch (outgoing.last, event) {
        case (.pointer(_, _, .move, let before), .pointer(_, _, .move, let after)) where before == after:
            outgoing[outgoing.count - 1] = event
        case (.scroll(let oldX, let oldY, let before), .scroll(let x, let y, let dy))
            where oldX == x && oldY == y && before.signum() == dy.signum():
            outgoing[outgoing.count - 1] = .scroll(x: x, y: y, dy: min(1500, max(-1500, before + dy)))
        default:
            guard outgoing.count < 256 else { failed(DotBrowserFailure.busy); return }
            outgoing.append(event)
        }
        // Mixed motion events must not bypass pacing. A button/key can
        // still wake the writer to flush the coordinate just before it.
        if inputWake != nil {
            if event.isMotion { return }
            inputWake?.cancel()
            inputWake = nil
        }
        drain()
    }

    private func drain() {
        guard writer == nil, let stream else { return }
        let ticket = revision
        writer = Task(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled, let self, revision == ticket {
                guard connected else { disconnect(); return }
                guard !outgoing.isEmpty else { writer = nil; return }
                let urgent = !outgoing[0].isMotion || (outgoing.count > 1 && !outgoing[1].isMotion)
                if let deadline = pace.reserve(at: .now, urgent: urgent) {
                    writer = nil
                    inputWake = Task { [weak self] in
                        do { try await Task.sleep(until: deadline, tolerance: .microseconds(200), clock: .continuous) }
                        catch { return }
                        guard !Task.isCancelled, let self, revision == ticket else { return }
                        inputWake = nil
                        drain()
                    }
                    return
                }
                let input = outgoing.removeFirst()
                do { try await stream.send(input) }
                catch {
                    if revision == ticket, !Task.isCancelled { failed(error) }
                    return
                }
            }
        }
    }

    private func restartExpiry() {
        // A trackpad scroll can emit hundreds of events. Move a deadline
        // instead of cancelling and spawning a timer for every event.
        expiryDeadline = .now.advanced(by: lifetime)
        guard expiry == nil else { return }
        expiry = Task { [weak self] in
            while !Task.isCancelled, let deadline = self?.expiryDeadline {
                if deadline <= .now {
                    self?.expiry = nil
                    self?.failed(DotBrowserFailure.expired)
                    return
                }
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
        }
    }

    private func failed(_ error: Error) {
        // A quick switch back can reach the broker just before the previous
        // socket has released the desktop lock. Retry only existing sessions.
        if error as? DotBrowserFailure == .busy, previouslyAttached, loading,
           attempts < 2, presented, connected {
            attempts += 1
            start(after: .milliseconds(175 * attempts))
            return
        }
        if (error is URLError || error as? CTOSAccountError == .offline),
           attempts < 3, presented, connected {
            attempts += 1
            start(after: retryDelay * attempts)
            return
        }
        disconnect()
        pendingURL = nil
        if error as? DotBrowserFailure == .expired {
            expired = true
            access?.didClose?(identifier)
            started = false
            previouslyAttached = false
            title = nil
            requestedURL = nil
        }
        message = Self.describe(error)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case DotBrowserFailure.expired: "This desktop expired after 10 minutes of inactivity."
        case DotBrowserFailure.blocked: "The browser blocked this action. Try a public HTTPS page."
        case DotBrowserFailure.busy, CTOSAccountError.rateLimited: "The browser is busy. Try again in a moment."
        case CTOSAccountError.unauthorized: "Sign in to TACTIX Meridian to use Dot Cloud."
        case CTOSAccountError.forbidden: "This account can’t use the cloud browser."
        case CTOSAccountError.invalidResponse: "The browser stream was interrupted."
        default: "Couldn’t reach the cloud browser. Check the connection and reconnect."
        }
    }
}
