import Foundation
import Darwin

/// One dedicated exit identity per paired Mac. There is no fallback to the
/// user's SSH config, login keys, password, agent or default known_hosts.
struct RelayPairing {
    let folder: URL
    let host: String

    init(folder: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Atlas Relay")) throws {
        self.folder = folder
        host = try String(contentsOf: folder.appendingPathComponent("host"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard host.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}$"#, options: .regularExpression) != nil
        else { throw RelayError.unpaired }
        for name in ["identity","known_hosts"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let mode = attributes[.posixPermissions] as? NSNumber,
                  mode.intValue & 0o077 == 0 else { throw RelayError.unpaired }
        }
    }

    func process(socket: String, master: Bool) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        var args = ["-F", "/dev/null", "-T", "-S", socket, "-i", folder.appendingPathComponent("identity").path,
                    "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
                    "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=known_hosts",
                    "-o", "GlobalKnownHostsFile=/dev/null", "-o", "HostKeyAlias=atlas-exit",
                    "-o", "UpdateHostKeys=no", "-o", "ConnectTimeout=6", "-o", "ServerAliveInterval=10",
                    "-o", "ServerAliveCountMax=2", "-o", "ClearAllForwardings=yes"]
        if master { args += ["-M", "-N"] }
        process.arguments = args + ["atlas-route@" + host]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}

enum RelayError: Error { case unpaired, disconnected }

/// WebKit sends CONNECT to a kernel-assigned loopback socket. Each accepted
/// descriptor goes straight to an OpenSSH channel. The remote account can only
/// open the private Atlas exit socket. TLS to the site remains end to end.
@MainActor final class AtlasRelay {
    private var master: Process?
    private var channels: [UUID: Process] = [:]
    private var source: DispatchSourceRead?
    private var directory: URL?
    private var suspended = false
    var disconnected: (() -> Void)?
    private(set) var port: UInt16?

    func connect(pairing: RelayPairing) async throws -> UInt16 {
        stop()
        let directory = URL(fileURLWithPath: "/tmp/atlas-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        self.directory = directory
        let socket = directory.appendingPathComponent("control").path
        let master = pairing.process(socket: socket, master: true)
        self.master = master
        master.terminationHandler = { [weak self] process in
            Task { @MainActor in
                guard let self, self.master === process else { return }
                self.disconnected?()
                self.stop()
            }
        }
        do {
            try master.run()
            for _ in 0..<170 {
                try Task.checkCancellation()
                guard master.isRunning, master === self.master else { throw RelayError.disconnected }
                if FileManager.default.fileExists(atPath: socket) {
                    return try listen(pairing: pairing, control: socket)
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw RelayError.disconnected
        } catch {
            if master === self.master { stop() }
            throw error
        }
    }

    private func listen(pairing: RelayPairing, control: String) throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw RelayError.disconnected }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var length = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                Darwin.bind(fd, raw, length) == 0 && getsockname(fd, raw, &length) == 0
            }
        }
        guard bound, fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              Darwin.listen(fd, 48) == 0 else { close(fd); throw RelayError.disconnected }
        let listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        listener.setCancelHandler { close(fd) }
        listener.setEventHandler { [weak self] in
            guard let self, self.source?.handle == UInt(fd), !self.suspended, self.master?.isRunning == true else { return }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            let input = FileHandle(fileDescriptor: client, closeOnDealloc: true)
            defer { try? input.close() }
            guard fcntl(client, F_SETFL, 0) == 0 else { return }
            let outputFD = dup(client)
            guard outputFD >= 0 else { return }
            let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
            defer { try? output.close() }
            let channel = pairing.process(socket: control, master: false)
            channel.standardInput = input
            channel.standardOutput = output
            let id = UUID()
            channel.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.channels.removeValue(forKey: id) != nil else { return }
                    if self.suspended { self.suspended = false; self.source?.resume() }
                }
            }
            do {
                try channel.run()
                self.channels[id] = channel
                // Leave headroom below the OpenSSH default MaxSessions.
                if self.channels.count >= 9 { self.suspended = true; self.source?.suspend() }
            } catch { return }
        }
        source = listener
        let value = UInt16(bigEndian: address.sin_port)
        port = value
        listener.resume()
        return value
    }

    func stop() {
        if suspended { source?.resume(); suspended = false }
        source?.cancel()
        source = nil
        port = nil
        for child in channels.values where child.isRunning { child.terminate() }
        channels.removeAll()
        if let master, master.isRunning { master.terminate() }
        master = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }
}
