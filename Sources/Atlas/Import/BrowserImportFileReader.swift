#if os(macOS)
import Foundation

/// Reads only NSOpenPanel-selected regular files. It never inspects a browser's
/// database, follows bookmark URLs, extracts archives or creates temporary files.
enum BrowserImportFileReader {
    static func read(_ url: URL, limits: BrowserImportLimits = .init()) throws -> Data {
        guard url.isFileURL else { throw BrowserImportError.fileAccess }
        if url.pathExtension.lowercased() == "zip" { throw BrowserImportError.archiveNeedsExpansion }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let metadata = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard metadata.isRegularFile == true else { throw BrowserImportError.fileAccess }
            guard let size = metadata.fileSize, size <= limits.maximumBytes else { throw BrowserImportError.fileTooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // Reject password/payment CSV headers before loading their rows.
            if url.pathExtension.lowercased() == "csv" {
                let header = try handle.read(upToCount: min(size, limits.maximumFieldBytes)) ?? Data()
                let text = String(decoding: header, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
                let firstLine = text.split(whereSeparator: \.isNewline).first ?? ""
                let keys = firstLine.split(separator: ",", omittingEmptySubsequences: false).map { HistoryCSVParser.headerKey(String($0)) }
                if keys.contains(where: HistoryCSVParser.sensitiveHeaders.contains) { throw BrowserImportError.sensitiveExport }
                try handle.seek(toOffset: 0)
            }
            try Task.checkCancellation()
            let data = try handle.read(upToCount: limits.maximumBytes + 1) ?? Data()
            guard data.count <= limits.maximumBytes else { throw BrowserImportError.fileTooLarge }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as BrowserImportError { throw error }
        catch { throw BrowserImportError.fileAccess }
    }
}
#endif
