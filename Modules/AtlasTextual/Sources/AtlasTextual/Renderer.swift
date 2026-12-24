import Foundation
import SwiftUI
import Textual

/// Atlas already parsed this value off the UI thread and checked links and
/// attachments. Never ask Textual to reparse model-supplied markup.
private struct Prepared: MarkupParser {
    let content: AttributedString
    func attributedString(for input: String) throws -> AttributedString { content }
}

@MainActor @objc(AtlasTextualRenderer)
public final class Renderer: NSObject {
    @objc public func render(_ input: Any) -> Any? {
        guard let content = input as? AttributedString else { return nil }
        return AnyView(
            StructuredText(String(content.characters), parser: Prepared(content: content))
                .textual.textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        )
    }
}
