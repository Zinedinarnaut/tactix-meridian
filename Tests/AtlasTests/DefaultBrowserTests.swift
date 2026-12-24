import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Default web browser")
struct DefaultBrowserTests {
    private let app = URL(fileURLWithPath: "/Applications/Atlas.app")
    private let other = URL(fileURLWithPath: "/Other/Atlas.app")

    @Test("A single macOS confirmation may handle both schemes")
    func approval() async throws {
        var selected = other
        var requests = [String]()
        let browser = DefaultBrowser(application: app, handler: { _ in selected }, request: { url, scheme in
            requests.append(scheme)
            selected = url
        })
        #expect(!browser.isDefault)
        try await browser.requestDefault()
        try await browser.requestDefault()
        #expect(browser.isDefault)
        #expect(requests == ["https"])
    }

    @Test("A split selection requests only the missing scheme")
    func splitSelection() async throws {
        var handlers = ["http": other, "https": app]
        var requests = [String]()
        let browser = DefaultBrowser(application: app, handler: { handlers[$0.scheme ?? ""] }, request: { url, scheme in
            requests.append(scheme)
            handlers[scheme] = url
        })
        #expect(!browser.isDefault)
        try await browser.requestDefault()
        #expect(requests == ["http"] && browser.isDefault)
    }

    @Test("A declined request does not trigger another prompt")
    func declined() async throws {
        var requests = [String]()
        let browser = DefaultBrowser(application: app, handler: { _ in nil }, request: { _, scheme in
            requests.append(scheme)
        })
        try await browser.requestDefault()
        #expect(requests == ["https"])
        #expect(!browser.isDefault)
    }
}
