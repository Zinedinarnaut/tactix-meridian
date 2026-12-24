import AVFoundation
import Foundation
import PDFKit
import Testing
@testable import Atlas

@Suite("Dot file skills")
struct DotSkillFilesTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func readsOnlyBoundedUTFEightWithNoParentPath() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("outline.md")
        try Data("# A note\n💬".utf8).write(to: url)
        let note = try await DotSkillFiles.read(url)
        #expect(note == DotSkillFile(name: "outline.md", text: "# A note\n💬", truncated: false, kind: .text))
        let prefix = String(repeating: "x", count: DotSkillFiles.excerptLimit - 1)
        try Data((prefix + "💬").utf8).write(to: url)
        let clipped = try await DotSkillFiles.read(url)
        #expect(clipped.truncated && clipped.text == prefix)
    }

    @Test func rejectsNonFilesBinaryOversizeAndCredentialLikeText() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("sample.log")
        let shortcut = folder.appendingPathComponent("shortcut.txt")
        try Data("safe".utf8).write(to: url)
        try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: url)
        await #expect(throws: AssistantError.self) { try await DotSkillFiles.read(shortcut) }
        await #expect(throws: AssistantError.self) { try await DotSkillFiles.read(folder) }
        await #expect(throws: AssistantError.self) { try await DotSkillFiles.read(url, audio: true) }
        for bytes in [Data([0, 1, 0]), Data([255]), Data("password: example".utf8),
                      Data(repeating: 65, count: 1_024 * 1_024 + 1)] {
            try bytes.write(to: url)
            await #expect(throws: AssistantError.self) { try await DotSkillFiles.read(url) }
        }
        let remote = try #require(URL(string: "https://example.com/note.txt"))
        await #expect(throws: AssistantError.self) { try await DotSkillFiles.read(remote) }
    }

    @Test func responsePDFKeepsSearchableTextAcrossPageBreaks() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("reply.pdf")
        let lines = (1...165).map { "Evidence from source #\($0)." }
        let bytes = try DotSkillFiles.pdfData(lines.joined(separator: "\n"))
        let document = try #require(PDFDocument(data: bytes))
        #expect(document.pageCount > 1)
        try bytes.write(to: url)
        let excerpt = try await DotSkillFiles.read(url)
        #expect(excerpt.kind == .pdf && !excerpt.truncated)
        #expect(lines.allSatisfy { excerpt.text.contains($0) })
        #expect(throws: AssistantError.self) { try DotSkillFiles.pdfData(" \n") }
        #expect(throws: AssistantError.self) { try DotSkillFiles.pdfData(String(repeating: "a", count: 262_145)) }
    }

    @Test func cancellationPreventsFileReads() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("note.txt")
        try Data("sample text".utf8).write(to: url)
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DotSkillFiles.read(url)
        }
        await #expect(throws: CancellationError.self) { try await work.value }
    }

    @Test func recordedFilesUseBoundedSequentialBuffersAndStopWhenCancelled() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sample.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        do {
            let recording = try AVAudioFile(forWriting: file, settings: format.settings)
            let samples = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
            samples.frameLength = samples.frameCapacity
            samples.floatChannelData?[0].initialize(repeating: 0.25, count: Int(samples.frameLength))
            for _ in 0..<46 { try recording.write(from: samples) }
        }
        let input = try AVAudioFile(forReading: file)
        var lengths = [AVAudioFrameCount]()
        let text = try await DotSkillFiles.transcript(of: input) { buffer in
            lengths.append(buffer.frameLength)
            #expect(buffer.floatChannelData?[0][Int(buffer.frameLength) - 1] == 0.25)
            return "Part \(lengths.count)"
        }
        #expect(text == "Part 1\nPart 2")
        #expect(lengths == [368_000, 368_000])
        let work = Task {
            let recording = try AVAudioFile(forReading: file)
            return try await DotSkillFiles.transcript(of: recording) { _ in
                #expect(recording.framePosition == 368_000)
                withUnsafeCurrentTask { $0?.cancel() }
                return "Stop"
            }
        }
        await #expect(throws: CancellationError.self) { try await work.value }
    }
}
