import Foundation
#if ATLAS_RUST_DOT
import AtlasDotCore
#endif

/// The Rust core borrows normalized terms and timing metadata only. Provider
/// credentials and user-facing text stay with the host. Plain SwiftPM builds
/// without the linked archive keep the same policy as a reference path.
enum DotPolicy {
    static func next(in jobs: [DotJob]) -> Int? {
        guard jobs.count <= 32 else { return nil }
        let times = jobs.map { $0.paused ? Double.infinity : $0.nextRun.timeIntervalSinceReferenceDate }
        #if ATLAS_RUST_DOT
        let index = times.withUnsafeBufferPointer { atlas_dot_next_job($0.baseAddress, $0.count) }
        return jobs.indices.contains(index) ? index : nil
        #else
        return times.indices.filter { times[$0].isFinite }.min { times[$0] < times[$1] }
        #endif
    }

    private enum Claim: UInt8 { case deny = 0, pause, advance, keep }

    /// The caller must persist this mutation before dispatching any task.
    static func claim(_ job: inout DotJob, at date: Date, provider: AssistantProvider,
                      credentialID: UUID?, calendar: Calendar = .current) -> Bool {
        let local = job.reminder || job.options.tool == .calculator
        let sameKey = credentialID != nil && job.credentialID == credentialID
        let now = date.timeIntervalSinceReferenceDate
        let due = job.nextRun.timeIntervalSinceReferenceDate
        #if ATLAS_RUST_DOT
        let value = atlas_dot_claim(now, due, job.cadence == .once, local, job.provider == provider,
                                    job.provider == .groq, sameKey)
        let action = Claim(rawValue: value) ?? .deny
        #else
        let action: Claim
        if !now.isFinite || !due.isFinite || (!local && (job.provider != provider || (job.provider == .groq && !sameKey))) {
            action = .deny
        } else if job.cadence == .once { action = .pause }
        else { action = due <= now ? .advance : .keep }
        #endif

        guard action != .deny else {
            job.paused = true
            job.lastError = "Model or key changed. Restore the original model or create a new task."
            return false
        }
        job.lastRun = date
        job.lastError = nil
        if action == .pause {
            job.paused = true
        } else if action == .advance {
            guard let next = job.cadence.next(after: date, anchor: job.anchor, calendar: calendar), next > date else {
                job.paused = true
                job.lastError = "Couldn’t determine the next run. Check your calendar."
                return false
            }
            job.nextRun = next
        }
        return true
    }

    private static let noise: Set<String> = [
        "the", "and", "what", "how", "with", "are", "you", "for", "that", "this", "about",
        "can", "have", "would", "could", "should", "from", "does", "please", "which", "when",
        "like", "want", "tell", "your", "some", "there", "they", "was", "were", "why", "just"
    ]

    static func terms(_ text: String) -> [String] {
        var words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count >= 3 }.map(String.init).filter { !noise.contains($0) }
        // "Which computer?" can refer to "I use an M4 Mac" even while
        // the embedding model is cold.
        if words.contains(where: { ["mac", "macbook", "imac", "laptop", "desktop"].contains($0) }) {
            words.append("computer")
        }
        return words
    }

    /// Keep Swift's existing Unicode grapheme boundaries and canonical
    /// equivalence. Tokenizing before joining also prevents row injection.
    static func relevant(_ memories: [String], to question: String, ranked: [String]? = nil) -> [String] {
        let notes = memories.filter(DotMemoryLearning.isSafe)
        guard !notes.isEmpty, notes.count <= 50 else { return [] }
        if let ranked {
            return prioritizingTopic(question, in: notes, selected: Array(ranked.filter(notes.contains).prefix(3)))
        }
        #if ATLAS_RUST_DOT
        var rows = ([question] + notes).map { terms($0).joined(separator: " ") }
            .joined(separator: "\n").precomposedStringWithCanonicalMapping
        var indices = [Int](repeating: -1, count: 3)
        let count = rows.withUTF8 { input in
            indices.withUnsafeMutableBufferPointer { output in
                atlas_dot_rank_notes(input.baseAddress, input.count, output.baseAddress)
            }
        }
        guard (0...3).contains(count), indices.prefix(count).allSatisfy(notes.indices.contains) else { return [] }
        let lexical = indices.prefix(count).map { notes[$0] }
        #else
        let query = Set(terms(question))
        let scores = notes.indices.map { (query.intersection(terms(notes[$0])).count, $0) }
        let lexical = scores.filter { $0.0 > 0 }.sorted(by: >).prefix(3).map { notes[$0.1] }
        #endif
        return prioritizingTopic(question, in: notes, selected: lexical)
    }

    private static func prioritizingTopic(_ question: String, in notes: [String], selected: [String]) -> [String] {
        // "Call me …" has no shared words with "What's my name?". Prioritize
        // an exact topic if available, retaining other ranked matches.
        let queryText = DotMemoryCommand.normalized(question)
        let topic: String?
        if queryText.contains("my name") || queryText.contains("call me") { topic = "name" }
        else if queryText.contains("where do i live") || queryText.contains("my city") || queryText.contains("where am i based") { topic = "city" }
        else if queryText.contains("my favorite color") { topic = "my favorite color" }
        else { topic = nil }
        guard let topic, let hit = notes.last(where: { DotMemoryLearning.topic(for: $0) == topic }) else { return selected }
        return [hit] + selected.filter { $0 != hit }.prefix(2)
    }
}
