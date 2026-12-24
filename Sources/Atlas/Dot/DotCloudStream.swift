#if ATLAS_RUST_DOT
import Foundation
import AtlasDotCore

/// Each provider call owns a single Rust decoder. A handle cannot be copied
/// or escape to a view. Only pull a String for snapshots that will be shown.
struct GroqChatStream: ~Copyable {
    private let handle = atlas_dot_stream_new()
    private(set) var byteCount = 0
    private(set) var countedTokens: Int?
    private(set) var done = false

    deinit { atlas_dot_stream_free(handle) }

    mutating func accept(_ line: String) throws {
        var input = line
        let progress = input.withUTF8 { atlas_dot_stream_accept(handle, $0.baseAddress, $0.count) }
        byteCount = progress.visible_bytes
        countedTokens = progress.counted_tokens < 0 ? nil : Int(progress.counted_tokens)
        done = progress.done
        guard progress.accepted else { throw AssistantError.incompleteStream }
    }

    var content: String {
        guard byteCount > 0, let start = atlas_dot_stream_text(handle) else { return "" }
        // Copy before the next accept or deinit can invalidate this slice.
        return String(decoding: UnsafeBufferPointer(start: start, count: byteCount), as: UTF8.self)
    }

    func finish() throws {
        switch atlas_dot_stream_finish(handle) {
        case 0: return
        case 2: throw AssistantError.api("The model reached the reply limit. Ask for a shorter answer or one part at a time.")
        default: throw AssistantError.incompleteStream
        }
    }
}
#endif
