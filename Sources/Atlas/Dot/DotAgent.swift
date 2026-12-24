import Foundation

/// The reviewed task is the only user data sent to the agent. Never pass a
/// conversation, page, attachment, shell command or credential in this API.
enum DotAgentCommand: Sendable, Equatable {
    case start(String)
    case status(UUID)
    case cancel(UUID)

    static func prompt(_ message: String) -> String? {
        let parts = message.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.first?.lowercased() == "/agent" else { return nil }
        return parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    static func validationError(_ prompt: String) -> String? {
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Add a task after /agent. Try “/agent Calculate the first 30 primes and check the result.”"
        }
        guard prompt.utf8.count <= 3_000 else { return "Shorten your task to 3,000 bytes or less." }
        guard !AtlasSearchQuery.looksSensitive(prompt),
              prompt.range(of: #"(?i)ctos_[ar]_[\w-]{12,}"#, options: .regularExpression) == nil,
              !prompt.unicodeScalars.contains(where: {
                  ($0.properties.generalCategory == .control && ![9, 10, 13].contains($0.value)) || $0.properties.isBidiControl
              }) else { return "Remove credentials or hidden control characters before running this task." }
        return nil
    }

    var path: String {
        let root = "v1/browser/dot/agent"
        switch self {
        case .start: return root
        case .status(let id), .cancel(let id): return root + "/" + id.uuidString.lowercased()
        }
    }

    var method: String {
        switch self {
        case .start: "POST"
        case .status: "GET"
        case .cancel: "DELETE"
        }
    }

    func payload() throws -> Data? {
        guard case .start(let prompt) = self else { return nil }
        guard Self.validationError(prompt) == nil else { throw CTOSAccountError.http(400) }
        return try JSONEncoder().encode(["task": prompt])
    }

    func decode(_ data: Data) throws -> DotAgentResult {
        guard data.count <= 80_000,
              let result = try? JSONDecoder().decode(DotAgentResult.self, from: data),
              result.output?.utf8.count ?? 0 <= 12_000,
              result.id.uuidString != "00000000-0000-0000-0000-000000000000"
        else { throw CTOSAccountError.invalidResponse }
        switch self {
        case .start: break
        case .status(let id), .cancel(let id):
            guard id == result.id else { throw CTOSAccountError.invalidResponse }
        }
        return result
    }
}

struct DotAgentResult: Decodable, Sendable {
    enum Status: String, Decodable { case queued, running, succeeded, failed, cancelled }
    let id: UUID
    let status: Status
    var output: String?

    var message: String? {
        let result = output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch status {
        case .queued, .running: return nil
        case .cancelled: return "The agent task was cancelled."
        case .failed: return result.isEmpty ? "The agent couldn’t finish the task." : "Task failed.\n\n" + result
        case .succeeded: return result.isEmpty ? "The task finished without text output." : result
        }
    }
}

/// One owner per review. A new sign-in, profile or Cloud connection invalidates it.
struct DotAgentOwner: Equatable {
    let identity: String
    let authentication: UUID
    let connection: UUID
}

@MainActor enum DotAgentRunner {
    typealias Send = @MainActor (DotAgentCommand) async throws -> DotAgentResult

    static func run(prompt: String,
                    send: @escaping Send,
                    progress: (String) -> Void,
                    wait: () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) async -> String {
        guard !Task.isCancelled else { return "The task was discarded." }
        let submitted: DotAgentResult
        do {
            // Let an accepted POST return its ID even if the user presses Stop
            // during submission. Never replay a task to recover a lost reply.
            let submission = Task { try await send(.start(prompt)) }
            submitted = try await submission.value
        } catch {
            switch error as? CTOSAccountError {
            case .forbidden, .unauthorized: return "Sign in to a Dot Cloud account with agent access."
            case .rateLimited: return "Dot Cloud is busy. Try again in a minute."
            case .http(400): return "Dot Cloud rejected this task. Check the text and remove private information."
            case .http(404): return "This Dot Cloud server doesn’t support agent tasks."
            default: return "I couldn’t confirm submission. The task may still run. I haven’t sent it again."
            }
        }
        let deadline = ContinuousClock.now + .seconds(300)
        var current = submitted
        while true {
            if let message = current.message { return message }
            if Task.isCancelled || ContinuousClock.now >= deadline { break }
            progress(current.status == .queued ? "Waiting for a workspace…" : "Working in the temporary terminal…")
            do {
                try await wait()
                try Task.checkCancellation()
                current = try await send(.status(submitted.id))
            } catch { break }
        }
        let cancelled = Task.isCancelled
        progress("Stopping the agent…")
        // Cancellation of the polling task must not cancel the DELETE.
        let cleanup = Task { try await send(.cancel(submitted.id)) }
        guard let stopped = try? await cleanup.value, let result = stopped.message else {
            return "I lost contact with Dot Cloud and couldn’t verify that the task stopped."
        }
        if !cancelled, stopped.status == .cancelled {
            return "I stopped the agent because the task timed out or its status was unavailable."
        }
        return result
    }
}
