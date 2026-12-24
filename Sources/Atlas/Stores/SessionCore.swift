#if ATLAS_RUST_DOT
import Foundation
import AtlasDotCore

/// Synchronous, so the next window or sync snapshot sees only committed tabs.
/// No keys or file paths accompany the plaintext passed to the encoder.
enum SessionCore {
    static func encode(_ value: BrowserSession) -> Data? {
        guard value.tabs.count <= 100_000 else { return nil }
        var text = [UInt8]()
        var rows = [AtlasSavedTab]()
        rows.reserveCapacity(value.tabs.count)
        text.reserveCapacity(value.tabs.count * 96)
        for tab in value.tabs {
            let url = tab.url.utf8, title = tab.title.utf8
            guard url.count + title.count <= 64 * 1024 * 1024 - text.count else { return nil }
            rows.append(AtlasSavedTab(id: tab.id.uuid, url_len: url.count, title_len: title.count,
                                      pinned: tab.isPinned ? 1 : 0))
            text.append(contentsOf: url)
            text.append(contentsOf: title)
        }
        let encoded = rows.withUnsafeBufferPointer { entries in
            text.withUnsafeBufferPointer { bytes in
                func encode(_ selection: UnsafePointer<UInt8>?) -> AtlasSessionBytes {
                    atlas_session_encode(entries.baseAddress, entries.count, bytes.baseAddress, bytes.count, selection)
                }
                guard let id = value.selection else { return encode(nil) }
                return withUnsafeBytes(of: id.uuid) { encode($0.bindMemory(to: UInt8.self).baseAddress) }
            }
        }
        guard let bytes = encoded.data else { return nil }
        defer { atlas_session_release(encoded) }
        return Data(bytes: bytes, count: encoded.len)
    }

    static func commit(directory: URL, previous: Data, next: Data) throws {
        let status: Int32 = directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { return 1 }
            return previous.withUnsafeBytes { before in
                next.withUnsafeBytes { after in
                    atlas_session_commit(UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self), strlen(path),
                                         before.bindMemory(to: UInt8.self).baseAddress, before.count,
                                         after.bindMemory(to: UInt8.self).baseAddress, after.count)
                }
            }
        }
        guard status == 0 else { throw status == 3 ? VaultError.fileAccess : VaultError.verificationFailed }
    }
}
#endif
