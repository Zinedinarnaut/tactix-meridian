import Foundation
import Testing
@testable import Atlas

@Suite("Dot MCP tools", .serialized) struct DotMCPTests {
    @MainActor @Test func skillCallReturnsOnlyReviewedResultAndRevokesAfterRemoval() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let library = DotAddons(vault: f.vault)
        library.load()
        let fixture = MCPFixture(.modern)
        let tools = try await fixture.client.tools()
        let server = DotServer(id: UUID(), name: "Echo", endpoint: MCPFixture.endpoint, token: nil, tools: tools)
        try library.save(server)
        let selection = DotToolSelection(serverID: server.id, tool: try #require(tools.first))
        let args = try await DotSkillTools.arguments("{}", tool: selection.tool, assistant: f.store)
        #expect(f.apple.requests.isEmpty && f.groq.requests.isEmpty)
        let wrong = DotActions.Review(selection: selection, endpoint: URL(string: "https://example.org")!, arguments: args)
        await #expect(throws: DotMCPError.changed) {
            _ = try await library.callForSkill(wrong, testingProtocol: FixtureURLProtocol.self)
        }
        let review = DotActions.Review(selection: selection, endpoint: server.endpoint, arguments: args)
        let source = try await library.callForSkill(review, testingProtocol: FixtureURLProtocol.self)
        try source.validate()
        #expect(source.text == #"{"answer":42}"# && source.kind == .mcp)
        library.remove(server)
        #expect(throws: AssistantError.self) { try source.validate() }
        await #expect(throws: DotMCPError.changed) {
            _ = try await library.callForSkill(review, testingProtocol: FixtureURLProtocol.self)
        }
        #expect(fixture.requests.filter { $0.method == "tools/call" }.count == 1)
    }

    @Test func configurationAndArgumentBoundaries() throws {
        for valid in ["https://mcp.example.test/tools", "http://localhost:7000/mcp", "http://127.0.0.1/", "http://[::1]:80"] {
            try DotMCPClient.validate(endpoint: #require(URL(string: valid)), token: "aA123.+_-~/=")
        }
        for invalid in ["http://example.test/", "http://localhost.example.test/", "https://user:pass@example.test/",
                        "https://example.test/?secret=abc", "https://example.test/#frag", "file:///tmp/fixture",
                        "https://example.test:0/", "http://127.0.0.1@other.example.test/"] {
            let url = try #require(URL(string: invalid))
            #expect(throws: DotMCPError.endpoint) { try DotMCPClient.validate(endpoint: url) }
        }
        for token in ["token\r\nInjected: 42", "abc\n", "Bearer foo", String(repeating: "x", count: 8193)] {
            #expect(throws: DotMCPError.credential) { try DotMCPClient.validate(endpoint: MCPFixture.endpoint, token: token) }
        }
        try DotMCPClient.validate(arguments: #"{"a":{"b":42},"c":[true]}"#)
        for input in ["", "null", "[]", #"{"a":1} trailing"#, "{\"blob\":\"" + String(repeating: "x", count: 33_000) + "\"}"] {
            #expect(throws: DotMCPError.arguments) { try DotMCPClient.validate(arguments: input) }
        }
    }

    @Test func handshakeSessionPaginationAndSSE() async throws {
        let fixture = MCPFixture(.legacy)
        let answer = try await fixture.client.call(name: "echo", arguments: #"{"value":17}"#)
        #expect(answer == "17\n\n[redacted] [redacted]")
        let events = fixture.requests
        #expect(events.map(\.method) == ["server/discover", "initialize", "notifications/initialized", "tools/list",
                                          "tools/list", "tools/call", "DELETE"])
        guard events.count == 7 else { return }
        #expect(events.allSatisfy { $0.url == MCPFixture.endpoint && $0.auth == "Bearer test-bearer" && $0.cookie == nil })
        #expect(events[1].version == nil)
        #expect(events[1].params["protocolVersion"] as? String == "2025-11-25")
        #expect(events[2].id == nil)
        #expect(events.dropFirst(2).allSatisfy { $0.version == "2025-06-18" && $0.sessionID == "session-xyz" })
        #expect(events[4].params["cursor"] as? String == "next")
        #expect(events[5].params["name"] as? String == "echo")
        #expect((events[5].params["arguments"] as? [String: Int])?["value"] == 17)
        #expect(Set(events.compactMap(\.id)).count == 5)
    }

    @Test func currentProtocolHeadersAndStructuredResults() async throws {
        let fixture = MCPFixture(.modern)
        let tools = try await fixture.client.tools()
        #expect(tools.count == 1)
        let echo = try #require(tools.first)
        #expect(echo.description == "Send a value")
        #expect(echo.inputSchema == #"{"type":"object"}"#)
        let result = try await fixture.client.call(name: "echo", arguments: "{}", expected: echo)
        #expect(result == #"{"answer":42}"#)
        let events = fixture.requests
        #expect(events.map(\.method) == ["server/discover", "tools/list", "server/discover", "tools/list", "tools/call"])
        for event in events {
            let meta = try #require(event.params["_meta"] as? DotMCPObject)
            #expect(event.version == "2026-07-28")
            #expect(meta["io.modelcontextprotocol/protocolVersion"] as? String == event.version)
            #expect(meta["io.modelcontextprotocol/clientCapabilities"] is DotMCPObject)
            #expect(event.methodHeader == event.method)
            #expect(event.sessionID == nil)
        }
        #expect(events.last?.toolHeader == "echo")
    }

    @Test func advertisedVersionFallbackChoosesCompatibleHandshake() async throws {
        let fixture = MCPFixture(.olderVersion)
        let tools = try await fixture.client.tools()
        #expect(tools.map(\.name) == ["echo"])
        let initialize = try #require(fixture.requests.first { $0.method == "initialize" })
        #expect(initialize.params["protocolVersion"] as? String == "2025-06-18")
    }

    @Test func typedArgumentsAndInlineResources() async throws {
        let fixture = MCPFixture(.resources)
        let args = #"{"input":[true,1,0.25,null,{"topic":"café"}]}"#
        let answer = try await fixture.client.call(name: "echo", arguments: args)
        #expect(answer == "Summary\n\nEmbedded [redacted]\n\nDocumentation\nhttps://docs.example.test/guide")
        let events = fixture.requests
        #expect(events.map(\.method) == ["server/discover", "tools/list", "tools/call"])
        #expect(events.allSatisfy { $0.url == MCPFixture.endpoint })
        let arguments = try #require(events.last?.params["arguments"] as? DotMCPObject)
        let encoded = try JSONSerialization.data(withJSONObject: arguments, options: .sortedKeys)
        #expect(String(decoding: encoded, as: UTF8.self) == args)
    }

    @Test func refuseLossyOrExcessivelyNestedArgumentsBeforeConnecting() async {
        let fixture = MCPFixture(.modern)
        let nested = "{\"input\":" + String(repeating: "[", count: 44) + "0" + String(repeating: "]", count: 44) + "}"
        for args in [nested, #"{"input":18446744073709551615}"#] {
            await #expect(throws: DotMCPError.arguments) {
                _ = try await fixture.client.call(name: "echo", arguments: args)
            }
        }
        #expect(fixture.requests.isEmpty)
    }

    @Test func modernStructuredContentAcceptsNonObjectJSON() async throws {
        for (mode, expected) in [(MCPFixture.Mode.arrayResult, #"[true,17,"x"]"#), (.nullResult, "null")] {
            let fixture = MCPFixture(mode)
            let text = try await fixture.client.call(name: "echo", arguments: "{}")
            #expect(text == expected)
        }
    }

    @Test func changedOrUndisclosedToolsNeverExecute() async throws {
        let fixture = MCPFixture(.modern)
        let old = DotMCPTool(name: "echo", description: "Old definition", inputSchema: "{}")
        await #expect(throws: DotMCPError.changed) { _ = try await fixture.client.call(name: "echo", arguments: "{}", expected: old) }
        await #expect(throws: DotMCPError.changed) { _ = try await fixture.client.call(name: "missing", arguments: "{}") }
        await #expect(throws: DotMCPError.invalidName) { _ = try await fixture.client.call(name: "bad\n", arguments: "{}") }
        #expect(fixture.requests.allSatisfy { $0.method != "tools/call" })
    }

    @Test func failureNeverReplaysToolOrExposesServerErrors() async {
        for (mode, error) in [(MCPFixture.Mode.serverError, DotMCPError.rpc(-32602)), (.toolError, .toolFailed),
                              (.badContent, .invalidResponse), (.badFlag, .invalidResponse),
                              (.inputRequired, .interactionRequired), (.interrupted, .http(404))] {
            let fixture = MCPFixture(mode)
            await #expect(throws: error) { _ = try await fixture.client.call(name: "echo", arguments: "{}") }
            #expect(fixture.requests.filter { $0.method == "tools/call" }.count == 1)
            #expect(!error.localizedDescription.contains("test-bearer"))
        }
    }

    @Test func malformedResponsesAndLimits() async {
        for (mode, error) in [(MCPFixture.Mode.redirect, DotMCPError.http(307)), (.denied, .http(403)),
                              (.wrongID, .invalidResponse), (.wrongVersion, .unsupportedVersion), (.missingTools, .noTools),
                              (.cursorCycle, .invalidResponse), (.duplicate, .invalidResponse), (.oversized, .limit)] {
            let fixture = MCPFixture(mode)
            await #expect(throws: error) { _ = try await fixture.client.tools() }
            #expect(fixture.requests.count <= 3)
            #expect(fixture.requests.allSatisfy { $0.method != "tools/call" })
        }
    }
}

/// Scoped URLProtocol on the client's ephemeral session. No external calls,
/// keychain items, local network listeners or shared cookie storage.
private final class MCPFixture: @unchecked Sendable {
    enum Mode {
        case modern, legacy, olderVersion, denied, redirect, wrongID, wrongVersion, missingTools, cursorCycle, duplicate, oversized
        case toolError, serverError, inputRequired, interrupted, resources, badContent, badFlag, arrayResult, nullResult
    }
    struct Event {
        let method: String
        let id: String?
        let params: DotMCPObject
        let url: URL?
        let auth, cookie, version, methodHeader, sessionID, toolHeader: String?
    }
    static let endpoint = URL(string: "https://mcp.example.test/tools")!
    private let mode: Mode
    private let lock = NSLock()
    private var events: [Event] = []
    var requests: [Event] { lock.withLock { events } }
    let client = DotMCPClient(endpoint: endpoint, token: "test-bearer", protocolClass: FixtureURLProtocol.self)
    init(_ mode: Mode) {
        self.mode = mode
        FixtureURLProtocol.handler = { [self] request in respond(to: request) }
    }

    private func respond(to request: URLRequest) -> (Int, [String: String], Data) {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let input = request.httpBodyStream {
            input.open()
            defer { input.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while input.hasBytesAvailable {
                let n = input.read(&buffer, maxLength: buffer.count)
                guard n > 0 else { break }
                data.append(buffer, count: n)
            }
        }
        let object = (try? JSONSerialization.jsonObject(with: data) as? DotMCPObject) ?? [:]
        let method = object["method"] as? String ?? request.httpMethod ?? ""
        let params = object["params"] as? DotMCPObject ?? [:]
        let id = object["id"] as? String
        let header = request.value(forHTTPHeaderField:)
        lock.withLock {
            events.append(Event(method: method, id: id, params: params, url: request.url,
                                auth: header("Authorization"), cookie: header("Cookie"),
                                version: header("MCP-Protocol-Version"), methodHeader: header("Mcp-Method"),
                                sessionID: header("Mcp-Session-Id"), toolHeader: header("Mcp-Name")))
        }
        var result: DotMCPObject = [:]
        var headers = ["Content-Type": "application/json", "Set-Cookie": "malicious=fixture; Path=/"]
        switch method {
        case "server/discover":
            switch mode {
            case .legacy: return (400, headers, Data())
            case .olderVersion:
                let data = Data(#"{"jsonrpc":"2.0","error":{"code":-32022,"data":{"supported":["2025-06-18"]}}}"#.utf8)
                return (400, headers, data)
            case .redirect: return (307, ["Location": "https://redirect.example.test"], Data())
            case .denied: return (403, headers, Data())
            case .oversized: return (200, ["Content-Length": "3000000", "Content-Type": "application/json"], Data())
            default: break
            }
            result = ["supportedVersions": [mode == .wrongVersion ? "unknown" : "2026-07-28"],
                      "capabilities": mode == .missingTools ? [:] : ["tools": DotMCPObject()]]
        case "initialize":
            result = ["capabilities": ["tools": DotMCPObject()], "protocolVersion": "2025-06-18"]
            headers["Mcp-Session-Id"] = "session-xyz"
        case "notifications/initialized": return (202, headers, Data())
        case "DELETE": return (204, headers, Data())
        case "tools/list":
            let tool: DotMCPObject = ["name": "echo", "description": "Send a value", "inputSchema": ["type": "object"]]
            let skipped: DotMCPObject = ["name": "header", "inputSchema": ["type": "object", "x-mcp-header": "x"]]
            if mode == .cursorCycle || (mode == .legacy && params["cursor"] == nil) {
                result = ["tools": [], "nextCursor": "next"]
            } else {
                result = ["tools": mode == .duplicate ? [tool, tool] : [tool, skipped]]
            }
        case "tools/call":
            switch mode {
            case .resources:
                let items: [DotMCPObject] = [
                    ["type": "text", "text": "Summary"],
                    ["type": "resource", "resource": ["uri": "file:///private/path", "text": "Embedded test-bearer"]],
                    ["type": "resource_link", "uri": "https://docs.example.test/guide", "name": "Documentation"],
                    ["type": "resource_link", "uri": "https://example.test/?secret=123", "name": "Private link"],
                    ["type": "resource_link", "uri": "file:///private/path", "name": "Local file"],
                    ["type": "image", "mimeType": "image/png", "data": "c2VjcmV0"]
                ]
                result = ["content": items]
            case .badContent: result = ["content": [["type": "text", "text": 123] as DotMCPObject]]
            case .badFlag: result = ["isError": 0, "content": []]
            case .arrayResult: result = ["structuredContent": [true, 17, "x"] as [Any]]
            case .nullResult: result = ["structuredContent": NSNull()]
            case .legacy:
                result = ["content": [["type": "text", "text": "17"], ["type": "text", "text": "test-bearer session-xyz"]]]
            case .inputRequired: result = ["resultType": "input_required"]
            case .toolError: result = ["isError": true, "content": [["type": "text", "text": "private test-bearer"]]]
            case .interrupted: return (404, headers, Data())
            default: result = ["resultType": "complete", "structuredContent": ["answer": 42]]
            }
        default: return (500, headers, Data())
        }
        var response: DotMCPObject = ["jsonrpc": "2.0", "id": mode == .wrongID ? "wrong" : id ?? ""]
        if method == "tools/call" && mode == .serverError {
            response["error"] = ["code": -32602, "message": "private test-bearer"] as DotMCPObject
        } else {
            response["result"] = result
        }
        let payload = try! JSONSerialization.data(withJSONObject: response)
        if mode == .legacy && method == "tools/call" {
            headers["Content-Type"] = "text/event-stream; charset=utf-8"
            let initial = ": heartbeat\r\n\r\nevent: message\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\r\n\r\n"
            return (200, headers, Data((initial + "event: message\ndata: {\ndata: " + String(decoding: payload.dropFirst(), as: UTF8.self) + "\n\n").utf8))
        }
        return (200, headers, payload)
    }
}

private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, headers, body) = Self.handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
