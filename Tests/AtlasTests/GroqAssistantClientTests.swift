import Foundation
import Testing
@testable import Atlas

@Suite("Groq Free GPT-OSS chat", .serialized)
@MainActor
struct GroqAssistantClientTests {
    private func prompt(_ text: String = "What is this?") -> AppleAssistantRequest {
        AppleAssistantRequest(prompt: text, history: [], context: nil, memories: [], agent: false)
    }

    private func client() -> GroqAssistantClient {
        GroqAssistantClient(testProtocol: GroqFixture.self) { "fixture-key" }
    }

    @Test func quickPayloadIsLimitedToConversationalRequests() throws {
        var request = prompt()
        request.fastConversation = true
        let quick = try GroqChatPayload(request)
        #expect(quick.model == "qwen/qwen3.8-27b")
        #expect(quick.reasoning_effort == "none")
        #expect(!quick.include_reasoning)

        request.context = PageContext(title: "Site", url: "https://example.org", text: "Source")
        #expect(try GroqChatPayload(request).model == GroqAssistantClient.model)
        request.context = nil
        request.research = ResearchInput(role: .search, results: [])
        #expect(try GroqChatPayload(request).model == GroqAssistantClient.model)
    }

    @Test func previewAndFallbackAccountAgainstSeparateBudgets() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EncryptedVault(directory: root, keyStore: MemoryVaultKeyStore())
        let meter = try #require(GroqUsageStore.connect(credentialID: UUID(), vault: vault))
        let provider = client()
        provider.usageStore = meter
        var request = prompt()
        request.fastConversation = true
        let answer = """
            data: {"choices":[{"delta":{"content":"Hello"},"finish_reason":"stop"}],"usage":{"total_tokens":45}}

            data: [DONE]

            """
        GroqFixture.reply(200, answer)
        try await provider.respond(request: request, toolHandler: nil, onSnapshot: { _ in }, onContextNote: { _ in })
        #expect(GroqFixture.requestCount == 1)
        #expect(meter.snapshot.reportedAt == nil)
        #expect(meter.snapshot.dailyEstimate(at: .now) == nil)

        GroqFixture.reply(429, "")
        await #expect(throws: AssistantError.self) {
            try await provider.respond(request: request, toolHandler: nil, onSnapshot: { _ in }, onContextNote: { _ in })
        }
        #expect(GroqFixture.requestCount == 1)
        #expect(meter.snapshot.retryAt == nil)

        GroqFixture.reply(404, "", followedBy: (200, answer))
        var snapshots: [String] = []
        var notes: [String] = []
        try await provider.respond(request: request, toolHandler: nil,
                                   onSnapshot: { snapshots.append($0) }, onContextNote: { notes.append($0) })
        #expect(GroqFixture.requestCount == 2)
        #expect(snapshots == ["Hello"])
        #expect(notes.count == 1 && notes.first?.contains("GPT-OSS") == true)
        #expect(meter.snapshot.dailyEstimate(at: .now)?.counted == 45)
    }

    @Test func neverResubmitsAPartialQuickAnswer() async {
        GroqFixture.reply(200, """
            data: {"choices":[{"delta":{"content":"Partial"}}]}

            """)
        var request = prompt()
        request.fastConversation = true
        var snapshots: [String] = []
        await #expect(throws: AssistantError.self) {
            try await client().respond(request: request, toolHandler: nil,
                                       onSnapshot: { snapshots.append($0) }, onContextNote: { _ in })
        }
        #expect(GroqFixture.requestCount == 1)
        #expect(snapshots == ["Partial"])
    }

    @Test func rejectedImageDoesNotRetryAsText() async throws {
        var request = prompt()
        request.imageJPEG = try DotVisual.prepare(.paste(DotVisualTests.photo())).jpeg
        GroqFixture.reply(422, "unsupported")
        await #expect(throws: AssistantError.self) {
            try await client().respond(request: request, toolHandler: nil, onSnapshot: { _ in }, onContextNote: { _ in })
        }
        #expect(GroqFixture.requestCount == 1)
    }

    @Test func wirePayloadIsAllowListedAndContextIsBounded() throws {
        var request = prompt()
        request.context = PageContext(title: "title-canary", url: "https://example.org/?url-canary",
                                      text: "Excerpt " + String(repeating: "🙂", count: 3_000))
        request.history = [
            AssistantMessage(role: .tool, content: "tool-canary"),
            AssistantMessage(role: .user, content: "Old request"),
            AssistantMessage(role: .assistant, content: "Old response"),
            AssistantMessage(role: .user, content: "Previous request"),
            AssistantMessage(role: .assistant, content: "Previous response")
        ]
        request.memories = [BrowserMemory(title: "", url: "", note: "memory-canary")]

        let payload = try GroqChatPayload(request)
        let encoded = try JSONEncoder().encode(payload)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(object.keys) == ["model", "messages", "stream", "include_reasoning", "reasoning_effort", "max_completion_tokens"])
        #expect(object["model"] as? String == "openai/gpt-oss-120b")
        #expect(object["include_reasoning"] as? Bool == false)
        #expect(object["reasoning_effort"] as? String == "low")
        #expect(object["max_completion_tokens"] as? Int == 1_536)
        #expect(object["stream"] as? Bool == true)
        #expect(payload.wasTrimmed)
        #expect(payload.messages.map(\.role) == ["system", "user", "assistant", "user"])
        #expect(payload.messages[1].content == "Previous request")
        #expect(payload.messages.last?.content.contains("Excerpt 🙂") == true)
        #expect(payload.messages.dropFirst().reduce(0) { $0 + $1.content.utf8.count } <= GroqAssistantClient.maxPromptBytes)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("canary"))
    }

    @Test func dropsPageDerivedAndIncompleteHistory() throws {
        var request = prompt()
        request.history = [AssistantMessage(role: .user, content: "Summarize", contextTitle: "Private excerpt"),
                           AssistantMessage(role: .assistant, content: "Summary")]
        #expect(try GroqChatPayload(request).messages.count == 2)
        request.history[0].contextTitle = nil
        request.history[1].isStreaming = true
        #expect(try GroqChatPayload(request).messages.count == 2)
        request.history[1].isStreaming = false
        #expect(try GroqChatPayload(request).messages.count == 4)
    }

    @Test func rejectsOversizeInputAndAgentMode() {
        let huge = prompt("x" + String(repeating: "\u{0301}", count: 5_001))
        #expect(throws: AssistantError.self) { _ = try GroqChatPayload(huge) }
        var agent = prompt()
        agent.agent = true
        #expect(throws: AssistantError.self) { _ = try GroqChatPayload(agent) }
    }

    @Test func verifiesModelAccessWithoutInference() async throws {
        GroqFixture.reply(200, #"{"data":[{"id":"openai/gpt-oss-120b","active":true}]}"#)
        try await client().validateKey()
        let req = try #require(GroqFixture.captured)
        #expect(req.url?.absoluteString == "https://api.groq.com/openai/v1/models")
        #expect(req.httpMethod == "GET")
        #expect(req.httpBody == nil && req.httpBodyStream == nil)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        GroqFixture.reply(200, #"{"data":[{"id":"openai/gpt-oss-20b"},{"id":"openai/gpt-oss-120b","active":false}]}"#)
        await #expect(throws: AssistantError.self) { try await client().validateKey() }
    }

    @Test func reassemblesSSEAndEmitsOnlyVisibleContent() async throws {
        GroqFixture.reply(200, """
            : heartbeat

            data: {"choices":[{"delta":{"role":"assistant","reasoning":"private"}}]}

            data: {"choices":[{"delta":{"content":"Hello "}}]}

            data: {"choices":[{"delta":{"content":"🌏"}}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: {"choices":[],"usage":{"total_tokens":333}}

            data: [DONE]

            """)
        var snapshots: [String] = []
        try await client().respond(request: prompt(), toolHandler: nil, onSnapshot: { snapshots.append($0) }, onContextNote: { _ in })
        #expect(snapshots == ["Hello ", "Hello 🌏"])
        let req = try #require(GroqFixture.captured)
        #expect(req.url?.absoluteString == "https://api.groq.com/openai/v1/chat/completions")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        #expect(req.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func malformedAndTruncatedRepliesDoNotCountAsSuccess() throws {
        var stream = GroqChatStream()
        try stream.accept(#"data: {"choices":[{"delta":{"content":"Partial"}}]}"#)
        #expect(throws: AssistantError.self) { try stream.finish() }
        #expect(throws: AssistantError.self) { try stream.accept(#"data: {"error":{"message":"sensitive"}}"#) }
        try stream.accept(#"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#)
        try stream.accept("data: [DONE]")
        #expect(throws: AssistantError.self) { try stream.finish() }
        var empty = GroqChatStream()
        try empty.accept("data: [DONE]")
        #expect(throws: AssistantError.self) { try empty.finish() }
    }

    @Test func meteringAccountsOnceEvenWhenReplyIsTruncatedOrNextCallIsLimited() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EncryptedVault(directory: root, keyStore: MemoryVaultKeyStore())
        let meter = try #require(GroqUsageStore.connect(credentialID: UUID(), vault: vault))
        let provider = client()
        provider.usageStore = meter
        GroqFixture.reply(200, """
            data: {"choices":[{"delta":{"content":"Short"},"finish_reason":"length"}],"x_groq":{"usage":{"total_tokens":120}}}

            data: {"choices":[],"usage":{"total_tokens":120}}

            data: [DONE]

            """)
        await #expect(throws: AssistantError.self) {
            try await provider.respond(request: prompt(), toolHandler: nil, onSnapshot: { _ in }, onContextNote: { _ in })
        }
        #expect(meter.snapshot.dailyEstimate(at: .now)?.counted == 120)
        #expect(meter.snapshot.retryAt == nil)
        GroqFixture.reply(429, "")
        await #expect(throws: AssistantError.self) {
            try await provider.respond(request: prompt(), toolHandler: nil, onSnapshot: { _ in }, onContextNote: { _ in })
        }
        #expect(meter.snapshot.retryAt != nil)
        #expect(meter.snapshot.dailyEstimate(at: .now)?.counted == 120)
        #expect(meter.snapshot.dailyEstimate(at: .now)?.missing == 0)
    }

    @Test func cancellationNeverDeliversAnotherChunk() async throws {
        GroqFixture.reply(200, """
            data: {"choices":[{"delta":{"content":"First"}}]}

            data: {"choices":[{"delta":{"content":"Second"},"finish_reason":"stop"}]}

            data: [DONE]

            """)
        var snapshots: [String] = []
        let task = Task { @MainActor in
            try await client().respond(request: prompt(), toolHandler: nil, onSnapshot: {
                snapshots.append($0)
                withUnsafeCurrentTask { $0?.cancel() }
            }, onContextNote: { _ in })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(snapshots == ["First"])
    }

    @Test func noAutomaticRetryOrDisclosureOfResponseBodies() async throws {
        for status in [307, 401, 413, 429, 503] {
            GroqFixture.reply(status, #"{"error":{"message":"sensitive"}}"#)
            do {
                try await client().respond(request: prompt(), toolHandler: nil, onSnapshot: { _ in Issue.record("Unexpected reply") }, onContextNote: { _ in })
                Issue.record("Expected a Groq error")
            } catch let error as AssistantError {
                #expect(!error.localizedDescription.contains("sensitive"))
                if status == 429 { #expect(error.localizedDescription.contains("31 seconds")) }
            }
            #expect(GroqFixture.requestCount == 1)
        }
    }

    @Test func rechecksPermissionsAfterReadingCredentials() async throws {
        GroqFixture.reply(200, "")
        var allowed = true
        var request = prompt()
        request.validate = { if !allowed { throw CancellationError() } }
        let client = GroqAssistantClient(testProtocol: GroqFixture.self) {
            allowed = false
            return "fixture-key"
        }
        await #expect(throws: CancellationError.self) {
            try await client.respond(request: request, toolHandler: nil, onSnapshot: { _ in }, onContextNote: { _ in })
        }
        #expect(GroqFixture.requestCount == 0)
    }
}

/// Each test owns a disposable URLSession whose only transport is this fixture.
private final class GroqFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var response = (200, Data())
    nonisolated(unsafe) private static var nextResponse: (Int, Data)?
    nonisolated(unsafe) private static var requests: [URLRequest] = []
    static var captured: URLRequest? { lock.withLock { requests.last } }
    static var requestCount: Int { lock.withLock { requests.count } }

    static func reply(_ status: Int, _ body: String, followedBy: (Int, String)? = nil) {
        lock.withLock {
            response = (status, Data(body.utf8))
            nextResponse = followedBy.map { ($0.0, Data($0.1.utf8)) }
            requests = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.lock.withLock {
            Self.requests.append(request)
            if Self.requests.count > 1, let next = Self.nextResponse { return next }
            return Self.response
        }
        let headers = ["Content-Type": request.httpMethod == "GET" ? "application/json" : "text/event-stream",
                       "Retry-After": "31"]
        let result = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: result, cacheStoragePolicy: .notAllowed)
        let midpoint = body.count / 2
        client?.urlProtocol(self, didLoad: body.prefix(midpoint))
        client?.urlProtocol(self, didLoad: body.suffix(from: midpoint))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
