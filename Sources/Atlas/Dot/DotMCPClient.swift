import Foundation
import MCP

struct DotMCPTool: Codable, Hashable, Identifiable, Sendable {
    let name: String
    let description: String
    let inputSchema: String
    var id: String { name }
}

enum DotMCPError: LocalizedError, Equatable {
    case endpoint, credential, arguments, invalidName, limit, invalidResponse, unsupportedVersion
    case noTools, changed, toolFailed, interactionRequired, network, http(Int), rpc(Int)

    // Never propagate the server's error string, URLs, or headers into chat or logs.
    var errorDescription: String? {
        switch self {
        case .endpoint: "Use an HTTPS MCP endpoint or local loopback HTTP, without credentials, query or fragment."
        case .credential: "Enter just the bearer token, without spaces or line breaks."
        case .arguments: "Use a JSON object of up to 32 KB for the tool arguments."
        case .invalidName: "This tool has an unsupported name."
        case .limit: "The response exceeds Dot’s MCP limits. Try a narrower request."
        case .invalidResponse: "The server returned an invalid MCP response."
        case .unsupportedVersion: "This MCP server requires an unsupported protocol version."
        case .noTools: "This server does not advertise MCP tools."
        case .changed: "The tool changed or is no longer available. Refresh the tools and review it again."
        case .toolFailed: "The MCP tool reported an error. Check its arguments and verify the result before retrying."
        case .interactionRequired: "This tool requires an additional interaction that Dot cannot perform."
        case .network: "The server connection was interrupted. Check the result before trying again."
        case .http(401), .http(403): "The server denied access. Check your bearer token and permissions."
        case .http(300...399): "Dot blocked an MCP redirect. Enter the final server address."
        case .http(let code): "The MCP endpoint returned HTTP \(code)."
        case .rpc(let code): "The MCP request failed with code \(code)."
        }
    }
}

typealias DotMCPObject = [String: Any]

/// A connection configuration, never a shared session. Every operation gets an
/// isolated HTTP session and its own capability check, including after a profile switch.
struct DotMCPClient: Sendable {
    private let endpoint: URL
    private let token: String?
    private let protocolClass: URLProtocol.Type?

    init(endpoint: URL, token: String? = nil, protocolClass: URLProtocol.Type? = nil) {
        self.endpoint = endpoint
        self.token = token
        self.protocolClass = protocolClass
    }

    static func validate(endpoint: URL, token: String? = nil) throws {
        guard endpoint.baseURL == nil, endpoint.absoluteString.utf8.count <= 2048,
              let parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              let scheme = parts.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)),
              parts.percentEncodedHost?.contains("%") == false, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, (1...65535).contains(parts.port ?? 443)
        else { throw DotMCPError.endpoint }
        if let token, !token.isEmpty {
            guard token.utf8.count <= 8192, token.range(of: #"^[a-zA-Z0-9._~+/\-]+=*\z"#, options: .regularExpression) != nil
            else { throw DotMCPError.credential }
        }
    }

    static func validate(arguments: String) throws {
        _ = try parse(arguments)
    }

    private static func parse(_ arguments: String) throws -> [String: MCP.Value] {
        guard arguments.utf8.count <= 32_768 else { throw DotMCPError.arguments }
        let data = Data(arguments.utf8)
        // The SDK can coerce large numbers and data URLs. Never send a value
        // that differs from the JSON Dot presented for approval.
        guard let object = try? JSONSerialization.jsonObject(with: data) as? DotMCPObject,
              DotMCPTransport.withinDepthLimit(object),
              let values = try? JSONDecoder().decode([String: MCP.Value].self, from: data),
              let encoded = try? JSONEncoder().encode(values),
              let roundTrip = try? JSONSerialization.jsonObject(with: encoded),
              let original = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys),
              (try? JSONSerialization.data(withJSONObject: roundTrip, options: .sortedKeys)) == original
        else { throw DotMCPError.arguments }
        return values
    }

    func tools() async throws -> [DotMCPTool] {
        try await perform { try await list($0) }
    }

    /// The user approved one call. Re-check its definition within this operation.
    /// Authentication errors, timeout, cancellation or expiry never replay a call.
    func call(name: String, arguments: String, expected: DotMCPTool? = nil) async throws -> String {
        guard Self.validName(name) else { throw DotMCPError.invalidName }
        let params = try Self.parse(arguments)
        return try await perform { connection in
            let available = try await list(connection)
            guard let tool = available.first(where: { $0.name == name }), expected == nil || expected == tool
            else { throw DotMCPError.changed }
            let request = MCP.CallTool.request(.init(name: name, arguments: params))
            let result = try await connection.send(request)
            guard result.isError != true else { throw DotMCPError.toolFailed }
            var text = result.content.compactMap(Self.displayText)
                .joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty, let structured = result.structuredContent {
                text = try Self.json(structured)
            }
            if text.isEmpty {
                return result.content.isEmpty ? "Tool completed without output." : "Tool completed without text output."
            }
            let clean = Self.plain(connection.redacted(text))
            return clean.utf8.count <= 32_768 ? clean : String(decoding: clean.utf8.prefix(32_768), as: UTF8.self) + "\n[Result shortened]"
        }
    }

    // Display server-supplied text and public web links as data. Do not fetch
    // linked resources, expose local URIs or load binary content automatically.
    private static func displayText(_ item: MCP.Tool.Content) -> String? {
        switch item {
        case .text(let text, _, _): return text
        case .resource(let resource, _, _): return resource.text
        case .resourceLink(let uri, let name, _, _, _, _):
            guard let url = URL(string: uri), url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil else { return nil }
            return name + "\n" + url.absoluteString
        case .image, .audio: return nil
        }
    }

    private func perform<T>(_ action: (DotMCPTransport) async throws -> T) async throws -> T {
        try Self.validate(endpoint: endpoint, token: token)
        let connection = DotMCPTransport(endpoint: endpoint, token: token, protocolClass: protocolClass)
        do {
            try await connection.start()
            let result = try await action(connection)
            await connection.close()
            return result
        } catch {
            await connection.close()
            if Task.isCancelled { throw CancellationError() }
            throw error as? DotMCPError ?? DotMCPError.network
        }
    }

    private func list(_ connection: DotMCPTransport) async throws -> [DotMCPTool] {
        var tools: [DotMCPTool] = []
        var names = Set<String>(), cursors = Set<String>()
        var params = MCP.ListTools.Parameters()
        var bytes = 0
        for _ in 0..<16 {
            let result = try await connection.send(MCP.ListTools.request(params))
            for row in result.tools {
                let name = row.name
                guard Self.validName(name), row.inputSchema.objectValue?["type"]?.stringValue == "object"
                else { continue }
                guard names.insert(name).inserted else { throw DotMCPError.invalidResponse }
                let schemaText = try Self.json(row.inputSchema)
                let description = Self.plain(row.description ?? row.title ?? "")
                // Dot never mirrors arguments into HTTP headers, even at a server's request.
                guard !schemaText.contains("\"x-mcp-header\""), schemaText.utf8.count <= 65_536,
                      connection.redacted(schemaText) == schemaText, connection.redacted(name) == name else { continue }
                let tool = DotMCPTool(name: name, description: String(connection.redacted(description).prefix(2048)), inputSchema: schemaText)
                bytes += name.utf8.count + tool.description.utf8.count + schemaText.utf8.count
                guard tools.count < 512, bytes <= 1_048_576 else { throw DotMCPError.limit }
                tools.append(tool)
            }
            guard let cursor = result.nextCursor else { return tools }
            guard !cursor.isEmpty, cursor.utf8.count <= 4096,
                  cursors.insert(cursor).inserted else { throw DotMCPError.invalidResponse }
            params = .init(cursor: cursor)
        }
        throw DotMCPError.limit
    }

    private static func validName(_ name: String) -> Bool {
        name.range(of: #"^[a-zA-Z0-9_.-]{1,128}\z"#, options: .regularExpression) != nil
    }

    private static func json(_ value: MCP.Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u202A-\u202E\u2066-\u2069]"#, with: "", options: .regularExpression)
    }
}
