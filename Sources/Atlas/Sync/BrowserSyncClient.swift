import Foundation

protocol BrowserSyncAPI: Sendable {
    func exchange(_ request: BrowserSyncRequest, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> BrowserSyncResponse
}
struct BrowserSyncClient: BrowserSyncAPI {
    func exchange(_ value: BrowserSyncRequest, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> BrowserSyncResponse {
        let body = try JSONEncoder().encode(value)
        guard body.count <= 262_144 else { throw BrowserSyncError.invalidResponse }
        var request = URLRequest(url: endpoint.url.appending(path: "v1/browser/sync"))
        request.httpMethod = "POST"; request.httpBody = body; request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        #if os(macOS)
        AtlasMesh.current.configure(config, for: .services)
        #endif
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 30
        let delegate = BrowserSyncTransportDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw BrowserSyncError.invalidResponse }
        if http.statusCode == 401 { throw CTOSAccountError.unauthorized }
        if http.statusCode == 429 { throw BrowserSyncError.rateLimited }
        guard http.statusCode == 200 else { throw BrowserSyncError.unavailable }
        guard http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/json") == true,
              http.expectedContentLength <= 4_194_304 else { throw BrowserSyncError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < 4_194_304 else { throw BrowserSyncError.invalidResponse }
            data.append(byte)
        }
        return try JSONDecoder().decode(BrowserSyncResponse.self, from: data)
    }
}
private final class BrowserSyncTransportDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
