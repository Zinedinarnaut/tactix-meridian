import Foundation

private final class DecorationNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct AvatarDecorationClient: Sendable {
    func download(_ entry: AvatarDecorationEntry, endpoint: CTOSAccountEndpoint, token: String) async throws -> Data {
        try entry.validate()
        guard endpoint.url.scheme?.lowercased() == "https" else { throw AvatarDecorationError.unavailable }
        let url = endpoint.url.appendingPathComponent("v1/browser/avatar-decorations").appendingPathComponent(entry.id)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("image/png", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        #if os(macOS)
        AtlasMesh.current.configure(config, for: .services)
        #endif
        config.urlCache = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: DecorationNoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw AvatarDecorationError.invalidAsset }
        if response.statusCode == 401 { throw CTOSAccountError.unauthorized }
        if response.statusCode == 429 { throw CTOSAccountError.rateLimited }
        guard response.statusCode == 200,
              response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?.lowercased() == "image/png",
              response.expectedContentLength < 0 || response.expectedContentLength == entry.byteCount else { throw AvatarDecorationError.invalidAsset }
        var data = Data(); data.reserveCapacity(entry.byteCount)
        for try await byte in stream {
            guard data.count < entry.byteCount else { throw AvatarDecorationError.invalidAsset }
            data.append(byte)
        }
        try AvatarDecorationDecoder.validate(data, entry: entry)
        return data
    }
}

extension AvatarDecorationStore {
    func connect(account: CTOSAccountStore) {
        assets.configure { [weak account] entry in
            guard let account else { throw AvatarDecorationError.unavailable }
            return try await account.withAuthenticatedSession { endpoint, token in
                try await AvatarDecorationClient().download(entry, endpoint: endpoint, token: token)
            }
        }
    }
}
