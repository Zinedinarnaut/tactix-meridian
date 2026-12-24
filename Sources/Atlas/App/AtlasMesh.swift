import Foundation
import Network

/// The Rust helper owns the tunnel, credentials, route selection and DNS.
/// Atlas only receives four loopback proxy ports for this process lifetime.
struct AtlasMesh {
    static let preference = "Atlas.MEN.enabled"
    enum Lane: String, CaseIterable, Sendable { case browser, dot, agent, services }

    struct Ports: Decodable {
        let browser, dot, agent, services: UInt16
        let pid: Int32

        static func validated(_ data: Data, for pid: Int32) -> Ports? {
            guard pid > 0, data.count <= 4096,
                  let record = try? JSONDecoder().decode(Self.self, from: data), record.pid == pid else { return nil }
            let ports = Set([record.browser, record.dot, record.agent, record.services])
            guard ports.count == 4, ports.allSatisfy({ $0 >= 1024 }) else { return nil }
            return record
        }

        subscript(_ lane: Lane) -> UInt16 {
            switch lane {
            case .browser: browser
            case .dot: dot
            case .agent: agent
            case .services: services
            }
        }
    }

    private let child: Process?
    private let control: Pipe?
    private let ports: Ports?
    let enabled: Bool
    let paired: Bool
    var available: Bool { child?.isRunning == true && ports != nil }

    // Freeze routing before the first window, including all XPC reconnects.
    // This also stops a settings change mixing direct and tunnelled traffic.
    static let current: AtlasMesh = {
        #if !ATLAS_ISOLATION_TEST && !ATLAS_BENCHMARK
        if Bundle.main.bundleIdentifier == "com.ziz.native-atlas" {
            return AtlasMesh(enabled: UserDefaults.standard.bool(forKey: preference),
                             folder: URL.applicationSupportDirectory.appending(path: "Atlas MEN"),
                             helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/atlas-men"))
        }
        #endif
        return AtlasMesh(enabled: false, folder: nil, helper: nil)
    }()

    init(enabled: Bool, folder: URL?, helper: URL?) {
        self.enabled = enabled
        let client = folder?.appending(path: "client")
        paired = Self.privateItem(folder, type: .typeDirectory) && Self.privateItem(client, type: .typeDirectory)
            && client.map { FileManager.default.fileExists(atPath: $0.appending(path: "routes.json").path) } == true
        guard enabled, paired, let folder, let client, let helper,
              let launched = Self.start(helper: helper, folder: folder, client: client) else {
            child = nil
            control = nil
            ports = nil
            return
        }
        (child, control, ports) = launched
    }

    private static func privateItem(_ url: URL?, type: FileAttributeType) -> Bool {
        guard let url, let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == type, (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mode = attrs[.posixPermissions] as? NSNumber else { return false }
        return mode.intValue & 0o077 == 0
    }

    private static func start(helper: URL, folder: URL, client: URL) -> (Process, Pipe, Ports)? {
        // A random file per launch avoids reusing stale ports after a crash.
        // No network operation is required to bind the local listeners.
        let state = folder.appending(path: "run-\(UUID().uuidString).json")
        let pipe = Pipe()
        let process = Process()
        process.executableURL = helper
        process.arguments = ["client", "--dir", client.path, "--state", state.path]
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: state) }
        let deadline = ContinuousClock.now + .seconds(2)
        while process.isRunning && ContinuousClock.now < deadline {
            if privateItem(state, type: .typeRegular), let data = try? Data(contentsOf: state),
               let ports = Ports.validated(data, for: process.processIdentifier) {
                return (process, pipe, ports)
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        try? pipe.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        return nil
    }

    static func dotReport(_ command: DotMeshCommand) async throws -> DotMeshReport {
        try await readReport(command.rawValue, limit: .seconds(15))
    }

    static func probe() async throws -> MeshStatusReport {
        try await readReport("probe", limit: .seconds(5))
    }

    // Only these two typed callers select a bundled helper operation.
    private static func readReport<T: Decodable & Sendable>(_ operation: String, limit: Duration) async throws -> T {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/atlas-men")
        let client = URL.applicationSupportDirectory.appending(path: "Atlas MEN/client")
        let work = Task.detached(priority: .userInitiated) {
            let process = Process()
            let output = Pipe()
            process.executableURL = helper
            process.arguments = [operation, "--dir", client.path]
            process.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try Task.checkCancellation()
            try process.run()
            defer {
                if process.isRunning { process.terminate() }
                try? output.fileHandleForReading.close()
            }
            let deadline = ContinuousClock.now + limit
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(25))
            }
            try Task.checkCancellation()
            guard process.terminationStatus == 0,
                  let bytes = try output.fileHandleForReading.read(upToCount: 8193),
                  bytes.count <= 8192 else { throw URLError(.badServerResponse) }
            return try JSONDecoder().decode(T.self, from: bytes)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    func stop() { try? control?.fileHandleForWriting.close() }

    func onExit(_ operation: @escaping @Sendable () -> Void) {
        child?.terminationHandler = { _ in operation() }
    }

    /// Zero means disabled. An unavailable helper keeps a fixed, closed
    /// loopback route, so neither stack can silently fall back to direct.
    func port(_ lane: Lane) -> UInt16 {
        guard enabled else { return 0 }
        guard available, let ports else { return 1 }
        return ports[lane]
    }

    func configure(_ configuration: URLSessionConfiguration, for lane: Lane) {
        let value = port(lane)
        guard value != 0 else { return }
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: value)!))
        proxy.allowFailover = false
        configuration.proxyConfigurations = [proxy]
        configuration.protocolClasses = [MeshLocalBlocker.self] + (configuration.protocolClasses ?? [])
    }

    // CFNetwork can bypass an explicit proxy for local addresses even when
    // failover is disabled. Only send DNS names to the Rust routing policy.
    static func accepts(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased(),
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]+$"#,
                         options: .regularExpression) != nil,
              let suffix = host.split(separator: ".").last else { return false }
        return !["localhost", "local", "localdomain", "arpa", "lan", "internal", "home"].contains(suffix)
    }
}

private final class MeshLocalBlocker: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { !AtlasMesh.accepts(request.url) }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)) }
    override func stopLoading() {}
}
