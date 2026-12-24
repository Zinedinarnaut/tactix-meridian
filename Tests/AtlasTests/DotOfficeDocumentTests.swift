import Foundation
import Testing
@testable import Atlas

@Suite("Dot Office documents", .enabled(if: FileManager.default.isReadableFile(
    atPath: DotOfficeDocument.root.appending(path: "convert.py").path)))
struct DotOfficeDocumentTests {
    private let python = DotOfficeDocument.root.appending(path: "venv/bin/python")

    @Test func readsOnlyBoundedReviewedMarkdown() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/OfficeDocuments.py")
        let generate = Process()
        generate.executableURL = python
        generate.arguments = ["-IB", fixtures.path, folder.path]
        generate.environment = [:]
        try generate.run()
        generate.waitUntilExit()
        try #require(generate.terminationStatus == 0)

        let word = try await DotSkillFiles.read(folder.appending(path: "outline.docx"))
        #expect(word == DotSkillFile(name: "outline.docx", text: "Word outline", truncated: false, kind: .office))
        let slides = try await DotSkillFiles.read(folder.appending(path: "slides.pptx"))
        #expect(slides.text.contains("# Release schedule"))
        let sheet = try await DotSkillFiles.read(folder.appending(path: "inventory.xlsx"))
        #expect(sheet.text.contains("## Fruit inventory"))
        #expect(sheet.text.contains("| Pear | 42 |"))
        let clipped = try await DotSkillFiles.read(folder.appending(path: "clip.docx"))
        #expect(clipped.truncated && clipped.text == String(repeating: "x", count: DotSkillFiles.excerptLimit - 1))

        try Data("ordinary text".utf8).write(to: folder.appending(path: "fake.docx"))
        try FileManager.default.copyItem(at: folder.appending(path: "slides.pptx"), to: folder.appending(path: "wrong.xlsx"))
        for name in ["private.docx", "oversized.docx", "fake.docx", "wrong.xlsx"] {
            await #expect(throws: AssistantError.self) { try await DotSkillFiles.read(folder.appending(path: name)) }
        }
    }

    @Test func sandboxDeniesSocketsAndUnrelatedFiles() throws {
        let unrelated = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("outside the runtime".utf8).write(to: unrelated)
        defer { try? FileManager.default.removeItem(at: unrelated) }
        let probe = Process()
        probe.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        probe.environment = [:]
        probe.arguments = ["-D", "ROOT=" + DotOfficeDocument.root.path, "-p", DotOfficeDocument.sandbox,
                           python.path, "-IB", "-c", """
            import socket, sys
            for attempt in [lambda: socket.socket().bind(("127.0.0.1", 0)), lambda: open(sys.argv[1], "rb")]:
                try:
                    attempt()
                except PermissionError:
                    continue
                sys.exit(1)
            """, unrelated.path]
        try probe.run()
        probe.waitUntilExit()
        #expect(probe.terminationStatus == 0)
    }
}
