import Foundation

/// Files/Photos grant temporary access; read at most the validated avatar byte limit.
enum PhoneAvatarImport {
    static func readFile(at url: URL, maximumBytes: Int = ProfileAvatarLimits().maximumBytes) throws -> Data {
        guard url.isFileURL else { throw ProfileAvatarError.fileAccess }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw ProfileAvatarError.fileAccess }
            guard let size = values.fileSize, size >= 0, size <= maximumBytes else { throw ProfileAvatarError.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
            guard data.count <= maximumBytes else { throw ProfileAvatarError.tooLarge }
            return data
        } catch let error as ProfileAvatarError { throw error }
        catch { throw ProfileAvatarError.fileAccess }
    }
}

enum PhoneAvatarPlaybackPolicy {
    static func shouldPlay(frameCount: Int, reduceMotion: Bool, playAnimatedImages: Bool, visible: Bool) -> Bool {
        frameCount > 1 && !reduceMotion && playAnimatedImages && visible
    }
}
