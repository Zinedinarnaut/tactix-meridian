import Foundation
import MCP

/// Streamable HTTP for one Dot operation. No GET listener, remote sampling,
/// elicitation, OAuth redirects, client certificates or shared credentials.
final class DotMCPTransport {
    private static let modern = "2026-07-28"
    private static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26"]
    private static let clientInfo = ["name": "atlas-dot", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"]
    private let endpoint: URL
    private let token: String?
    private let session: URLSession
    private let deadline = ContinuousClock.now + .seconds(60)
    private var version = modern
    private var handshakeVersion = legacy[0]
    private var sessionID: String?

    init(endpoint: URL, token: String?, protocolClass: URLProtocol.Type?) {
        self.endpoint = endpoint
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        // Local tools are reachable only on this Mac. Redirects are rejected.
        if !["localhost", "127.0.0.1", "[::1]", "::1"].contains(endpoint.host?.lowercased() ?? "") {
            AtlasMesh.current.configure(config, for: .agent)
        }
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 40
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let protocolClass { config.protocolClasses = [protocolClass] }
        session = URLSession(configuration: config, delegate: DotMCPDelegate(), delegateQueue: nil)
    }

    func redacted(_ text: String) -> String {
        [token, sessionID].compactMap { $0 }.filter { !$0.isEmpty }.reduce(text) { value, secret in
            value.replacingOccurrences(of: secret, with: "[redacted]", options: .literal)
        }
    }

    func start() async throws {
        let capabilities: DotMCPObject?
        do {
            let result = try await request("server/discover")
            guard let versions = result["supportedVersions"] as? [String], versions.contains(Self.modern)
            else { throw DotMCPError.unsupportedVersion }
            capabilities = result["capabilities"] as? DotMCPObject
        } catch DotMCPError.http(400), DotMCPError.rpc(-32601), DotMCPError.rpc(-32002) {
            // Only a read-only probe can downgrade. Never retry a tool invocation.
            let result = try await request("initialize", [
                "protocolVersion": handshakeVersion, "capabilities": DotMCPObject(), "clientInfo": Self.clientInfo
            ])
            guard let negotiated = result["protocolVersion"] as? String, Self.legacy.contains(negotiated)
            else { throw DotMCPError.unsupportedVersion }
            version = negotiated
            _ = try await request("notifications/initialized")
            capabilities = result["capabilities"] as? DotMCPObject
        }
        guard capabilities?["tools"] is DotMCPObject else { throw DotMCPError.noTools }
    }

    func close() async {
        defer { session.invalidateAndCancel() }
        guard !Task.isCancelled, sessionID != nil else { return }
        var closing = baseRequest()
        closing.httpMethod = "DELETE"
        closing.timeoutInterval = 2
        // A server can opt out of session deletion. Never turn a successfully
        // executed operation into an apparent failure if the cleanup fails.
        if let (bytes, _) = try? await session.bytes(for: closing) { bytes.task.cancel() }
    }

    private func baseRequest() -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpShouldHandleCookies = false
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        return request
    }

    // Use the SDK's typed JSON-RPC methods over Dot's existing, bounded MEN
    // transport. Its built-in client always performs a legacy initialize.
    func send<M: MCP.Method>(_ command: MCP.Request<M>) async throws -> M.Result {
        guard let body = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? DotMCPObject
        else { throw DotMCPError.arguments }
        var result = try await exchange(body)
        guard Self.withinDepthLimit(result) else { throw DotMCPError.limit }
        if command.method == MCP.CallTool.name {
            // The SDK requires content even on structured-only responses.
            if result["isError"] is NSNull { throw DotMCPError.invalidResponse }
            if result["content"] == nil, result["structuredContent"] != nil || (result["isError"] as? Bool) == true {
                result["content"] = [DotMCPObject]()
            }
            // 2026 permits any JSON value, including null. The SDK's
            // decodeIfPresent otherwise treats null as absent.
            if result["structuredContent"] is NSNull, (result["content"] as? [Any])?.isEmpty == true {
                result["content"] = [["type": "text", "text": "null"]]
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: result),
              let decoded = try? JSONDecoder().decode(M.Result.self, from: data)
        else { throw DotMCPError.invalidResponse }
        return decoded
    }

    // Apply before the SDK recursively decodes untrusted metadata and values.
    static func withinDepthLimit(_ value: Any, depth: Int = 0) -> Bool {
        guard depth <= 40 else { return false }
        if let object = value as? DotMCPObject {
            return object.values.allSatisfy { withinDepthLimit($0, depth: depth + 1) }
        }
        if let array = value as? [Any] {
            return array.allSatisfy { withinDepthLimit($0, depth: depth + 1) }
        }
        return true
    }

    private func request(_ method: String, _ parameters: DotMCPObject = [:]) async throws -> DotMCPObject {
        var body: DotMCPObject = ["jsonrpc": "2.0", "method": method, "params": parameters]
        if method != "notifications/initialized" { body["id"] = UUID().uuidString }
        return try await exchange(body)
    }

    private func exchange(_ envelope: DotMCPObject) async throws -> DotMCPObject {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw DotMCPError.network }
        guard let method = envelope["method"] as? String, var params = envelope["params"] as? DotMCPObject
        else { throw DotMCPError.invalidResponse }
        let id = envelope["id"] as? String
        let notification = method == "notifications/initialized"
        guard notification || id != nil else { throw DotMCPError.invalidResponse }
        var request = baseRequest()
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if method == "initialize" {
            request.setValue(nil, forHTTPHeaderField: "MCP-Protocol-Version")
        } else if version == Self.modern {
            request.setValue(method, forHTTPHeaderField: "Mcp-Method")
            request.setValue(params["name"] as? String, forHTTPHeaderField: "Mcp-Name")
            params["_meta"] = [
                "io.modelcontextprotocol/protocolVersion": version,
                "io.modelcontextprotocol/clientInfo": Self.clientInfo,
                "io.modelcontextprotocol/clientCapabilities": DotMCPObject()
            ] as DotMCPObject
        }
        var body = envelope
        body["params"] = params
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse, response.url == endpoint else { throw DotMCPError.invalidResponse }
        let status = response.statusCode
        if notification {
            guard status == 202 || status == 204 else { throw DotMCPError.http(status) }
            return [:]
        }
        guard response.expectedContentLength <= 2_097_152 else { throw DotMCPError.limit }
        if method == "server/discover", status == 400 || status == 404 {
            let data = try await read(bytes, stream: false)
            let object = try? JSONSerialization.jsonObject(with: data) as? DotMCPObject
            let error = object?["error"] as? DotMCPObject
            let code = error?["code"] as? Int
            if code == -32022 {
                let supported = (error?["data"] as? DotMCPObject)?["supported"] as? [String] ?? []
                guard let match = Self.legacy.first(where: supported.contains) else { throw DotMCPError.unsupportedVersion }
                handshakeVersion = match
            } else if let code, code == -32020 || code == -32021 || code == -32601 {
                throw DotMCPError.rpc(code)
            }
            throw DotMCPError.http(status)
        }
        guard status == 200 else { throw DotMCPError.http(status) }
        guard response.mimeType == "application/json" || response.mimeType == "text/event-stream"
        else { throw DotMCPError.invalidResponse }
        let data = try await read(bytes, stream: response.mimeType == "text/event-stream")
        guard let message = try? JSONSerialization.jsonObject(with: data) as? DotMCPObject,
              message["jsonrpc"] as? String == "2.0", message["id"] as? String == id, message["method"] == nil
        else { throw DotMCPError.invalidResponse }
        if let error = message["error"] {
            guard let obj = error as? DotMCPObject, let code = obj["code"] as? Int, message["result"] == nil
            else { throw DotMCPError.invalidResponse }
            throw DotMCPError.rpc(code)
        }
        guard let result = message["result"] as? DotMCPObject else { throw DotMCPError.invalidResponse }
        if let type = result["resultType"] as? String, type != "complete" { throw DotMCPError.interactionRequired }
        if method == "initialize", let assigned = response.value(forHTTPHeaderField: "Mcp-Session-Id") {
            guard (1...1024).contains(assigned.utf8.count), assigned.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw DotMCPError.invalidResponse }
            sessionID = assigned
        }
        return result
    }

    private func read(_ bytes: URLSession.AsyncBytes, stream: Bool) async throws -> Data {
        var body = Data()
        var parser = MCPEvents()
        var count = 0
        for try await byte in bytes {
            count += 1
            guard count <= 2_097_152 else { throw DotMCPError.limit }
            if count % 4096 == 0 {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw DotMCPError.network }
            }
            if stream {
                if let event = try parser.accept(byte) { return event }
            } else {
                body.append(byte)
            }
        }
        if stream { throw DotMCPError.invalidResponse }
        return body
    }
}

/// Consume one event at a time. Do not wait for the server to close its stream
/// after the matching reply. The caller verifies the final JSON-RPC id.
private struct MCPEvents {
    private var line = Data()
    private var event = Data()
    private var previousCR = false
    private var firstLine = true

    mutating func accept(_ byte: UInt8) throws -> Data? {
        if previousCR && byte == 10 { previousCR = false; return nil }
        previousCR = byte == 13
        if byte != 13 && byte != 10 { line.append(byte); return nil }
        defer { line.removeAll(keepingCapacity: true); firstLine = false }
        if firstLine, line.starts(with: [0xef, 0xbb, 0xbf]) { line.removeFirst(3) }
        if !line.isEmpty {
            if line.starts(with: "data:".utf8) {
                var data = line.dropFirst(5)
                if data.first == 32 { data = data.dropFirst() }
                if !event.isEmpty { event.append(10) }
                event.append(data)
            }
            return nil
        }
        guard !event.isEmpty else { return nil }
        defer { event.removeAll(keepingCapacity: true) }
        guard let object = try? JSONSerialization.jsonObject(with: event) as? DotMCPObject,
              object["jsonrpc"] as? String == "2.0" else { throw DotMCPError.invalidResponse }
        if object["id"] == nil, let method = object["method"] as? String, method.hasPrefix("notifications/") {
            return nil
        }
        return event
    }
}

private final class DotMCPDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
