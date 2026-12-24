import Foundation
import Observation

/// One foreground voice session per Dot window. Each capture, model response
/// and utterance belongs to a specific turn. The mic is off during replies.
@MainActor @Observable final class DotCallSession {
    enum Phase { case idle, connecting, listening, thinking, speaking, muted }

    private(set) var phase = Phase.idle
    private(set) var startedAt: Date?
    private(set) var muted = false
    private(set) var caption = ""
    private(set) var notice: String?
    private(set) var level = 0.0
    var active: Bool { phase != .idle }
    var canSend: Bool { phase == .listening && !caption.isEmpty }
    var canInterrupt: Bool { phase == .speaking || phase == .thinking }

    @ObservationIgnored private let input: any DotCallInput
    @ObservationIgnored private let output: any DotCallOutput
    @ObservationIgnored private let silence: Duration
    @ObservationIgnored private let settling: Duration
    @ObservationIgnored private let idle: Duration
    @ObservationIgnored private weak var dot: DotStore?
    @ObservationIgnored private var valid: (() -> Bool)?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var turn = UUID()
    @ObservationIgnored private var response: UUID?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var lastSound: ContinuousClock.Instant?

    init(input: (any DotCallInput)? = nil, output: (any DotCallOutput)? = nil,
         silence: Duration = .milliseconds(1150), settling: Duration = .milliseconds(260),
         idle: Duration = .seconds(45)) {
        self.input = input ?? DictationService()
        self.output = output ?? DotCallSpeech()
        self.silence = silence
        self.settling = settling
        self.idle = idle
    }

    func start(dot: DotStore, assistant: AssistantStore, current: @escaping () -> Bool) {
        end()
        let provider = assistant.configuration.provider
        let key = assistant.groqCredentialID
        assistant.refreshDotConfiguration()
        self.dot = dot
        valid = { [weak dot, weak assistant] in
            guard let dot, let assistant else { return false }
            return dot.storageAvailable && !dot.paused && assistant.storageAvailable
                && assistant.configuration.provider == provider && assistant.groqCredentialID == key && current()
        }
        guard validate() else { return }
        guard !dot.isRunning, !assistant.isSending else {
            end("Finish the current request before calling.")
            return
        }
        if let reason = assistant.providerAvailability.reason { end(reason); return }
        observe(generation)
        listen()
    }

    // Observe the shared profile even if the sheet is not being redrawn. Never
    // read a scheduled job or a reply from another window out loud.
    private func observe(_ id: UUID) {
        let running = withObservationTracking {
            _ = valid?()
            return dot?.isRunning == true
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == id, self.validate() else { return }
                self.observe(id)
            }
        }
        guard phase == .thinking, let response, let dot else { return }
        if running && dot.liveMessages.last?.id == response { return }
        guard let reply = dot.archivedMessages.last(where: { $0.id == response && !$0.isStreaming }),
              reply.role == .assistant else {
            end(dot.error ?? "The reply stopped. You can start a new call.")
            return
        }
        self.response = nil
        let text = DotCallSpeech.spokenText(reply.content)
        guard !text.isEmpty, !AtlasSearchQuery.looksSensitive(text) else {
            end("Check the reply in chat. It couldn’t be read aloud.")
            return
        }
        phase = .speaking
        caption = text
        let token = turn
        timeout(after: .seconds(180), message: "Speech playback stopped. The reply is in chat.")
        output.speak(text) { [weak self] finished in
            guard let self, self.turn == token, self.phase == .speaking, self.validate() else { return }
            if finished { self.resume() }
            else { self.end("Speech playback was interrupted. The reply is in chat.") }
        }
    }

    private func validate() -> Bool {
        guard valid?() == true else {
            end("The call ended. Check your active profile and assistant settings.")
            return false
        }
        return true
    }

    private func listen() {
        guard validate(), !muted else { return }
        resetTurn()
        phase = .connecting
        let token = turn
        timeout(after: .seconds(60), message: "Check microphone and speech permissions, then try again.")
        input.listen(onDevice: true) { [weak self] event in
            guard let self, token == self.turn, self.validate() else { return }
            self.receive(event)
        }
    }

    private func receive(_ event: DictationService.Event) {
        switch event {
        case .listening:
            phase = .listening
            if startedAt == nil { startedAt = Date() }
            timeout(after: idle, message: "The microphone timed out. Start another call when you’re ready.")
        case .level(let value):
            level = value
            if value > 0.35 { lastSound = .now }
        case .text(let raw):
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text != caption else { return }
            guard text.utf8.count <= 6_000, !AtlasSearchQuery.looksSensitive(text) else {
                end("Try a shorter message without passwords or keys.")
                return
            }
            caption = text
            transition?.cancel()
            guard !text.isEmpty else { return }
            after(silence) { $0.finishIfQuiet() }
        case .finished:
            if canSend { send() }
            else { end("I didn’t catch that. Check your microphone and try again.") }
        case .failed(let reason): end(reason)
        }
    }

    // Recognition can pause in the middle of speech. Keep listening if the
    // input meter still detects voice just before the silence threshold.
    private func finishIfQuiet() {
        if let lastSound, lastSound.duration(to: .now) < .milliseconds(400) {
            after(.milliseconds(300)) { $0.finishIfQuiet() }
        } else { send() }
    }

    func send() {
        guard canSend, validate(), let dot else { return }
        let text = caption
        resetTurn()
        phase = .thinking
        caption = text
        let previous = dot.archivedMessages.last?.id
        guard dot.send(text, voice: true) else { end(dot.error ?? "Couldn’t send your message."); return }
        if !dot.isRunning, let reply = dot.archivedMessages.last, reply.id != previous, reply.contextTitle == "Memory" {
            response = reply.id
            observe(generation)
            return
        }
        guard let answer = dot.liveMessages.last, answer.isStreaming else {
            end(dot.error ?? "Couldn’t send your message. Check the assistant settings.")
            return
        }
        response = answer.id
    }

    func toggleMute() {
        guard active, validate() else { return }
        muted.toggle()
        switch phase {
        case .connecting, .listening:
            resetTurn()
            phase = .muted
        case .muted: listen()
        default: break
        }
    }

    func interrupt() {
        guard canInterrupt, validate() else { return }
        resume()
    }

    private func resume() {
        resetTurn()
        guard !muted else { phase = .muted; return }
        phase = .connecting
        // Avoid transcribing the last syllable from the speakers.
        after(settling) { $0.listen() }
    }

    private func after(_ delay: Duration, perform: @escaping (DotCallSession) -> Void) {
        transition?.cancel()
        let token = turn
        transition = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.turn == token, self.validate() else { return }
            perform(self)
        }
    }

    private func timeout(after interval: Duration, message: String) {
        watchdog?.cancel()
        let token = turn
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self, self.turn == token else { return }
            self.end(message)
        }
    }

    private func resetTurn() {
        turn = UUID()
        transition?.cancel()
        transition = nil
        watchdog?.cancel()
        watchdog = nil
        input.stop()
        output.stop()
        if let response, let dot, dot.isRunning, dot.liveMessages.last?.id == response { dot.cancel() }
        response = nil
        lastSound = nil
        level = 0
        caption = ""
    }

    func end(_ reason: String? = nil) {
        generation = UUID()
        resetTurn()
        phase = .idle
        muted = false
        startedAt = nil
        dot = nil
        valid = nil
        notice = reason
    }
}
