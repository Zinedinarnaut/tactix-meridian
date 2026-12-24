import Darwin
import Foundation
import Network

/// A connection hint for the browser WebSocket only. The public hostname,
/// TLS verification and account token are identical on both paths.
struct DotBrowserLAN: Equatable, Sendable {
    private struct Routes: Decodable {
        struct Peer: Decodable { var address: String }
        var peers: [Peer]
    }

    struct Interface {
        var address: UInt32
        var mask: UInt32
    }

    let address: String
    private init(address: String) { self.address = address }

    static func current(for endpoint: CTOSAccountEndpoint) -> Self? {
        let mesh = AtlasMesh.current
        guard !mesh.enabled, mesh.paired, endpoint.url.port == nil,
              endpoint == CTOSAccountConfiguration.endpoint(environment: [:]),
              AtlasMesh.accepts(endpoint.url) else { return nil }
        let file = URL.applicationSupportDirectory.appending(path: "Atlas MEN/client/routes.json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let permissions = attrs[.posixPermissions] as? NSNumber, permissions.intValue & 0o077 == 0,
              let size = attrs[.size] as? NSNumber, size.intValue <= 16_384,
              let data = try? Data(contentsOf: file) else { return nil }
        return select(data, interfaces: interfaces())
    }

    static func select(_ data: Data, interfaces: [Interface]) -> Self? {
        guard !interfaces.isEmpty, data.count <= 16_384,
              let routes = try? JSONDecoder().decode(Routes.self, from: data), routes.peers.count <= 32 else { return nil }
        for peer in routes.peers {
            guard let ip = IPv4Address(peer.address), ip.rawValue.map({ String($0) }).joined(separator: ".") == peer.address else { continue }
            let octets = ip.rawValue
            guard octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
                    (octets[0] == 192 && octets[1] == 168),
                  (1...254).contains(octets[3]) else { continue }
            let number = octets.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            // Require both an on-link address and the relay's /24 boundary.
            if interfaces.contains(where: { local in
                let difference = local.address ^ number
                return local.mask != 0 && difference != 0 && (difference & (local.mask | 0xffffff00)) == 0 &&
                    number & ~local.mask != 0 && number & ~local.mask != ~local.mask
            }) { return Self(address: peer.address) }
        }
        return nil
    }

    private static func interfaces() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return [] }
        defer { freeifaddrs(head) }
        func ipv4(_ pointer: UnsafeMutablePointer<sockaddr>?) -> UInt32? {
            guard let pointer, pointer.pointee.sa_family == AF_INET else { return nil }
            return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
        }
        var result = [Interface]()
        for entry in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard String(cString: interface.ifa_name).hasPrefix("en"),
                  interface.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  let address = ipv4(interface.ifa_addr), let mask = ipv4(interface.ifa_netmask) else { continue }
            result.append(Interface(address: address, mask: mask))
        }
        return result
    }

    func configure(_ configuration: URLSessionConfiguration) {
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(address), port: 9443))
        // Failover happens explicitly, before Dot sends the stream command.
        proxy.allowFailover = false
        configuration.proxyConfigurations = [proxy]
    }

    struct Unavailable: Error {}
    static func connect<T: Sendable>(_ route: Self?, open: (Self?) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if let route {
            do { return try await open(route) }
            catch is Unavailable { try Task.checkCancellation() }
        }
        return try await open(nil)
    }
}

/// Wait only for the TLS and WebSocket upgrade. A slow desktop startup is
/// independent of the network probe. Never race two authenticated desktops.
final class DotLANHandshake: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let signal = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))

    func waitForUpgrade(timeout: Duration = .milliseconds(850)) async throws {
        let expiry = Task {
            try await Task.sleep(for: timeout)
            signal.continuation.finish()
        }
        defer { expiry.cancel() }
        var events = signal.stream.makeAsyncIterator()
        let opened = await events.next()
        try Task.checkCancellation()
        guard opened == true else { throw DotBrowserLAN.Unavailable() }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        signal.continuation.yield(true)
        signal.continuation.finish()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        signal.continuation.finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        signal.continuation.finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
