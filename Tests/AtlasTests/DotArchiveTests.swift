#if ATLAS_RUST_DOT
import Foundation
import Testing
@testable import Atlas

/// Independent copy of the 0.31 archive schema, for both directions of a rollback.
private struct PreviousTurn: Codable, Sendable {
    var question: AssistantMessage?
    var answer: AssistantMessage
    var provider: AssistantProvider? = .apple
    var save = true
    var unread = false
    var jobID: UUID?
}

@MainActor @Suite("Rust Dot encrypted archive", .serialized)
struct DotArchiveTests {
    private let name = "dot-chat"

    @Test func legacyRecordSurvivesOpenAppendAndRollback() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let url = try f.vault.recordURL(for: name)
        let id = UUID()
        let first = PreviousTurn(question: .init(role: .user, content: "old 🦀"),
                                 answer: .init(role: .assistant, content: "old answer"), unread: true, jobID: id)
        try f.vault.write([first], key: name)
        let original = try Data(contentsOf: url)
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        #expect(dot.unread == 1 && dot.messages.first?.id == first.question?.id)
        #expect(try Data(contentsOf: url) == original)
        dot.receipt("test message", "new private text")
        dot.markRead()
        dot.stop()
        let decoded = try #require(try f.vault.read([PreviousTurn].self, key: name))
        #expect(decoded.count == 2 && decoded.first?.jobID == id)
        #expect(decoded.first?.answer.id == first.answer.id && decoded.last?.answer.content == "new private text")
        #expect(decoded.allSatisfy { !$0.unread })
        let updated = try Data(contentsOf: url)
        #expect(updated != original && updated.range(of: Data("new private text".utf8)) == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        dot.start(assistant: f.store)
        #expect(dot.messages.count == 4 && dot.unread == 0)
    }

    @Test func latestSnapshotWinsUnderLoadAndProfilesStaySeparate() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try f.vault.write("unrelated", key: "sentinel")
        let other = f.vault.scopedProfile(UUID())
        let assistant = AssistantStore(defaults: f.defaults, vault: other)
        let a = DotStore(vault: f.vault), b = DotStore(vault: other)
        a.start(assistant: f.store)
        b.start(assistant: assistant)
        for i in 0..<120 {
            a.receipt("first \(i)", "reply \(i)")
            if i == 35 { b.receipt("second", "independent") }
        }
        a.stop()
        b.stop()
        a.start(assistant: f.store)
        b.start(assistant: assistant)
        #expect(a.messages.count == 160 && a.messages.first?.content == "first 40")
        #expect(a.messages.last?.content == "reply 119")
        #expect(b.messages.map(\.content) == ["second", "independent"])
        #expect(try f.vault.read(String.self, key: "sentinel") == "unrelated")
        // Moving a ciphertext to a different profile must fail authentication.
        let replay = try Data(contentsOf: other.recordURL(for: name))
        let cipher = try #require(try f.vault.backgroundCipher(for: name))
        #expect(throws: VaultError.corruptRecord) { try cipher.open(replay) }
    }

    @Test func clearAndPrivacySwitchOrderBeforeNextWrite() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        let settings = AssistantStore(defaults: f.defaults, vault: f.vault)
        dot.start(assistant: f.store)
        let url = try f.vault.recordURL(for: name)
        dot.receipt("never resurrect", String(repeating: "x", count: 32_768))
        settings.clearConversationHistory()
        #expect(dot.flushChat() && !FileManager.default.fileExists(atPath: url.path))
        for i in 0..<10 { dot.receipt("old \(i)", "test") }
        settings.configuration.saveConversationHistory = false
        settings.configuration.saveConversationHistory = true
        #expect(dot.flushChat() && !FileManager.default.fileExists(atPath: url.path))
        dot.receipt("new", "only")
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.messages.map(\.content) == ["new", "only"])
    }

    @Test func changedCiphertextIsPreservedAndTheErrorIsReported() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        dot.receipt("old", "first")
        #expect(dot.flushChat())
        let url = try f.vault.recordURL(for: name)
        let newer = PreviousTurn(answer: .init(role: .assistant, content: "other writer"))
        try f.vault.write([newer], key: name)
        let before = try Data(contentsOf: url)
        dot.receipt("new", "unsaved")
        #expect(!dot.flushChat())
        dot.dismissError()
        #expect(dot.archiveUnsaved && dot.messages.last?.content == "unsaved")
        #expect(!dot.send("do not silently lose another message"))
        dot.retryArchive()
        #expect(dot.archiveUnsaved)
        #expect(try Data(contentsOf: url) == before)
        #expect(try f.vault.read([PreviousTurn].self, key: name)?.last?.answer.id == newer.answer.id)
    }

    @Test func quitBlocksLateReceiptsAndCancellationResumesSaving() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        dot.receipt("1", "saved")
        #expect(dot.prepareForQuit())
        dot.receipt("2", "late")
        #expect(!dot.send("too late"))
        dot.cancelQuit()
        dot.receipt("3", "resumed")
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.messages.map(\.content) == ["1", "saved", "3", "resumed"])
    }

    @Test func encodingRunsOffMainAndSkipsIntermediateSnapshots() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let cipher = try #require(try f.vault.backgroundCipher(for: name))
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        struct Slow: Encodable, Sendable {
            let entered: DispatchSemaphore
            let resume: DispatchSemaphore
            func encode(to encoder: Encoder) throws {
                guard !Thread.isMainThread else { throw VaultError.fileAccess }
                entered.signal()
                guard resume.wait(timeout: .now() + 5) == .success else { throw VaultError.fileAccess }
                var value = encoder.singleValueContainer()
                try value.encode("first")
            }
        }
        struct MustSkip: Encodable, Sendable {
            func encode(to encoder: Encoder) throws { throw VaultError.fileAccess }
        }
        let writer = f.vault.dotArchive
        writer.submit(Slow(entered: entered, resume: resume), directory: f.temp, cipher: cipher) { Issue.record("Failed background save") }
        #expect(entered.wait(timeout: .now() + 2) == .success)
        writer.submit(MustSkip(), directory: f.temp, cipher: cipher) { Issue.record("Intermediate save ran") }
        writer.submit("latest", directory: f.temp, cipher: cipher) { Issue.record("Latest save failed") }
        resume.signal()
        #expect(writer.flush())
        #expect(try f.vault.read(String.self, key: name) == "latest")
    }
    // Same 80-turn synthetic archive and CryptoKit envelope in both loops.
    // Measure thread occupancy separately from the time through durable read-back.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_ARCHIVE_BENCHMARK"] == "1"))
    func compareSavePaths() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let samples = 30
        let reply = String(repeating: "Atlas • sample reply\n", count: 400)
        let turns = (0..<80).map { i in
            PreviousTurn(question: .init(role: .user, content: "Question \(i)"),
                         answer: .init(role: .assistant, content: reply))
        }
        let archive = f.vault.dotArchive
        try f.vault.write(turns, key: name)
        let cipher = try #require(try f.vault.backgroundCipher(for: name))
        func milliseconds(_ since: ContinuousClock.Instant) -> Double {
            let duration = since.duration(to: .now).components
            return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
        }
        func report(_ what: String, _ values: [Double]) {
            let sorted = values.sorted()
            print("Dot benchmark \(what) ms median=\(sorted[samples/2]) p95=\(sorted[28])")
        }
        var legacy = [Double](), submit = [Double](), durable = [Double]()
        for _ in 0..<samples {
            let begin = ContinuousClock.now
            try f.vault.write(turns, key: name)
            legacy.append(milliseconds(begin))
        }
        let envelope = try Data(contentsOf: f.vault.recordURL(for: name))
        print("Dot benchmark \(envelope.count) encrypted bytes, \(samples) saves per path")
        archive.reset(to: envelope)
        for _ in 0..<samples {
            let begin = ContinuousClock.now
            archive.submit(turns, directory: f.temp, cipher: cipher) { Issue.record("Commit failed") }
            submit.append(milliseconds(begin))
            let saved = archive.flush()
            durable.append(milliseconds(begin))
            try #require(saved)
        }
        report("synchronous", legacy)
        report("main-thread enqueue", submit)
        report("including background verification", durable)
        let latest = try #require(try f.vault.read([PreviousTurn].self, key: name))
        #expect(latest.map(\.answer.id) == turns.map(\.answer.id))
    }
}
#endif
