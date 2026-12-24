import Foundation
import ImageIO

/// Stream is the only message carrying the per-tab key. Every subsequent input
/// belongs to that socket. No local document, pasteboard or credential is encoded.
enum DotBrowserCommand: Equatable, Sendable {
    enum Phase: String, Sendable { case down, up, move }
    case stream(UUID), navigate(URL)
    case pointer(x: Int, y: Int, phase: Phase, button: Int)
    case scroll(x: Int, y: Int, dy: Int)
    case key(String, modifiers: Int), text(String)
    case takeOver, giveBack, close, frameDecoded

    var isMotion: Bool {
        switch self {
        case .pointer(_, _, .move, _), .scroll: return true
        default: return false
        }
    }

    func payload() throws -> String {
        let fields: [String: Any]
        let bad = CTOSAccountError.invalidResponse
        switch self {
        case .stream(let id):
            fields = ["op": "stream", "session": id.uuidString.lowercased()]
        case .navigate(let url):
            guard DotBrowserPolicy.allowed(url) else { throw bad }
            fields = ["op": "navigate", "url": url.absoluteString]
        case .pointer(let x, let y, let phase, let button):
            guard (0..<1024).contains(x), (0..<768).contains(y), (0...2).contains(button) else { throw bad }
            fields = ["op": "pointer", "x": x, "y": y, "phase": phase.rawValue, "button": button]
        case .scroll(let x, let y, let dy):
            guard (0..<1024).contains(x), (0..<768).contains(y), (-1500...1500).contains(dy), dy != 0 else { throw bad }
            fields = ["op": "scroll", "x": x, "y": y, "dy": dy]
        case .key(let key, let modifiers):
            guard (0...15).contains(modifiers), (1...32).contains(key.utf8.count),
                  key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { throw bad }
            fields = ["op": "key", "key": key, "modifiers": modifiers]
        case .text(let text):
            guard (1...2048).contains(text.utf8.count), !text.contains("\0") else { throw bad }
            fields = ["op": "text", "text": text]
        case .takeOver: fields = ["op": "takeover"]
        case .giveBack: fields = ["op": "return"]
        case .close: fields = ["op": "close"]
        case .frameDecoded: fields = ["op": "activity"]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }
}

enum DotBrowserFailure: String, Error, Decodable {
    case expired, blocked, busy, failed
}

struct DotBrowserFrame: Sendable {
    static let limit = 1_048_576
    let session: UUID
    let image: CGImage
    let title: String?

    private struct Wire: Decodable {
        let session: UUID
        let title: String?
        let jpeg: Data?
        let error: DotBrowserFailure?
        let text: String?
    }

    static func decode(_ data: Data, session: UUID) throws -> Self {
        guard data.count <= limit, let wire = try? JSONDecoder().decode(Wire.self, from: data),
              wire.session == session else { throw CTOSAccountError.invalidResponse }
        if let error = wire.error { throw error }
        guard let jpeg = wire.jpeg else { throw CTOSAccountError.invalidResponse }
        return try decodeImage(jpeg, wire: wire)
    }

    /// ATF1, unsigned big-endian metadata length, UTF-8 JSON, then the JPEG.
    /// Errors and compatibility frames continue to arrive as JSON text.
    static func decodeBinary(_ packet: Data, session: UUID) throws -> Self {
        guard packet.count > 8, packet.count <= limit, packet.starts(with: "ATF1".utf8) else {
            throw CTOSAccountError.invalidResponse
        }
        let size = packet.dropFirst(4).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...16_384).contains(size), 8 + size < packet.count,
              let wire = try? JSONDecoder().decode(Wire.self, from: packet.dropFirst(8).prefix(size)),
              wire.session == session, wire.jpeg == nil, wire.error == nil, wire.text == nil else {
            throw CTOSAccountError.invalidResponse
        }
        let jpeg = packet.dropFirst(8 + size)
        guard jpeg.count <= limit * 3 / 4, jpeg.starts(with: [0xff, 0xd8, 0xff]),
              jpeg.suffix(2).elementsEqual([0xff, 0xd9]) else { throw CTOSAccountError.invalidResponse }
        return try decodeImage(jpeg, wire: wire)
    }

    private static func decodeImage(_ jpeg: Data, wire: Wire) throws -> Self {
        guard (wire.title?.utf8.count ?? 0) <= 2048,
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetType(source) as String? == "public.jpeg",
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              info[kCGImagePropertyPixelWidth] as? Int == 1024, info[kCGImagePropertyPixelHeight] as? Int == 768,
              let frame = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              frame.width == 1024, frame.height == 768 else { throw CTOSAccountError.invalidResponse }
        return Self(session: wire.session, image: frame, title: wire.title.map { String($0.prefix(160)) })
    }
}

protocol DotBrowserStream: Sendable {
    func send(_ input: DotBrowserCommand) async throws
    func receive() async throws -> DotBrowserFrame
    func ping() async throws
    func cancel()
}

extension DotBrowserStream {
    /// Decode independently of SwiftUI. If rendering is briefly busy, show
    /// the latest complete desktop rather than playing through stale frames.
    /// The first handshake frame and terminal errors never enter this buffer.
    func frames(session: UUID) -> AsyncThrowingStream<DotBrowserFrame, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let reader = Task.detached(priority: .userInitiated) {
                do {
                    while !Task.isCancelled {
                        let frame = try await self.receive()
                        guard frame.session == session else { throw CTOSAccountError.invalidResponse }
                        if case .terminated = continuation.yield(frame) { return }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }
}

struct DotBrowserConnection: Sendable {
    let stream: any DotBrowserStream
    let first: DotBrowserFrame
}

/// A new ephemeral session for each stream. No cookies, caches, credentials,
/// HTTP redirects or custom trust decisions are shared with the Mac browser.
final class DotBrowserSocket: DotBrowserStream {
    private let session: UUID
    private let client: URLSession
    private let socket: URLSessionWebSocketTask

    private let handshake: DotLANHandshake?

    init(request: URLRequest, session: UUID, lan: DotBrowserLAN? = nil) {
        self.session = session
        let configuration = URLSessionConfiguration.ephemeral
        if let lan, !AtlasMesh.current.enabled {
            lan.configure(configuration)
            handshake = DotLANHandshake()
        } else {
            AtlasMesh.current.configure(configuration, for: .dot)
            handshake = nil
        }
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let delegate: URLSessionDelegate = handshake ?? CTOSAccountRedirectDelegate()
        client = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        var request = request
        request.setValue("jpeg-v1", forHTTPHeaderField: "X-Atlas-Frames")
        socket = client.webSocketTask(with: request)
        socket.maximumMessageSize = DotBrowserFrame.limit
    }

    deinit { cancel() }

    func start() async throws -> DotBrowserConnection {
        socket.resume()
        let timeout = Task {
            try await Task.sleep(for: .seconds(25))
            cancel()
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            do {
                try await handshake?.waitForUpgrade()
                try Task.checkCancellation()
                try await send(.stream(session))
                let frame = try await receive()
                try Task.checkCancellation()
                return DotBrowserConnection(stream: self, first: frame)
            } catch {
                defer { cancel() }
                try Task.checkCancellation()
                switch (socket.response as? HTTPURLResponse)?.statusCode ?? 0 {
                case 401: throw CTOSAccountError.unauthorized
                case 403: throw CTOSAccountError.forbidden
                case 429: throw CTOSAccountError.rateLimited
                case 300..<400: throw CTOSAccountError.redirectRejected
                case 400..<500: throw CTOSAccountError.invalidResponse
                default: throw error
                }
            }
        } onCancel: { self.cancel() }
    }

    func send(_ input: DotBrowserCommand) async throws {
        try Task.checkCancellation()
        try await socket.send(.string(try input.payload()))
    }

    func receive() async throws -> DotBrowserFrame {
        let message = try await socket.receive()
        let frame: DotBrowserFrame
        switch message {
        case .string(let text): frame = try DotBrowserFrame.decode(Data(text.utf8), session: session)
        case .data(let packet): frame = try DotBrowserFrame.decodeBinary(packet, session: session)
        @unknown default: throw CTOSAccountError.invalidResponse
        }
        // Hand the frame to the renderer without waiting on a busy uplink.
        // An acknowledgement failure closes this session to trigger a retry.
        try Task.checkCancellation()
        socket.send(.string(try DotBrowserCommand.frameDecoded.payload())) { [weak self] error in
            if error != nil { self?.cancel() }
        }
        return frame
    }

    func ping() async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            socket.sendPing { error in
                if let error { reply.resume(throwing: error) }
                else { reply.resume() }
            }
        }
    }

    func cancel() {
        socket.cancel(with: .goingAway, reason: nil)
        client.invalidateAndCancel()
    }
}

@MainActor struct DotBrowserAccess {
    struct Owner: Equatable {
        let identity: String
        let authentication: UUID
        let connection: UUID
    }
    let owner: Owner
    let current: @MainActor () -> Bool
    let close: @MainActor (UUID) async -> Void
    var didClose: (@MainActor (UUID) -> Void)? = nil
    let connect: @MainActor (UUID) async throws -> DotBrowserConnection
}
