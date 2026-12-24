import Foundation
import NaturalLanguage
import Darwin

/// Mem0 and pgvector are disposable rankers. The encrypted profile is the
/// authority for every turn. No text, saved IDs or account data cross the pipe.
final class DotRecall: @unchecked Sendable {
    static let shared = DotRecall(
        python: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/atlas/dot-memory-45/venv/bin/python"),
        script: Bundle.main.url(forResource: "recall", withExtension: "py", subdirectory: "Dot")
    )

    private let queue = DispatchQueue(label: "atlas.dot.recall", qos: .utility)
    private let python: URL
    private let script: URL?
    // These properties are touched only on queue, including during warmup.
    private var child: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var model: NLEmbedding?
    private var retryAfter = Date.distantPast

    init(python: URL, script: URL?) {
        self.python = python
        self.script = script
    }

    func warm() {
        guard script != nil else { return }
        queue.async { _ = self.start() }
    }

    struct Batch: Encodable {
        let vectors: [[Float]]
        let weights: [Double]
    }

    /// Keep the original Rust ranker on machines without the optional
    /// runtime, while it starts, and whenever the response misses its budget.
    func matches(_ notes: [String], question: String, budget: TimeInterval = 0.18) async -> [String]? {
        guard script != nil, !notes.isEmpty, notes.count <= 50, !Task.isCancelled, budget > 0, budget <= 60,
              question.utf8.count <= 8000, !AtlasSearchQuery.looksSensitive(question),
              notes.allSatisfy(DotMemoryLearning.isSafe) else { return nil }
        let (stream, sink) = AsyncStream<[String]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let deadline = DispatchTime.now() + budget
        DispatchQueue.global().asyncAfter(deadline: deadline) { sink.finish() }
        queue.async {
            defer { sink.finish() }
            guard DispatchTime.now() < deadline, self.start(), DispatchTime.now() < deadline,
                  let model = self.model, let batch = Self.batch(model, notes: notes, question: question),
                  DispatchTime.now() < deadline else { return }
            do {
                var data = try JSONEncoder().encode(batch)
                data.append(10)
                let ioDeadline = min(deadline, .now() + .seconds(2))
                try self.write(data, until: ioDeadline)
                let indices = try JSONDecoder().decode([Int].self, from: self.line(until: ioDeadline))
                guard let result = Self.select(indices, in: notes) else { self.stop(); return }
                sink.yield(result)
            } catch { self.stop() }
        }
        for await result in stream { return result }
        return nil
    }

    static func select(_ indices: [Int], in notes: [String]) -> [String]? {
        guard indices.count <= 3, Set(indices).count == indices.count,
              indices.allSatisfy(notes.indices.contains) else { return nil }
        return indices.map { notes[$0] }
    }

    private static func batch(_ model: NLEmbedding, notes: [String], question: String) -> Batch? {
        let query = Set(DotPolicy.terms(question))
        var vectors = [[Float]]()
        for text in [question] + notes {
            guard let row = model.vector(for: text), row.count == 512 else { return nil }
            let norm = sqrt(row.reduce(0) { $0 + $1 * $1 })
            guard norm.isFinite, norm > 0 else { return nil }
            vectors.append(row.map { Float($0 / norm) })
        }
        let weights = notes.map { note in
            let words = Set(DotPolicy.terms(note))
            return Double(query.intersection(words).count) / Double(max(1, min(query.count, words.count)))
        }
        return Batch(vectors: vectors, weights: weights)
    }

    private func start() -> Bool {
        if child?.isRunning == true { return true }
        guard Date() >= retryAfter, let script, FileManager.default.isExecutableFile(atPath: python.path) else { return false }
        if model == nil { model = NLEmbedding.sentenceEmbedding(for: .english) }
        guard model?.dimension == 512 else { retryAfter = Date().addingTimeInterval(60); return false }
        let task = Process(), writer = Pipe(), reader = Pipe()
        let fd = writer.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
        task.executableURL = python
        task.arguments = ["-IBu", script.path]
        task.environment = ["PATH": "/usr/bin:/bin", "MEM0_TELEMETRY": "false"]
        task.standardInput = writer
        task.standardOutput = reader
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            child = task
            input = writer.fileHandleForWriting
            output = reader.fileHandleForReading
            guard try line(until: .now() + .seconds(30)) == Data("ready".utf8) else {
                stop(); return false
            }
            return true
        } catch { stop(); return false }
    }

    // One deadline covers the whole frame, even if a worker stops reading
    // halfway through a maximum-size batch or only returns a partial reply.
    private func wait(_ fd: Int32, for event: Int16, until deadline: DispatchTime) throws {
        var item = pollfd(fd: fd, events: event, revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw CocoaError(.fileReadUnknown) }
            let ms = Int32((deadline.uptimeNanoseconds - now) / 1_000_000) + 1
            let status = poll(&item, 1, ms)
            if status == -1 && errno == EINTR { continue }
            guard status > 0, item.revents & event != 0 else { throw CocoaError(.fileReadUnknown) }
            return
        }
    }

    private func write(_ data: Data, until deadline: DispatchTime) throws {
        guard let fd = input?.fileDescriptor else { throw CocoaError(.fileWriteUnknown) }
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { throw CocoaError(.fileWriteUnknown) }
            var offset = 0
            while offset < bytes.count {
                try wait(fd, for: Int16(POLLOUT), until: deadline)
                let written = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if written < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard written > 0 else { throw CocoaError(.fileWriteUnknown) }
                offset += written
            }
        }
    }

    private func line(until deadline: DispatchTime) throws -> Data {
        guard let output else { throw CocoaError(.fileReadUnknown) }
        var line = Data()
        while line.count < 128 {
            try wait(output.fileDescriptor, for: Int16(POLLIN), until: deadline)
            guard let part = try output.read(upToCount: 1), let byte = part.first else { break }
            if byte == 10 { return line }
            line.append(byte)
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    private func stop() {
        try? input?.close()
        try? output?.close()
        // Closing stdin triggers the normal PostgreSQL shutdown path.
        if let process = child {
            queue.asyncAfter(deadline: .now() + .seconds(3)) {
                if process.isRunning { process.terminate() }
            }
        }
        child = nil
        input = nil
        output = nil
        retryAfter = Date().addingTimeInterval(60)
    }
}
