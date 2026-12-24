import Foundation
import ImageIO

private final class DecorationFrames: NSObject {
    let image: ProfileAvatarImage
    init(_ image: ProfileAvatarImage) { self.image = image }
}
private final class DecorationStill: NSObject, @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
private struct DecorationAssetRecord: Codable { let version: Int; let id: String; let sha256: String; let data: Data }
private struct DecorationCacheIndex: Codable { var ids: [String] = [] }

/// Only the selected overlay is animated. Picker cells load small bundled stills.
@MainActor final class AvatarDecorationAssets {
    private let vault: EncryptedVault
    private let catalog: AvatarDecorationCatalog
    private let frames = NSCache<NSString, DecorationFrames>()
    private let stills = NSCache<NSString, DecorationStill>()
    private var tasks: [String: (id: UUID, task: Task<ProfileAvatarImage, Error>)] = [:]
    private var loader: (@Sendable (AvatarDecorationEntry) async throws -> Data)?
    init(vault: EncryptedVault, catalog: AvatarDecorationCatalog) {
        self.vault = vault; self.catalog = catalog
        frames.totalCostLimit = 48 * 1_024 * 1_024; frames.countLimit = 3
        stills.totalCostLimit = 8 * 1_024 * 1_024; stills.countLimit = 128
    }
    func configure(loader: @escaping @Sendable (AvatarDecorationEntry) async throws -> Data) { self.loader = loader }
    func preview(for entry: AvatarDecorationEntry) async -> CGImage? {
        if let image = stills.object(forKey: entry.id as NSString) { return image.image }
        guard let url = catalog.previewURL(for: entry) else { return nil }
        let value = await Task.detached(priority: .utility) { () -> DecorationStill? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 128, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
            return DecorationStill(image)
        }.value
        guard let value else { return nil }
        stills.setObject(value, forKey: entry.id as NSString, cost: value.image.bytesPerRow * value.image.height)
        return value.image
    }
    func animation(for entry: AvatarDecorationEntry) async throws -> ProfileAvatarImage {
        if let value = frames.object(forKey: entry.id as NSString) { return value.image }
        if let pending = tasks[entry.id] { return try await pending.task.value }
        if tasks.count >= 2, let old = tasks.first {
            old.value.task.cancel(); tasks.removeValue(forKey: old.key)
        }
        let taskID = UUID()
        let loader = loader
        let task = Task { @MainActor [self] in
            let key = "decoration-asset-" + entry.sha256
            let bytes: Data
            if let record = try vault.read(DecorationAssetRecord.self, key: key) {
                guard record.version == 1, record.id == entry.id, record.sha256 == entry.sha256 else { throw AvatarDecorationError.invalidAsset }
                bytes = record.data
            } else {
                guard let loader else { throw AvatarDecorationError.unavailable }
                let downloaded = try await loader(entry)
                try AvatarDecorationDecoder.validate(downloaded, entry: entry)
                // Read the index first: an unreadable record must never be replaced by an empty cache.
                var index = try vault.read(DecorationCacheIndex.self, key: "decoration-cache-index-v1") ?? .init()
                guard index.ids.count <= 6, index.ids.allSatisfy({ $0.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }) else { throw AvatarDecorationError.invalidAsset }
                try vault.write(DecorationAssetRecord(version: 1, id: entry.id, sha256: entry.sha256, data: downloaded), key: key)
                index.ids.removeAll { $0 == entry.sha256 }; index.ids.append(entry.sha256)
                while index.ids.count > 3 { try vault.remove(key: "decoration-asset-" + index.ids.removeFirst()) }
                try vault.write(index, key: "decoration-cache-index-v1")
                bytes = downloaded
            }
            let image = try await Task.detached(priority: .utility) { try AvatarDecorationDecoder.decode(bytes, entry: entry) }.value
            frames.setObject(DecorationFrames(image), forKey: entry.id as NSString,
                cost: image.frames.reduce(image.data.count) { $0 + $1.bytesPerRow * $1.height })
            return image
        }
        tasks[entry.id] = (taskID, task)
        defer { if tasks[entry.id]?.id == taskID { tasks.removeValue(forKey: entry.id) } }
        return try await task.value
    }
}
