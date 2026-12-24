import Darwin
import Foundation

protocol HomeInvitationLoading: Sendable {
    func load() async throws -> HomeInvitation?
    func removeIfUnchanged(_ invitation: HomeInvitation) async throws
}

struct HomeInvitationLoader: HomeInvitationLoading {
    let fileURL: URL
    init(fileURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ctOS Home/DataServices/browser-invite.json")) { self.fileURL = fileURL }

    func load() async throws -> HomeInvitation? {
        let url = fileURL
        return try await Task.detached(priority: .utility) {
            guard let data = try Self.readPrivateFile(url) else { return nil }
            let invitation = try HomeAuthClient.decoder().decode(HomeInvitation.self, from: data)
            try invitation.validate()
            return invitation
        }.value
    }

    func removeIfUnchanged(_ invitation: HomeInvitation) async throws {
        let url = fileURL
        try await Task.detached(priority: .utility) {
            guard let data = try Self.readPrivateFile(url) else { return }
            let current = try HomeAuthClient.decoder().decode(HomeInvitation.self, from: data)
            guard current.inviteToken == invitation.inviteToken else { return }
            var before = stat()
            guard lstat(url.path, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG else { throw HomeAccountError.invitationUnavailable }
            // The token comparison preserves a newer invitation written by the owner.
            guard unlink(url.path) == 0 else { throw HomeAccountError.invitationUnavailable }
        }.value
    }

    private static func readPrivateFile(_ url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw HomeAccountError.invitationUnavailable
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), (info.st_mode & 0o077) == 0,
              info.st_size > 0, info.st_size <= 16_384 else { throw HomeAccountError.invitationUnavailable }
        var data = Data(); var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count >= 0 else { throw HomeAccountError.invitationUnavailable }
            if count == 0 { break }
            guard data.count + count <= 16_384 else { throw HomeAccountError.invitationUnavailable }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}
