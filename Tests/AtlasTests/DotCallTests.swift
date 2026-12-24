import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot hands-free calls", .serialized)
struct DotCallTests {
    @MainActor private final class Microphone: DotCallInput {
        var local: [Bool] = []
        var callbacks: [(DictationService.Event) -> Void] = []
        var listening = false
        func listen(onDevice: Bool, event: @escaping (DictationService.Event) -> Void) {
            local.append(onDevice)
            callbacks.append(event)
            listening = true
            event(.listening)
        }
        func stop() { listening = false }
        func emit(_ event: DictationService.Event) { callbacks.last?(event) }
    }

    @MainActor private final class Speaker: DotCallOutput {
        var spoken: [String] = []
        var completions: [(Bool) -> Void] = []
        var speaking = false
        func speak(_ text: String, completion: @escaping (Bool) -> Void) {
            spoken.append(text)
            completions.append(completion)
            speaking = true
        }
        func stop() { speaking = false }
    }

    @MainActor private final class Fixture {
        let workspace: WorkspaceFixture
        let dot: DotStore
        let mic = Microphone()
        let speaker = Speaker()
        let call: DotCallSession
        var foreground = true

        init(idle: Duration = .seconds(5)) throws {
            workspace = try WorkspaceFixture()
            dot = DotStore(vault: workspace.vault)
            dot.start(assistant: workspace.store)
            call = DotCallSession(input: mic, output: speaker, silence: .milliseconds(40),
                                  settling: .milliseconds(10), idle: idle)
        }

        func start() {
            call.start(dot: dot, assistant: workspace.store) { [weak self] in self?.foreground == true }
        }

        func clean() {
            call.end()
            dot.stop()
            workspace.clean()
        }
    }

    @Test func voiceMemoryCommandsSpeakTheLocalReceiptAndResume() async throws {
        let f = try Fixture()
        defer { f.clean() }
        f.start()
        f.mic.emit(.text("Remember that I prefer tea"))
        f.mic.emit(.finished)
        try await f.workspace.wait { f.call.phase == .speaking }
        #expect(f.speaker.spoken.count == 1 && f.workspace.apple.requests.isEmpty)
        #expect(f.dot.memories.first?.text == "I prefer tea")
        f.speaker.completions[0](true)
        try await f.workspace.wait { f.call.phase == .listening }
    }

    @Test func twoTurnsWithSilenceAndFinalResultWithoutFeedbackOrDuplicates() async throws {
        let f = try Fixture()
        defer { f.clean() }
        f.start()
        #expect(f.call.phase == .listening && f.call.startedAt != nil)
        f.mic.emit(.text("Tell"))
        f.mic.emit(.text("Tell me a story"))
        try await f.workspace.wait { f.call.phase == .speaking }
        #expect(!f.mic.listening && f.speaker.spoken == ["local-answer"])
        #expect(f.dot.messages.map(\.content) == ["Tell me a story", "local-answer"])
        f.mic.emit(.finished)
        #expect(f.workspace.apple.requests.count == 1)
        f.speaker.completions[0](true)
        try await f.workspace.wait { f.call.phase == .listening }
        #expect(f.mic.local == [true, true])
        f.mic.callbacks[0](.text("stale"))
        #expect(f.call.caption.isEmpty)
        f.mic.emit(.text("What happened next"))
        f.mic.emit(.finished)
        #expect(!f.mic.listening && f.call.phase == .thinking)
        try await f.workspace.wait { f.speaker.spoken.count == 2 }
        #expect(f.workspace.apple.requests.last?.history.map(\.content) == ["Tell me a story", "local-answer"])
        f.call.toggleMute()
        f.speaker.completions[1](true)
        #expect(f.call.phase == .muted && !f.mic.listening)
        f.call.toggleMute()
        #expect(f.mic.listening && f.call.phase == .listening)
    }

    @Test func muteDropsUnsentWordsAndInterruptStopsReplyImmediately() async throws {
        let f = try Fixture()
        defer { f.clean() }
        f.start()
        f.mic.emit(.text("Discard this"))
        f.call.toggleMute()
        f.mic.emit(.finished)
        #expect(!f.mic.listening && f.call.phase == .muted && f.call.caption.isEmpty)
        f.call.toggleMute()
        f.mic.emit(.text("One message"))
        f.call.send()
        try await f.workspace.wait { f.call.phase == .speaking }
        f.call.interrupt()
        #expect(!f.speaker.speaking)
        try await f.workspace.wait { f.call.phase == .listening }
        f.speaker.completions[0](false)
        #expect(f.mic.listening && f.workspace.apple.requests.count == 1)
        f.call.end()
        f.mic.emit(.text("After hangup"))
        f.mic.emit(.finished)
        #expect(!f.mic.listening && !f.call.active && f.call.caption.isEmpty && !f.dot.isRunning)
    }

    @Test func endedCallCancelsOnlyItsOwnRequest() async throws {
        let f = try Fixture()
        defer { f.clean() }
        f.workspace.apple.time = .seconds(2)
        f.start()
        f.mic.emit(.text("Slow response"))
        f.mic.emit(.finished)
        try await f.workspace.wait { f.workspace.apple.requests.count == 1 }
        f.call.end()
        #expect(!f.dot.isRunning && !f.call.active)
        f.start()
        #expect(f.dot.send("Other window"))
        f.call.end()
        #expect(f.dot.isRunning && f.speaker.spoken.isEmpty)
    }

    @Test func lossOfForegroundPermissionAndProfilePauseNeverSendPartialText() async throws {
        let f = try Fixture()
        defer { f.clean() }
        f.start()
        f.mic.emit(.text("Private words"))
        f.foreground = false
        f.mic.emit(.finished)
        #expect(!f.call.active && !f.mic.listening)
        f.foreground = true
        f.start()
        f.mic.emit(.text("Discard this too"))
        f.dot.setPaused(true)
        try await f.workspace.wait { !f.call.active }
        #expect(!f.mic.listening && f.workspace.apple.requests.isEmpty)
        f.dot.setPaused(false)
        f.start()
        f.dot.stop()
        try await f.workspace.wait { !f.call.active }
        #expect(!f.mic.listening && f.workspace.apple.requests.isEmpty)
    }

    @Test func failuresSilenceAndSensitiveInputReleaseTheMicrophone() async throws {
        let f = try Fixture(idle: .milliseconds(60))
        defer { f.clean() }
        f.start()
        f.mic.emit(.failed("Permission denied"))
        #expect(!f.mic.listening && f.call.notice == "Permission denied")
        f.start()
        f.mic.emit(.text("password: example"))
        #expect(!f.mic.listening && f.call.notice != nil && f.call.caption.isEmpty)
        f.start()
        try await f.workspace.wait { !f.call.active }
        #expect(!f.mic.listening && f.workspace.apple.requests.isEmpty)
        f.workspace.apple.fail = true
        f.start()
        f.mic.emit(.text("Fail this request"))
        f.mic.emit(.finished)
        try await f.workspace.wait { !f.call.active }
        #expect(!f.mic.listening && f.speaker.spoken.isEmpty && f.call.notice != nil)
    }

    @Test func speakableReplyAvoidsMarkupAndLongCode() {
        let text = DotCallSpeech.spokenText("**Read** [the guide](https://example.org)\n\n```swift\nfatalError()\n```")
        #expect(text.contains("Read the guide") && !text.contains("https") && !text.contains("fatalError"))
        #expect(DotCallSpeech.spokenText(String(repeating: "Word ", count: 600)).hasSuffix("The rest is in chat."))
    }
}
