import Foundation

struct ProfileMediaClient: ProfileMediaAPI {
    func fetch(_ kind: ProfileMediaKind, revision: Int64?, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> ProfileMediaRecord? {
        var request = makeRequest(kind, endpoint: endpoint, token: accessToken)
        request.httpMethod = "GET"
        if let revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-None-Match") }
        let (data, status) = try await transport(request)
        if status == 304, revision != nil { return nil }
        guard status == 200 else { throw ProfileMediaError.unavailable }
        let record = try JSONDecoder().decode(ProfileMediaRecord.self, from: data)
        try record.validate(kind: kind)
        return record
    }

    func put(_ mutation: ProfileMediaMutation, kind: ProfileMediaKind, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> ProfileMediaPutResult {
        var request = makeRequest(kind, endpoint: endpoint, token: accessToken)
        // Don't inflate slash-heavy base64 past the server's JSON body budget.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        request.httpMethod = "PUT"; request.httpBody = try encoder.encode(mutation)
        guard request.httpBody!.count <= ProfileMediaTransport.maximumBytes else { throw ProfileMediaError.invalidResponse }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, status) = try await transport(request)
        guard status == 200 || status == 409 else { throw ProfileMediaError.unavailable }
        let record = try JSONDecoder().decode(ProfileMediaRecord.self, from: data)
        try record.validate(kind: kind)
        return ProfileMediaPutResult(accepted: status == 200, record: record)
    }

    private func makeRequest(_ kind: ProfileMediaKind, endpoint: CTOSAccountEndpoint, token: String) -> URLRequest {
        var request = URLRequest(url: endpoint.url.appending(path: "v1/browser/profile-media/" + kind.rawValue))
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }
    private func transport(_ request: URLRequest) async throws -> (Data, Int) {
        let receiver = ProfileMediaTransport()
        return try await withTaskCancellationHandler {
            try await receiver.execute(request)
        } onCancel: { receiver.cancel() }
    }
}

/// Chunked collection keeps large covers bounded without millions of per-byte awaits.
/// This delegate changes no TLS trust handling and refuses all redirects.
private final class ProfileMediaTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let maximumBytes = 7_200_000
    private let lock = NSLock()
    private var session: URLSession?
    private var continuation: CheckedContinuation<(Data, Int), Error>?
    private var data = Data()
    private var status = 0
    private var cancelled = false

    func execute(_ request: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            guard !cancelled else { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            #if os(macOS)
            AtlasMesh.current.configure(config, for: .services)
            #endif
            config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
            config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 60
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.dataTask(with: request)
            lock.unlock(); task.resume()
        }
    }
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        finish(.failure(CancellationError()))
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else { completionHandler(.cancel); finish(.failure(ProfileMediaError.invalidResponse)); return }
        if response.statusCode == 401 { completionHandler(.cancel); finish(.failure(CTOSAccountError.unauthorized)); return }
        if response.statusCode == 429 { completionHandler(.cancel); finish(.failure(ProfileMediaError.rateLimited)); return }
        guard [200, 304, 409].contains(response.statusCode), response.expectedContentLength <= Int64(Self.maximumBytes),
              response.statusCode == 304 || response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/json") == true else {
            completionHandler(.cancel); finish(.failure(ProfileMediaError.unavailable)); return
        }
        lock.lock(); status = response.statusCode; lock.unlock()
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        guard continuation != nil, chunk.count <= Self.maximumBytes - data.count else {
            lock.unlock(); finish(.failure(ProfileMediaError.invalidResponse)); return
        }
        data.append(chunk); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let value = (data, status); lock.unlock()
        if let error { finish(.failure(error)) } else { finish(.success(value)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    private func finish(_ result: Result<(Data, Int), Error>) {
        lock.lock(); let continuation = self.continuation; self.continuation = nil
        let session = self.session; self.session = nil; lock.unlock()
        continuation?.resume(with: result); session?.invalidateAndCancel()
    }
}
