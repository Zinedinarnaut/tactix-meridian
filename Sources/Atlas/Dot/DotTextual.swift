import Darwin
import SwiftUI

/// Keep the macOS 15-only package outside the launch-time link graph. A
/// missing or incompatible renderer leaves the existing Markdown view intact.
@MainActor
enum DotTextual {
    private static let selector = NSSelectorFromString("render:")
    private static let renderer: NSObject? = {
        guard #available(macOS 15, *),
              let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("libAtlasTextual.dylib"),
              dlopen(url.path, RTLD_LOCAL | RTLD_NOW) != nil,
              let type = NSClassFromString("AtlasTextualRenderer") as? NSObject.Type else { return nil }
        let renderer = type.init()
        return renderer.responds(to: selector) ? renderer : nil
    }()

    static var available: Bool { renderer != nil }

    static func render(_ content: AttributedString) -> AnyView? {
        renderer?.perform(selector, with: content as AnyObject)?.takeUnretainedValue() as? AnyView
    }
}
