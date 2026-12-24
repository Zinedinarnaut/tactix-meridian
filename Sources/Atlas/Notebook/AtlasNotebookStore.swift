import Foundation
import Observation

/// Only text and bounded, explicit style spans are serialized. No RTF delegates,
/// file URLs, external attachments or executable pasteboard objects are loaded.
struct NotebookText: Codable, Equatable {
    struct Run: Codable, Equatable {
        var range: NSRange
        var styles: Set<NotebookStyle>
    }

    var text = ""
    var runs: [Run] = []

    var valid: Bool {
        let count = text.utf16.count
        var end = 0
        for run in runs {
            guard run.range.location >= end, run.range.location < count,
                  run.range.length > 0, run.range.length <= count - run.range.location else { return false }
            end = NSMaxRange(run.range)
        }
        return true
    }
}

enum NotebookStyle: String, Codable, CaseIterable {
    case bold, italic, underline, highlight
}

struct NotebookPage: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var body = NotebookText()
    var saved = false
    var updated = Date()
    var source: URL?
    var hasPicture = false

    var name: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let first = body.text.prefix(80).split(whereSeparator: \.isNewline).first
        return first.map(String.init) ?? "Untitled page"
    }
}

@MainActor @Observable final class AtlasNotebookStore {
    static let key = "atlas-notebook-v1"
    private struct Archive: Codable {
        var version = 1
        var revision = UUID()
        let pages: [NotebookPage]
        let selected: UUID
    }

    private struct Revision: Decodable { let revision: UUID }
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private var revision: UUID?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var newImages: [UUID: Data] = [:]
    @ObservationIgnored private var removedImages: Set<UUID> = []
    private(set) var pages: [NotebookPage] = []
    private(set) var selected: UUID?
    private(set) var hasUnsavedChanges = false
    private(set) var errorMessage: String?

    init(vault: EncryptedVault) { self.vault = vault }

    var index: Int { pages.firstIndex { $0.id == selected } ?? 0 }
    var current: NotebookPage? { pages.isEmpty ? nil : pages[index] }
    var vaultState: VaultState { vault.state }

    private static func imageKey(_ id: UUID) -> String { "notebook-image-" + id.uuidString.lowercased() }
    private static func allowed(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased()) && !(url.host ?? "").isEmpty &&
            url.user == nil && url.password == nil
    }

    func load() {
        guard pages.isEmpty else { return }
        do {
            guard !vault.state.isLocked else { throw VaultError.locked }
            if let archive = try vault.read(Archive.self, key: Self.key) {
                guard archive.version == 1 else { throw VaultError.unsupportedFormat }
                let ids = Set(archive.pages.map(\.id))
                guard ids.count == archive.pages.count, ids.contains(archive.selected),
                      archive.pages.allSatisfy({ $0.body.valid && ($0.source.map(Self.allowed) ?? true) })
                else { throw VaultError.corruptRecord }
                revision = archive.revision
                selected = archive.selected
                pages = archive.pages
            } else {
                let first = NotebookPage()
                pages = [first]
                selected = first.id
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func retry() {
        if pages.isEmpty { load() } else { flush() }
    }

    func matches(_ query: String, bookmarksOnly: Bool) -> [NotebookPage] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return pages.filter { page in
            (!bookmarksOnly || page.saved) && terms.allSatisfy {
                page.title.localizedStandardContains($0) || page.body.text.localizedStandardContains($0) ||
                page.source?.absoluteString.localizedStandardContains($0) == true
            }
        }
    }

    func select(_ id: UUID) {
        guard id != selected, pages.contains(where: { $0.id == id }) else { return }
        selected = id
        changed()
    }

    func step(_ distance: Int) {
        guard pages.indices.contains(index + distance) else { return }
        select(pages[index + distance].id)
    }

    func add() {
        guard current != nil else { return }
        let page = NotebookPage()
        pages.append(page)
        selected = page.id
        changed(immediate: true)
    }

    func toggleBookmark(_ id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        pages[i].saved.toggle()
        changed()
    }

    func updateTitle(_ title: String, for id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }), title != pages[i].title else { return }
        pages[i].title = String(title.prefix(180))
        pages[i].updated = Date()
        changed()
    }

    func edit(_ body: NotebookText, for id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }), body.valid, pages[i].body != body else { return }
        pages[i].body = body
        pages[i].updated = Date()
        changed()
    }

    /// Remove precisely the page the user confirmed, even across a window change.
    func delete(_ id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let removed = pages.remove(at: i)
        if removed.hasPicture {
            newImages[id] = nil
            removedImages.insert(id)
        }
        if pages.isEmpty { pages = [NotebookPage()] }
        if selected == id { selected = pages[min(i, pages.count - 1)].id }
        changed(immediate: true)
    }

    @discardableResult func addClip(_ clip: AtlasWebClip) -> Bool {
        load()
        guard !vault.state.isLocked, current != nil, let url = URL(string: clip.url), Self.allowed(url),
              (clip.image?.count ?? 0) <= 8 * 1024 * 1024 else { return false }
        let page = NotebookPage(title: String(clip.title.prefix(180)), body: .init(text: clip.text),
                                source: url, hasPicture: clip.image != nil)
        if let image = clip.image { newImages[page.id] = image }
        if pages.count == 1, pages[0].body.text.isEmpty, pages[0].title.isEmpty,
           pages[0].source == nil, !pages[0].saved {
            pages = [page]
        } else { pages.append(page) }
        selected = page.id
        changed(immediate: true)
        return !hasUnsavedChanges
    }

    func picture(_ id: UUID) -> Data? {
        if let data = newImages[id] { return data }
        return try? vault.read(Data.self, key: Self.imageKey(id))
    }

    private func changed(immediate: Bool = false) {
        hasUnsavedChanges = true
        if immediate { flush(); return }
        guard pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            self?.flush()
        }
    }

    /// Save a reviewed page in one commit. Leave the open editor on its current
    /// page, and never leave a pending insertion behind after a failed save.
    func appendPage(title: String, text: String) -> Bool {
        load()
        guard vault.state == .ready, current != nil, !text.isEmpty else { return false }
        let page = NotebookPage(title: String(title.prefix(180)), body: .init(text: text))
        flush(appending: page)
        return pages.last?.id == page.id
    }

    func flush() { flush(appending: nil) }

    private func flush(appending page: NotebookPage?) {
        pending?.cancel()
        pending = nil
        guard let selected, hasUnsavedChanges || page != nil || !removedImages.isEmpty else { return }
        do {
            guard !vault.state.isLocked else { throw VaultError.locked }
            guard try vault.read(Revision.self, key: Self.key)?.revision == revision else {
                errorMessage = "The saved notebook changed elsewhere. Copy any unsaved text before closing this window."
                return
            }
            if hasUnsavedChanges || page != nil {
                for (id, data) in newImages { try vault.write(data, key: Self.imageKey(id)) }
                var next = pages
                if let page { next.append(page) }
                let archive = Archive(pages: next, selected: selected)
                try vault.write(archive, key: Self.key)
                revision = archive.revision
                if page != nil { pages = next }
                newImages.removeAll()
                hasUnsavedChanges = false
            }
            // Commit page removal before deleting the backing image.
            for id in removedImages {
                try vault.remove(key: Self.imageKey(id))
                removedImages.remove(id)
            }
            errorMessage = nil
        } catch {
            errorMessage = hasUnsavedChanges || (page != nil && pages.last?.id != page?.id)
                ? "Notebook changes are unsaved. " + error.localizedDescription
                : "TACTIX Meridian couldn’t remove a deleted page’s image. Try again."
        }
    }
}
