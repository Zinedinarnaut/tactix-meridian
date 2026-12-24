import Foundation

/// Anonymous GETs only. Construct URLs from a checked repository and numeric
/// run ID. Never follow a server-provided job or artifact URL.
enum DotWorkflowFailure {
    static func request(repository: String, runID: UInt64? = nil) throws -> URLRequest {
        guard AtlasSearchQuery.repository(try AtlasSearchQuery.validate(repository)) == repository else {
            throw AssistantError.api("Use a public repository in owner/repository format.")
        }
        let suffix = runID.map { "/\($0)/jobs?per_page=30" } ?? "?status=failure&per_page=1"
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/actions/runs\(suffix)") else {
            throw AssistantError.incompleteStream
        }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AtlasBrowser (public workflow check)", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func latest(_ data: Data) throws -> UInt64 {
        struct Runs: Decodable {
            struct Run: Decodable { let id: UInt64; let conclusion: String? }
            let workflow_runs: [Run]
        }
        guard let run = try JSONDecoder().decode(Runs.self, from: data).workflow_runs.first, run.conclusion == "failure" else {
            throw AssistantError.api("No failed public workflow was found.")
        }
        return run.id
    }

    static func report(repository: String, runID: UInt64, data: Data) throws -> AtlasSearchHit {
        struct Jobs: Decodable {
            struct Step: Decodable { let name: String; let conclusion: String? }
            struct Job: Decodable {
                let name: String
                let conclusion: String?
                let steps: [Step]?
            }
            let jobs: [Job]
        }
        let jobs = try JSONDecoder().decode(Jobs.self, from: data).jobs
        let failures = jobs.prefix(30).filter { $0.conclusion == "failure" }.map { job in
            let steps = (job.steps ?? []).filter { $0.conclusion == "failure" }.map(\.name)
            return "Failed job \(job.name) · " + (steps.isEmpty ? "No failed step listed" : steps.joined(separator: ", "))
        }
        guard !failures.isEmpty, let hit = AtlasSearchHit(title: "\(repository) · Failed run \(runID)",
                url: URL(string: "https://github.com/\(repository)/actions/runs/\(runID)"),
                excerpt: failures.joined(separator: " · "), limit: 2400) else {
            throw AssistantError.api("No failed job among the first 30 jobs. Attach a redacted log instead.")
        }
        return hit
    }
}
