import Testing
@testable import Atlas

/// Shared fixtures for the Rust-backed Mac build and plain SwiftPM.
@Suite("Dot cloud response stream")
struct DotCloudStreamTests {
    @Test func onlyVisibleDeltaBytesCrossTheBoundary() throws {
        var stream = GroqChatStream()
        try stream.accept(": heartbeat")
        try stream.accept(#"data: {"choices":[{"delta":{"content":null,"reasoning":"hidden"}}]}"#)
        try stream.accept(#"data: {"choices":[{"delta":{"content":"a\u0000b\n"}}]}"#)
        let first = stream.content
        try stream.accept(#"data: {"choices":[{"delta":{"content":"世界 \ud83c\udf0f"},"finish_reason":"stop"}]}"#)
        let endedEarly = stream.done
        #expect(!endedEarly)
        #expect(throws: AssistantError.self) { try stream.finish() }
        try stream.accept("data:   [DONE]  ")
        try stream.accept("data: invalid trailing event")
        try stream.finish()
        let completed = stream.done
        #expect(completed)
        #expect(first == "a\0b\n")
        #expect(stream.content == "a\0b\n世界 🌏")
    }

    @Test func rejectsMultipleChoicesAndTextAfterStop() throws {
        var stream = GroqChatStream()
        #expect(throws: AssistantError.self) {
            try stream.accept(#"data: {"choices":[{"delta":{"content":"A"}},{"delta":{"content":"B"}}]}"#)
        }
        #expect(stream.content.isEmpty)
        var stopped = GroqChatStream()
        try stopped.accept(#"data: {"choices":[{"delta":{"content":"Final"},"finish_reason":"stop"}]}"#)
        #expect(throws: AssistantError.self) {
            try stopped.accept(#"data: {"choices":[{"delta":{"content":"extra"}}]}"#)
        }
        #expect(stopped.content == "Final")
    }

    @Test func capsBothEventAndAccumulatedUTF8WithoutPartialWrites() throws {
        let half = String(repeating: "🌏", count: 8_192)
        func event(_ text: String) -> String { #"data: {"choices":[{"delta":{"content":"\#(text)"}}]}"# }
        var stream = GroqChatStream()
        try stream.accept(event(half))
        try stream.accept(event(half))
        #expect(stream.content.utf8.count == 65_536)
        #expect(throws: AssistantError.self) { try stream.accept(event("x")) }
        #expect(stream.content.utf8.count == 65_536)
        var oversized = GroqChatStream()
        #expect(throws: AssistantError.self) { try oversized.accept(event(half + half)) }
        #expect(oversized.content.isEmpty)
    }

    @Test func invalidUsageFallsBackAndNeverOverwritesAValidCount() throws {
        var stream = GroqChatStream()
        try stream.accept(#"data: {"choices":[],"usage":{"total_tokens":"bad"},"x_groq":{"usage":{"total_tokens":42}}}"#)
        #expect(stream.countedTokens == 42)
        try stream.accept(#"data: {"choices":[],"usage":{"prompt_tokens":999999,"completion_tokens":2}}"#)
        try stream.accept(#"data: {"choices":[],"usage":{"total_tokens":10,"prompt_tokens":2,"prompt_tokens_details":{"cached_tokens":3}}}"#)
        #expect(stream.countedTokens == 42)
        try stream.accept(#"data: {"choices":[],"usage":{"total_tokens":0},"x_groq":{"usage":{"total_tokens":7}}}"#)
        #expect(stream.countedTokens == 0)
    }

    @Test func whitespaceOrUnexpectedFinishCannotSucceed() throws {
        for line in [
            #"data: {"choices":[{"delta":{"content":"\n \t"},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[{"delta":{"content":"partial"},"finish_reason":"tool_calls"}]}"#
        ] {
            var stream = GroqChatStream()
            try stream.accept(line)
            try stream.accept("data: [DONE]")
            #expect(throws: AssistantError.self) { try stream.finish() }
        }
    }
}

#if ATLAS_RUST_DOT && DEBUG
extension DotCloudStreamTests {
    @Test func matchesReferenceAcrossAFullReply() throws {
        var reference = SwiftChatStream()
        var migrated = GroqChatStream()
        var lines = [": heartbeat", #"data: {"choices":[{"delta":{"reasoning":"ignored"}}]}"#]
        for index in 0..<512 {
            lines.append(#"data: {"choices":[{"delta":{"content":"part \#(index) 🌏\n"}}]}"#)
        }
        lines += [
            #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"x_groq":{"usage":{"total_tokens":620}}}"#,
            #"data: {"choices":[],"usage":{"total_tokens":620,"prompt_tokens_details":{"cached_tokens":100}}}"#,
            "data: [DONE]"
        ]
        for line in lines {
            try reference.accept(line)
            try migrated.accept(line)
            #expect(migrated.byteCount == reference.byteCount)
            #expect(migrated.countedTokens == reference.countedTokens)
            #expect(migrated.done == reference.done)
        }
        try reference.finish()
        try migrated.finish()
        #expect(migrated.content == reference.content)
    }
}
#endif
