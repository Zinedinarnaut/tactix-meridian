import Darwin
import Foundation

/// The picker sends only the selected bytes through stdin. The reader receives
/// no file path, model keys or inherited environment, and has no network access.
enum DotOfficeDocument: String, CaseIterable, Sendable {
    case docx, pptx, xlsx

    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".local/share/atlas/markitdown", directoryHint: .isDirectory)
    static let sandbox = """
    (version 1)
    (deny default)
    (import "system.sb")
    (deny network*)
    (deny process-fork)
    (allow process-exec (subpath (param "ROOT")))
    (allow file-read* file-map-executable (subpath (param "ROOT")))
    (allow sysctl-read)
    """

    func excerpt(_ data: Data) async throws -> (String, Bool) {
        try Task.checkCancellation()
        let reader = Self.root.appending(path: "convert.py")
        let python = Self.root.appending(path: "venv/bin/python")
        guard FileManager.default.isReadableFile(atPath: reader.path),
              FileManager.default.isExecutableFile(atPath: python.path) else {
            throw AssistantError.api("The Office reader isn’t installed on this Mac. Choose text or a PDF instead.")
        }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "ROOT=" + Self.root.path, "-p", Self.sandbox,
                             python.path, "-IB", reader.path, rawValue]
        process.environment = ["ORT_DISABLE_TELEMETRY": "1", "OPENBLAS_NUM_THREADS": "1"]
        process.currentDirectoryURL = Self.root
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        let stdout = output.fileHandleForReading
        let failed = AssistantError.api("Couldn’t preview this Office document. Try a smaller, unlocked file without macros.")
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
              fcntl(stdout.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw failed }
        do { try process.run() } catch { throw failed }
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? stdout.close()
        }
        // A full pipe must never block the UI, timeout or cancellation checks.
        DispatchQueue.global(qos: .userInitiated).async {
            defer { try? writer.close() }
            try? writer.write(contentsOf: data)
        }
        let deadline = ContinuousClock.now + .seconds(20)
        let maximum = DotSkillFiles.excerptLimit + 1
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {
                throw AssistantError.api("This document took too long to preview. Try a smaller file.")
            }
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            if proc_pidinfo(process.processIdentifier, PROC_PIDTASKINFO, 0, &info, size) == size,
               info.pti_resident_size > 512 * 1024 * 1024 { throw failed }
            let count = Darwin.read(stdout.fileDescriptor, &buffer, buffer.count)
            if count > 0 {
                guard result.count + count <= maximum else { throw failed }
                result.append(contentsOf: buffer.prefix(count))
            } else if count == 0 && !process.isRunning {
                break
            } else {
                guard count == 0 || errno == EAGAIN || errno == EINTR else { throw failed }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        guard process.terminationStatus == 0, let marker = result.first, marker <= 1,
              let text = String(data: result.dropFirst(), encoding: .utf8) else { throw failed }
        return (text, marker == 1)
    }
}
