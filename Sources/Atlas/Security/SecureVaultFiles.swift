import Foundation
import Darwin

protocol VaultFileAccess {
    func exists(_ url: URL) -> Bool
    func prepareDirectory(_ url: URL) throws
    func read(_ url: URL) throws -> Data
    func writeAtomically(_ data: Data, to url: URL) throws
    func remove(_ url: URL) throws
    func hasEncryptedRecords(in directory: URL) throws -> Bool
}

struct SecureVaultFiles: VaultFileAccess {
    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    func prepareDirectory(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue, !(try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? false) else { throw VaultError.fileAccess }
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)])
        }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: url.path)
    }
    func read(_ url: URL) throws -> Data {
        guard !(try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? false) else { throw VaultError.fileAccess }
        return try Data(contentsOf: url)
    }
    func hasEncryptedRecords(in directory: URL) throws -> Bool {
        guard exists(directory) else { return false }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .contains { $0.pathExtension == "ctvault" }
    }
    func remove(_ url: URL) throws { try FileManager.default.removeItem(at: url) }

    func writeAtomically(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".pending-" + UUID().uuidString)
        let descriptor = temporary.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)) }
        guard descriptor >= 0 else { throw VaultError.fileAccess }
        var descriptorOpen = true
        defer {
            if descriptorOpen { Darwin.close(descriptor) }
            temporary.path.withCString { _ = Darwin.unlink($0) }
        }
        try data.withUnsafeBytes { buffer in
            guard var address = buffer.baseAddress else { return }
            var remaining = buffer.count
            while remaining > 0 {
                let count = Darwin.write(descriptor, address, remaining)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw VaultError.fileAccess }
                remaining -= count
                address = address.advanced(by: count)
            }
        }
        guard Darwin.fsync(descriptor) == 0, Darwin.fchmod(descriptor, mode_t(0o600)) == 0 else { throw VaultError.fileAccess }
        guard Darwin.close(descriptor) == 0 else { descriptorOpen = false; throw VaultError.fileAccess }
        descriptorOpen = false
        guard try Data(contentsOf: temporary) == data else { throw VaultError.verificationFailed }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temporary.path)
        #endif
        let result = temporary.path.withCString { source in url.path.withCString { destination in Darwin.rename(source, destination) } }
        guard result == 0 else { throw VaultError.fileAccess }
        // Persist the directory entry when the filesystem supports directory fsync.
        let parent = url.deletingLastPathComponent().path.withCString { Darwin.open($0, O_RDONLY) }
        if parent >= 0 { _ = Darwin.fsync(parent); Darwin.close(parent) }
    }
}
