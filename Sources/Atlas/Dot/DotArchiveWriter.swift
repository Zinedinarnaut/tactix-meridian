#if ATLAS_RUST_DOT
import Foundation
import AtlasDotCore

/// Per vault, one in-flight snapshot plus the newest pending snapshot.
/// The serial queue owns the ciphertext baseline and failure state. A short
/// lock protects the pending slot. The worker never waits on the main actor.
final class DotArchiveWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Atlas.Dot.archive", qos: .userInitiated)
    private let lock = NSLock()
    private typealias Write = @Sendable (Data) throws -> Data
    private var pending: Write?
    private var expected = Data()
    private var failed = false
    @MainActor private var generation = UUID()

    /// Every queued change has either landed or reported an error on return.
    @MainActor @discardableResult func flush() -> Bool {
        queue.sync { !failed }
    }

    /// Called after a verified read, or after explicitly clearing the archive.
    @MainActor func reset(to authenticated: Data?) {
        generation = UUID()
        queue.sync {
            expected = authenticated ?? Data()
            failed = false
        }
    }

    /// A user retry may replace the same authenticated snapshot only.
    @MainActor func retry() {
        generation = UUID()
        queue.sync { failed = false }
    }

    @MainActor func discardPending() {
        lock.withLock { pending = nil }
        flush() // Finish an in-flight rename before removing the file.
    }

    @MainActor func submit<T: Encodable & Sendable>(_ snapshot: T, directory: URL,
                    cipher: EncryptedVault.RecordCipher, onFailure: @escaping @MainActor @Sendable () -> Void) {
        let shouldSchedule = lock.withLock {
            let empty = pending == nil
            pending = { prior in
                let plaintext = try JSONEncoder().encode(snapshot)
                let payload = try cipher.seal(plaintext)
                let files = SecureVaultFiles()
                try files.prepareDirectory(directory)
                try Self.commit(directory: directory, previous: prior, next: payload)
                let stored = try files.read(directory.appendingPathComponent("dot-chat.ctvault"))
                guard stored == payload, try cipher.open(stored) == plaintext else {
                    throw VaultError.verificationFailed
                }
                return payload
            }
            return empty
        }
        guard shouldSchedule else { return }
        let epoch = generation
        queue.async { [self] in
            let write = lock.withLock {
                defer { pending = nil }
                return pending
            }
            guard let write, !failed else { return }
            do { expected = try autoreleasepool { try write(expected) } }
            catch {
                // Never retry over a changed or unreadable record. Ignore an
                // obsolete failure delivered after a clear or fresh restore.
                failed = true
                Task { @MainActor [weak self] in
                    if self?.generation == epoch { onFailure() }
                }
            }
        }
    }

    private static func commit(directory: URL, previous: Data, next: Data) throws {
        let status: Int32 = directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { return 1 }
            return previous.withUnsafeBytes { before in
                next.withUnsafeBytes { after in
                    atlas_dot_commit(UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self), strlen(path),
                                     before.bindMemory(to: UInt8.self).baseAddress, before.count,
                                     after.bindMemory(to: UInt8.self).baseAddress, after.count)
                }
            }
        }
        guard status == 0 else { throw status == 3 ? VaultError.fileAccess : VaultError.verificationFailed }
    }
}
#endif
