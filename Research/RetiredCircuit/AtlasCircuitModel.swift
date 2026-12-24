import Combine
import Darwin
import Foundation

struct AtlasCircuitResult: Decodable, Equatable, Sendable {
    let status: String
    let elapsedMs: Double
    let originHits: Int
}

struct AtlasCircuitSnapshot: Decodable, Equatable, Sendable {
    let generation: Int
    let running: [String: Bool]
    let result: AtlasCircuitResult?

    static func parse(_ data: Data) throws -> Self {
        let state = try JSONDecoder().decode(Self.self, from: data)
        guard state.generation > 0, Set(state.running.keys) == ["gateway", "entry", "middle", "exit"] else {
            throw CircuitFailure.protocolError
        }
        if let result = state.result {
            guard result.elapsedMs.isFinite, result.elapsedMs >= 0, result.originHits >= 0,
                  (result.status == "passed" && result.originHits == 1) ||
                  (result.status == "blocked" && result.originHits == 0) ||
                  result.status == "error" else { throw CircuitFailure.protocolError }
        }
        return state
    }
}

private enum CircuitFailure: Error { case missing, protocolError, timedOut }
private enum CircuitCommand: String, Sendable { case start, probe, pause, rebuild, state }

/// Each window gets one controller. No page URL, cookies or account details
/// cross this interface. Only the signed app's own helper can be launched.
@MainActor final class AtlasCircuitModel: ObservableObject {
    @Published private(set) var snapshot: AtlasCircuitSnapshot?
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    private let helper: URL
    private var controller: CircuitController?
    private var idle: Task<Void, Never>?
    private var refreshing = false

    init(helper: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AtlasCircuit")) {
        self.helper = helper
    }

    func start() {
        guard controller == nil else { return }
        let worker = CircuitController(helper: helper)
        controller = worker
        run(.start)
    }

    func refresh() {
        guard snapshot != nil, !refreshing, !isBusy else { return }
        run(.state)
    }
    func probe() { run(.probe) }
    func pause() { run(.pause) }
    func rebuild() { run(.rebuild) }

    func stop() {
        idle?.cancel()
        idle = nil
        controller?.stop()
        controller = nil
        snapshot = nil
        isBusy = false
        refreshing = false
        errorMessage = nil
    }

    deinit {
        idle?.cancel()
        controller?.stop()
    }

    private func run(_ command: CircuitCommand) {
        guard let controller, !isBusy else { return }
        let background = command == .state
        if background {
            refreshing = true
        } else {
            isBusy = true
            errorMessage = nil
            idle?.cancel()
        }
        controller.send(command) { [weak self, weak controller] response in
            guard let self, let controller, self.controller === controller else { return }
            if background { self.refreshing = false } else { self.isBusy = false }
            switch response {
            case .success(let state):
                if self.snapshot != state { self.snapshot = state }
                if !background {
                    self.idle = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(900))
                        guard !Task.isCancelled else { return }
                        self?.stop()
                    }
                }
            case .failure(let error):
                self.stop()
                switch error {
                case .missing: self.errorMessage = "This build is missing the Atlas Circuit helper."
                case .timedOut: self.errorMessage = "The circuit timed out. Start a new test."
                case .protocolError: self.errorMessage = "The circuit stopped responding. Start a new test."
                }
            }
        }
    }
}

/// The queue serializes process ownership, requests and replies. Pipe reads
/// have an explicit deadline and size limit and never block the main actor.
private final class CircuitController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Atlas.Circuit.control", qos: .userInitiated)
    private let helper: URL
    private var process: Process?
    private let input = Pipe()
    private let output = Pipe()

    init(helper: URL) { self.helper = helper }

    func send(_ command: CircuitCommand,
              completion: @escaping @MainActor @Sendable (Result<AtlasCircuitSnapshot, CircuitFailure>) -> Void) {
        queue.async { [self] in
            let reply: Result<AtlasCircuitSnapshot, CircuitFailure>
            do {
                if command == .start {
                    try launch()
                } else {
                    guard process?.isRunning == true else { throw CircuitFailure.protocolError }
                    try input.fileHandleForWriting.write(contentsOf: Data((command.rawValue + "\n").utf8))
                }
                reply = .success(try AtlasCircuitSnapshot.parse(readLine()))
            } catch {
                shutDown()
                reply = .failure(error as? CircuitFailure ?? .protocolError)
            }
            Task { @MainActor in completion(reply) }
        }
    }

    private func launch() throws {
        guard FileManager.default.isExecutableFile(atPath: helper.path),
              (try? helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw CircuitFailure.missing
        }
        let child = Process()
        child.executableURL = helper
        child.arguments = ["lab"]
        child.environment = [:]
        child.currentDirectoryURL = URL(fileURLWithPath: "/")
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw CircuitFailure.protocolError
        }
        try child.run()
        process = child
    }

    private func readLine() throws -> Data {
        let deadline = DispatchTime.now() + .seconds(12)
        let file = output.fileHandleForReading
        var descriptor = pollfd(fd: file.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var bytes = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while bytes.count < 4096 {
            let now = DispatchTime.now()
            guard now < deadline else { throw CircuitFailure.timedOut }
            let ms = Int32((deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000)
            let ready = poll(&descriptor, 1, max(ms, 1))
            if ready < 0 && errno == EINTR { continue }
            guard ready != 0 else { throw CircuitFailure.timedOut }
            guard ready > 0, descriptor.revents & Int16(POLLIN) != 0 else {
                throw CircuitFailure.protocolError
            }
            // FileHandle can wait to fill the entire buffer on a live pipe.
            // Read only what poll found, then return to the deadline check.
            let n = Darwin.read(descriptor.fd, &chunk, chunk.count - bytes.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw CircuitFailure.protocolError }
            bytes.append(contentsOf: chunk.prefix(n))
            if let end = bytes.firstIndex(of: 10) {
                guard end == bytes.count - 1 else { throw CircuitFailure.protocolError }
                return bytes
            }
        }
        throw CircuitFailure.protocolError
    }

    func stop() { queue.async { [self] in shutDown() } }

    private func shutDown() {
        guard let child = process else { return }
        process = nil
        // EOF ends the controller's lease. Closing its own worker pipes also
        // stops the relays if the browser or controller exits unexpectedly.
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        queue.asyncAfter(deadline: .now() + 3) {
            if child.isRunning { child.terminate() }
        }
    }
}
