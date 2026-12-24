import AppKit
import CoreText
import PDFKit
import UniformTypeIdentifiers

/// A one-time excerpt. No file URL, folder access or security-scoped bookmark
/// survives the picker, and the model cannot choose a path.
struct DotSkillFile: Equatable, Sendable {
    enum Kind: Sendable { case text, pdf, office, transcript }
    let name: String
    let text: String
    let truncated: Bool
    let kind: Kind
}

enum DotSkillFiles {
    static let excerptLimit = 32 * 1_024

    @MainActor static func attachmentPanel(audio: Bool) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        let extensions = ["md", "log", "rs", "toml", "yaml", "yml"] + DotOfficeDocument.allCases.map(\.rawValue)
        panel.allowedContentTypes = audio ? [.audio] : [.pdf, .text, .sourceCode, .json, .xml] +
            extensions.compactMap { UTType(filenameExtension: $0) }
        // macOS 27 recalculates these flags when the type filter changes.
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = audio ? "Transcribe on Mac" : "Preview"
        panel.message = audio
            ? "Transcribe one recording on this Mac in your system language. Up to 10 minutes and 48 MB. You can review the text before sending it."
            : "Preview on this Mac before sending. Choose text or code (1 MB), DOCX, PPTX or XLSX (10 MB), or PDF (20 MB)."
        return panel
    }

    @MainActor static func pick(audio: Bool = false) async throws -> DotSkillFile? {
        guard let url = try await choose(attachmentPanel(audio: audio)) else { return nil }
        return try await read(url, audio: audio)
    }

    @MainActor private static func choose(_ panel: NSSavePanel) async throws -> URL? {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let response = await panel.begin()
            try Task.checkCancellation()
            return response == .OK ? panel.url : nil
        } onCancel: {
            Task { @MainActor in panel.cancel(nil) }
        }
    }

    static func read(_ url: URL, audio: Bool = false) async throws -> DotSkillFile {
        try Task.checkCancellation()
        guard url.isFileURL else { throw AssistantError.api("Choose a local file.") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentTypeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
            throw AssistantError.api("Choose a regular file.")
        }
        let pdf = url.pathExtension.lowercased() == "pdf" || attributes.contentType == .pdf
        let office = DotOfficeDocument(rawValue: url.pathExtension.lowercased())
        let megabytes = audio ? 48 : pdf ? 20 : office != nil ? 10 : 1
        let limit = megabytes * 1_024 * 1_024
        let sizeError = AssistantError.api("Choose a nonempty file up to \(megabytes) MB.")
        guard let size = attributes.fileSize, size > 0, size <= limit else { throw sizeError }

        let name = url.lastPathComponent
        guard !name.contains(where: \.isNewline), !AtlasSearchQuery.looksSensitive(name) else {
            throw AssistantError.api("Choose a file with a different name.")
        }
        let text: String
        var truncated = false
        if audio {
            guard attributes.contentType?.conforms(to: .audio) == true else {
                throw AssistantError.api("Choose an audio file such as M4A, MP3 or WAV.")
            }
            text = try await transcribe(url)
        } else {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var bytes = Data()
            while let chunk = try handle.read(upToCount: min(262_144, limit - bytes.count + 1)), !chunk.isEmpty {
                try Task.checkCancellation()
                guard bytes.count + chunk.count <= limit else { throw sizeError }
                bytes.append(chunk)
            }
            if pdf {
                (text, truncated) = try pdfExcerpt(bytes)
            } else if let office {
                (text, truncated) = try await office.excerpt(bytes)
            } else {
                guard !bytes.contains(0), let decoded = String(data: bytes, encoding: .utf8) else {
                    throw AssistantError.api("Choose UTF-8 text, a PDF with selectable text, DOCX, PPTX or XLSX.")
                }
                text = decoded
            }
        }
        try Task.checkCancellation()
        let excerpt = AppleTextBudget.prefix(text, bytes: excerptLimit)
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AssistantError.api(pdf ? "This PDF has no selectable text in the first 100 pages." : "No readable text was found.")
        }
        guard !AtlasSearchQuery.looksSensitive(excerpt) else {
            throw AssistantError.api("Remove passwords, keys and other credentials from this file before attaching it.")
        }
        return DotSkillFile(name: name, text: excerpt, truncated: truncated || excerpt.utf8.count < text.utf8.count,
                            kind: audio ? .transcript : pdf ? .pdf : office != nil ? .office : .text)
    }

    private static func pdfExcerpt(_ data: Data) throws -> (String, Bool) {
        guard let document = PDFDocument(data: data), !document.isLocked, document.allowsCopying else {
            throw AssistantError.api("Choose an unlocked PDF that allows copying text.")
        }
        var text = ""
        let count = min(document.pageCount, 100)
        for index in 0..<count {
            try Task.checkCancellation()
            guard let content = document.page(at: index)?.string, !content.isEmpty else { continue }
            if !text.isEmpty { text += "\n\n" }
            let room = max(0, excerptLimit - text.utf8.count)
            text += AppleTextBudget.prefix(content, bytes: room)
            if content.utf8.count > room { return (text, true) }
        }
        return (text, count < document.pageCount)
    }

    @MainActor static func savePDF(_ text: String) async throws -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Dot response.pdf"
        panel.allowedContentTypes = [.pdf]
        guard let url = try await choose(panel) else { return false }
        try await writePDF(text, to: url)
        return true
    }

    private static func writePDF(_ text: String, to url: URL) async throws {
        try Task.checkCancellation()
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf" else {
            throw AssistantError.api("Choose a PDF destination.")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try pdfData(text)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    /// Preserve the visible response as selectable text. No HTML, remote
    /// resources, links or active PDF content are evaluated during export.
    static func pdfData(_ text: String) throws -> Data {
        guard text.utf8.count <= 256 * 1_024, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AssistantError.api("Choose a nonempty response up to 256 KB.")
        }
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let body = CGPath(rect: page.insetBy(dx: 48, dy: 64), transform: nil)
        let failure = AssistantError.api("Couldn’t create the PDF. Try a shorter response.")
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw failure }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        let content = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style])
        let typesetter = CTFramesetterCreateWithAttributedString(content)
        var offset = 0
        var number = 1
        while offset < content.length {
            try Task.checkCancellation()
            let frame = CTFramesetterCreateFrame(typesetter, CFRange(location: offset, length: 0), body, nil)
            let consumed = CTFrameGetVisibleStringRange(frame).length
            guard consumed > 0, number <= 100 else { throw failure }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            let footer = NSAttributedString(string: "TACTIX Meridian  ·  Dot     /     \(number)", attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor(white: 0.4, alpha: 1)
            ])
            context.textPosition = CGPoint(x: 48, y: 32)
            CTLineDraw(CTLineCreateWithAttributedString(footer), context)
            context.endPDFPage()
            offset += consumed
            number += 1
        }
        context.closePDF()
        return data as Data
    }
}
