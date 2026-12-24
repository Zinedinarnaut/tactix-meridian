import AppKit
import UniformTypeIdentifiers

@MainActor
enum HomeConnectionExporter {
    static func export(_ endpoint: HomeEndpoint) async throws {
        let profile = HomeConnectionProfile(endpoint: endpoint)
        _ = try profile.phoneEndpoint()
        let panel = NSSavePanel()
        panel.title = "Connect Meridian on iPhone"
        panel.message = "This file contains your Home service's address and public certificate fingerprint. It contains no passwords or session tokens."
        panel.nameFieldStringValue = "Private Home Connection.json"
        panel.allowedContentTypes = [.json]
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
