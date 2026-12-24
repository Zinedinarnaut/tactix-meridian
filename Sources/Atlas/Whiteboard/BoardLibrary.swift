import Foundation
import Observation

/// One local library per profile. A single authenticated record commits the
/// board contents and selection together. Large images live in separate,
/// immutable vault records so moving a shape doesn't rewrite every image.
@MainActor @Observable final class BoardLibrary {
    static let key = "whiteboards-v1"
    let mode: BoardMode
    private var storageKey: String { mode == .whiteboard ? Self.key : mode.keyPrefix + "s-v1" }
    private(set) var insertedClip: UUID?

    private struct Archive: Codable {
        var version = 1
        var revision = UUID()
        let selected: UUID
        let documents: [Document]
    }
    private struct Document: Codable {
        var board: BoardDocument
        var attachments: [UUID: UUID] = [:]
    }
    private struct Revision: Decodable { let revision: UUID }
    private struct History {
        var past: [[BoardItem]] = []
        var future: [[BoardItem]] = []

        mutating func remember(_ items: [BoardItem]) {
            past.append(items)
            future.removeAll()
            // Bound the number and aggregate size of snapshots. Array, Data
            // and the point buffers share unchanged storage between edits.
            while past.count > 60 || (past.count > 1 && past.reduce(0) { $0 + $1.count } > 30_000) {
                past.removeFirst()
            }
        }
    }

    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private var revision: UUID?
    @ObservationIgnored private var assets: [Data: UUID] = [:]
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var activeEdit: UUID?
    private var histories: [UUID: History] = [:]
    private var selected: UUID?
    private(set) var boards: [BoardDocument] = []
    private(set) var errorMessage: String?
    private(set) var hasUnsavedChanges = false

    init(vault: EncryptedVault, mode: BoardMode = .whiteboard) { self.vault = vault; self.mode = mode }

    var vaultState: VaultState { vault.state }
    var current: BoardDocument? { boards.first { $0.id == selected } }
    var canUndo: Bool { selected.flatMap { histories[$0]?.past.isEmpty } == false }
    var canRedo: Bool { selected.flatMap { histories[$0]?.future.isEmpty } == false }

    private func assetKey(_ id: UUID) -> String { mode.keyPrefix + "-image-" + id.uuidString.lowercased() }

    func load() {
        guard boards.isEmpty else {
            if hasUnsavedChanges && errorMessage != nil && vault.state == .ready { flush() }
            return
        }
        do {
            guard !vault.state.isLocked else { throw VaultError.locked }
            if let saved = try vault.read(Archive.self, key: storageKey) {
                guard saved.version == 1 else { throw VaultError.unsupportedFormat }
                let ids = Set(saved.documents.map(\.board.id))
                guard ids.count == saved.documents.count, ids.contains(saved.selected) else {
                    throw VaultError.corruptRecord
                }
                var images: [UUID: Data] = [:]
                // Resolve the entire graph before exposing a writable library.
                let loaded = try saved.documents.map { stored -> BoardDocument in
                    var board = stored.board
                    let items = Set(board.items.map(\.id))
                    guard items.count == board.items.count,
                          items.isSuperset(of: stored.attachments.keys) else { throw VaultError.corruptRecord }
                    for index in board.items.indices {
                        guard let id = stored.attachments[board.items[index].id] else { continue }
                        if images[id] == nil {
                            guard let data = try vault.read(Data.self, key: assetKey(id)) else {
                                throw VaultError.corruptRecord
                            }
                            images[id] = data
                        }
                        board.items[index].image = images[id]
                    }
                    return board
                }
                assets = Dictionary(images.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
                revision = saved.revision
                selected = saved.selected
                boards = loaded
            } else {
                let blank = BoardDocument(title: mode.untitled, items: [])
                boards = [blank]
                selected = blank.id
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func retry() {
        if boards.isEmpty { load(); return }
        // A failed cleanup leaves the edit safely committed. Retry retirement
        // with the usual manifest revision check before removing any images.
        if !hasUnsavedChanges && errorMessage != nil { hasUnsavedChanges = true }
        flush()
    }

    func create(title: String = "", items: [BoardItem] = []) {
        guard current != nil, Set(items.map(\.id)).count == items.count else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let board = BoardDocument(title: name.isEmpty ? mode.untitled : name, items: items)
        boards.insert(board, at: 0)
        selected = board.id
        changed()
    }

    func select(_ id: UUID) {
        guard id != selected, boards.contains(where: { $0.id == id }) else { return }
        selected = id
        changed()
    }

    func rename(_ title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = boards.firstIndex(where: { $0.id == selected }),
              boards[index].title != name else { return }
        boards[index].title = name
        boards[index].updated = Date()
        changed()
    }

    func duplicate() {
        guard let board = current else { return }
        create(title: board.title + " copy", items: board.items)
    }

    /// Called only after the user confirms deletion.
    func delete() {
        guard let index = boards.firstIndex(where: { $0.id == selected }) else { return }
        let removed = boards.remove(at: index)
        histories.removeValue(forKey: removed.id)
        if boards.isEmpty { boards.append(BoardDocument(title: mode.untitled, items: [])) }
        selected = boards[min(index, boards.count - 1)].id
        changed()
    }

    /// An inline editor can checkpoint each keystroke but retain one undo
    /// point for its entire editing session, even across automatic saves.
    func commit(_ proposed: [BoardItem], editSession: UUID? = nil) {
        let items = mode == .whiteboard ? proposed : BoardGraph.repaired(proposed, in: mode)
        guard let board = current, board.items != items,
              Set(items.map(\.id)).count == items.count else { return }
        if editSession == nil || editSession != activeEdit {
            histories[board.id, default: History()].remember(board.items)
            activeEdit = editSession
        } else if histories[board.id]?.past.last == items {
            // Typing and erasing back to the initial label is not an edit.
            _ = histories[board.id]?.past.popLast()
            activeEdit = nil
        }
        replace(items)
    }

    /// Fully store the snapshot locally. Opening a source is always a separate user action.
    @discardableResult func addClip(_ clip: AtlasWebClip) -> Bool {
        load()
        guard let board = current, !vaultState.isLocked, BoardGraph.webURL(clip.url) != nil else { return false }
        let size = CGSize(width: 272, height: clip.image == nil ? (clip.text.isEmpty ? 104 : 192) : (clip.text.isEmpty ? 224 : 294))
        let parent = mode == .mindMap ? board.items.first { $0.isNode && $0.parentID == nil } : nil
        let preferred = parent.map { CGPoint(x: $0.rect.maxX + 80 + size.width/2, y: $0.rect.midY) } ?? .zero
        let box = BoardGraph.freeRect(size: size, near: preferred, among: board.items)
        let card = BoardItem(kind: .clip, rect: box, color: .blue, text: clip.text, fontSize: 14,
                             image: clip.image, parentID: parent?.id, sourceURL: clip.url, sourceTitle: clip.title)
        commit(board.items + [card])
        insertedClip = card.id
        flush()
        return !hasUnsavedChanges
    }

    @discardableResult func addMindMap(title: String, branches: [String]) -> Bool {
        guard mode == .mindMap else { return false }
        load()
        guard current != nil, !vaultState.isLocked else { return false }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        let root = BoardGraph.topic(name, parent: nil, color: .blue)
        var nodes = [root]
        for branch in branches.prefix(50) {
            let label = branch.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty { nodes.append(BoardGraph.topic(label, parent: root.id, color: BoardGraph.branchColor(nodes.count - 1))) }
        }
        create(title: String(name.prefix(100)), items: BoardGraph.arranged(nodes))
        return !hasUnsavedChanges
    }

    func undo() {
        activeEdit = nil
        guard let board = current, let previous = histories[board.id]?.past.popLast() else { return }
        histories[board.id]?.future.append(board.items)
        replace(previous)
    }

    func redo() {
        activeEdit = nil
        guard let board = current, let next = histories[board.id]?.future.popLast() else { return }
        histories[board.id]?.past.append(board.items)
        replace(next)
    }

    private func replace(_ items: [BoardItem]) {
        guard let index = boards.firstIndex(where: { $0.id == selected }) else { return }
        boards[index].items = items
        boards[index].updated = Date()
        changed(coalesce: true)
    }

    private func changed(coalesce: Bool = false) {
        hasUnsavedChanges = true
        guard coalesce else { activeEdit = nil; flush(); return }
        // Coalesce consecutive drawing operations without postponing a save
        // indefinitely during continuous work. Closing a tab or quitting flushes.
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.flush()
        }
    }

    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasUnsavedChanges, let selected else { return }
        do {
            guard !vault.state.isLocked else { throw VaultError.locked }
            guard try vault.read(Revision.self, key: storageKey)?.revision == revision else {
                errorMessage = "Saved \(mode.plural) changed elsewhere. Your edits are still open. Export them before closing TACTIX Meridian."
                return
            }
            var used = Set<UUID>()
            var documents: [Document] = []
            for board in boards {
                var record = Document(board: board)
                for (index, item) in board.items.enumerated() {
                    guard let image = item.image else { continue }
                    let id: UUID
                    if let existing = assets[image] { id = existing }
                    else {
                        id = UUID()
                        try vault.write(image, key: assetKey(id))
                        assets[image] = id
                    }
                    used.insert(id)
                    record.attachments[item.id] = id
                    record.board.items[index].image = nil
                }
                documents.append(record)
            }
            let archive = Archive(selected: selected, documents: documents)
            try vault.write(archive, key: storageKey)
            revision = archive.revision
            hasUnsavedChanges = false
            errorMessage = nil
            // Retire assets only after the new manifest has passed read-back.
            for (image, id) in assets where !used.contains(id) {
                try vault.remove(key: assetKey(id))
                assets.removeValue(forKey: image)
            }
        } catch {
            errorMessage = hasUnsavedChanges
                ? "\(mode.name) edits are unsaved. " + error.localizedDescription
                : "An unused \(mode.name.lowercased()) image could not be removed. " + error.localizedDescription
        }
    }
}
