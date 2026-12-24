import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Whiteboard storage")
struct BoardLibraryTests {
    private func makeVault() -> EncryptedVault {
        EncryptedVault(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("test-boards-" + UUID().uuidString), keyStore: MemoryVaultKeyStore())
    }

    private func sample(_ index: Int = 0) -> BoardItem {
        BoardItem(kind: .rectangle, rect: CGRect(x: 10, y: 20, width: 90, height: 40), text: "Shape \(index)")
    }

    @Test func libraryManagementAutosaveAndProfileIsolation() async throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault)
        library.load()
        let original = try #require(library.current)
        #expect(original.title == "Untitled board")
        library.rename("  Daily private plans  ")
        let shape = sample()
        library.commit([shape])
        #expect(library.hasUnsavedChanges)
        for _ in 0..<60 where library.hasUnsavedChanges {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!library.hasUnsavedChanges)
        let copy = BoardLibrary(vault: vault)
        copy.load()
        #expect(copy.current?.items == [shape])
        #expect(copy.current?.title == "Daily private plans")
        let bytes = try Data(contentsOf: vault.recordURL(for: BoardLibrary.key))
        #expect(bytes.range(of: Data("Daily private plans".utf8)) == nil)
        #expect(bytes.range(of: Data(shape.text.utf8)) == nil)
        let otherProfile = BoardLibrary(vault: vault.scopedProfile(UUID()))
        otherProfile.load()
        #expect(otherProfile.current?.items.isEmpty == true)
        otherProfile.rename("Other profile board")
        library.duplicate()
        #expect(library.current?.items == [shape])
        #expect(library.current?.id != original.id)
        library.create(title: "Another", items: [])
        #expect(library.boards.count == 3)
        library.select(original.id)
        let restored = BoardLibrary(vault: vault)
        restored.load()
        #expect(restored.current?.id == original.id)
        #expect(restored.boards == library.boards)
        for _ in 0..<3 { restored.delete() }
        #expect(restored.boards.count == 1)
        #expect(restored.current?.title == "Untitled board")
        #expect(restored.current?.items.isEmpty == true)
        #expect(restored.errorMessage == nil)
    }

    @Test func undoBranchesArePerBoardAndBounded() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault)
        library.load()
        let first = try #require(library.current?.id)
        let one = sample(1), two = sample(2)
        library.commit([one])
        library.commit([one])
        library.undo()
        #expect(library.current?.items == [])
        #expect(!library.canUndo && library.canRedo)
        library.create(title: "Other")
        #expect(!library.canUndo && !library.canRedo)
        library.commit([two])
        library.select(first)
        library.redo()
        #expect(library.current?.items == [one])
        library.undo()
        library.commit([two])
        #expect(!library.canRedo)
        for index in 1...80 { library.commit([sample(index)]) }
        for _ in 1...80 { library.undo() }
        #expect(!library.canUndo)
        #expect(library.current?.items.first?.text == "Shape 20")
        library.flush()
        #expect(!library.hasUnsavedChanges)
    }

    @Test func continuousTextEditsSaveWithoutSplittingUndoHistory() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault)
        library.load()
        let first = try #require(library.current?.id)
        let session = UUID()
        let original = sample()
        var text = original
        library.commit([original])
        text.text = "H"
        library.commit([text], editSession: session)
        library.flush()
        let reopened = BoardLibrary(vault: vault)
        reopened.load()
        #expect(reopened.current?.items == [text])
        text.text = "Hello"
        library.commit([text], editSession: session)
        library.undo()
        #expect(library.current?.items == [original])
        library.redo()
        #expect(library.current?.items == [text])
        var next = text
        next.text = "Hello there"
        library.commit([next], editSession: session)
        library.undo()
        #expect(library.current?.items == [text])
        library.commit([next], editSession: session)
        library.create(title: "Break the edit")
        library.select(first)
        library.commit([original], editSession: session)
        library.undo()
        #expect(library.current?.items == [next])
        library.commit([text], editSession: session)
        library.commit([next], editSession: session)
        library.undo()
        #expect(library.current?.items == [text])
        library.flush()
    }

    @Test func imagesAreEncryptedSharedAndRetiredOnlyWhenUnused() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault)
        library.load()
        let payload = Data("Synthetic image bytes 703".utf8)
        let image = BoardItem(kind: .image, rect: .zero, image: payload)
        library.commit([image])
        library.flush()
        let files = try FileManager.default.contentsOfDirectory(at: vault.directory, includingPropertiesForKeys: nil)
        let url = try #require(files.first { $0.lastPathComponent.hasPrefix("whiteboard-image-") })
        let encrypted = try Data(contentsOf: url)
        #expect(encrypted.range(of: payload) == nil)
        library.duplicate()
        library.commit([image, sample()])
        library.flush()
        #expect(try Data(contentsOf: url) == encrypted)
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.directory.path).count == 2)
        let restored = BoardLibrary(vault: vault)
        restored.load()
        #expect(restored.boards.count == 2)
        #expect(restored.boards.allSatisfy { $0.items.first?.image == payload })
        restored.delete()
        #expect(try Data(contentsOf: url) == encrypted)
        restored.commit([])
        restored.flush()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        restored.undo()
        restored.flush()
        let reopened = BoardLibrary(vault: vault)
        reopened.load()
        #expect(reopened.current?.items == [image])
    }

    @Test func lockedVaultAndDamagedDataCannotBeReplaced() async throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault)
        library.load()
        library.rename("Keep me")
        let url = try vault.recordURL(for: BoardLibrary.key)
        let original = try Data(contentsOf: url)
        let other = EncryptedVault(directory: vault.directory, keyStore: MemoryVaultKeyStore(locked: true))
        let locked = BoardLibrary(vault: other)
        locked.load()
        locked.create(title: "Lost")
        #expect(locked.current == nil)
        #expect(locked.errorMessage != nil)
        #expect(try Data(contentsOf: url) == original)
        let damaged = Data(original.dropLast(4))
        try damaged.write(to: url, options: .atomic)
        let corrupted = BoardLibrary(vault: vault)
        corrupted.load()
        corrupted.commit([sample()])
        corrupted.flush()
        #expect(corrupted.current == nil)
        #expect(corrupted.errorMessage != nil)
        #expect(try Data(contentsOf: url) == damaged)

        let pending = sample(3)
        library.commit([pending])
        library.flush()
        #expect(library.errorMessage != nil)
        #expect(library.hasUnsavedChanges)
        #expect(try Data(contentsOf: url) == damaged)
        try original.write(to: url, options: .atomic)
        try await vault.unlock()
        library.retry()
        #expect(library.errorMessage == nil)
        #expect(!library.hasUnsavedChanges)
        let restored = BoardLibrary(vault: vault)
        restored.load()
        #expect(restored.current?.items == [pending])
    }

    @Test func staleSnapshotCannotOverwriteNewerBoards() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let editor = BoardLibrary(vault: vault)
        editor.load()
        editor.rename("Original")
        let stale = BoardLibrary(vault: vault)
        stale.load()
        editor.rename("Revised")
        stale.rename("Conflicting")
        #expect(stale.hasUnsavedChanges && stale.errorMessage != nil)
        let fresh = BoardLibrary(vault: vault)
        fresh.load()
        #expect(fresh.current?.title == "Revised")
    }
}
