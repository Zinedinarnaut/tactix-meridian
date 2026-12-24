import AppKit
import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Ask Atlas compact layout", .serialized)
struct ResearchLayoutTests {
    @Test func citedSourcesKeepTheirNumbersAndExactDestinations() throws {
        let first = try #require(URL(string: "https://github.com/apple/swift"))
        let third = try #require(URL(string: "https://github.com/swiftlang/swift?ref=private#readme"))
        let sources = [
            ResearchSource(title: "apple/swift", url: first),
            ResearchSource(title: "Unsafe", url: URL(fileURLWithPath: "/tmp/atlas")),
            ResearchSource(title: "swiftlang/swift", url: third),
            ResearchSource(title: "Missing title", url: first)
        ]
        let previews = AtlasSourcePreview.ordered(sources, citedNumbers: [3, .min, 2, 3, .max, 0, 1])
        #expect(previews.map(\.number) == [3, 1, 4])
        #expect(previews.map(\.url) == [third, first, first])
        #expect(previews.first?.host == "github.com")
        #expect(previews.first?.title == "swiftlang/swift")
        #expect(previews.first?.path == "/swiftlang/swift")
        #expect(AtlasSourcePreview.ordered(sources, citedNumbers: []).map(\.number) == [1, 3, 4])
    }

    @Test func titlesAndDisplayPathsExcludeControlCharactersAndURLParameters() throws {
        let url = try #require(URL(string: "https://www.example.org/wiki/Swift_language?ref=private#topic"))
        let plain = try #require(AtlasSourcePreview(.init(title: "<em>Swift</em>\n\u{202e}Language", url: url), number: 1))
        #expect(plain.host == "example.org")
        #expect(plain.path == "/wiki/Swift_language")
        #expect(plain.title == "Swift Language")
        for raw in ["", "example.org", url.absoluteString] {
            let fallback = try #require(AtlasSourcePreview(.init(title: raw, url: url), number: 1))
            #expect(fallback.title == "Swift language")
            #expect(fallback.url == url)
        }
    }

    @Test func previewsFitACompactColumnAndShareARowInWideChat() throws {
        _ = NSApplication.shared
        let receipt = ResearchReceipt(tool: .web, sources: try ["atlas", "rust", "swift"].map { name in
            let url = try #require(URL(string: "https://github.com/example/\(name)"))
            return ResearchSource(title: name + String(repeating: " sample title", count: 12), url: url)
        }, swarm: false)
        var heights: [CGFloat] = []
        for width in [CGFloat(220), 620] {
            let content = AtlasResearchSources(receipt: receipt, citedNumbers: [3, 1]) { _ in
                Issue.record("Rendering a source preview must never follow a link")
            }.frame(width: width)
            let host = NSHostingView(rootView: content)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width == width)
            heights.append(host.fittingSize.height)
        }
        #expect(heights[0] > heights[1])
    }

    @Test func narrowSidebarToolsFitInBothAppearances() async throws {
        _ = NSApplication.shared
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "research-layout-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: temp) }
        let store = AssistantStore(defaults: defaults, vault: EncryptedVault(directory: temp, keyStore: MemoryVaultKeyStore()))
        try await store.connectGroq("gsk_" + UUID().uuidString) { _ in }
        store.chooseEffort(.high)
        let receipt = ResearchReceipt(tool: .web, sources: [
            .init(title: "Swift Programming Language", url: URL(string: "https://www.swift.org/")!),
            .init(title: "Swift on GitHub", url: URL(string: "https://github.com/swiftlang/swift")!),
            .init(title: "Swift Documentation", url: URL(string: "https://docs.swift.org/")!)
        ], swarm: true, specialistsCompleted: 2)
        for scheme in [ColorScheme.light, .dark] {
            let content = VStack(alignment: .leading, spacing: 14) {
                AtlasResearchSources(receipt: receipt) { _ in }
                Divider()
                AtlasResearchControls(assistant: store, options: .constant(.init())) {}
                Divider()
                AtlasResearchControls(assistant: store, options: .constant(.init(tool: .web, swarm: true))) {}
                Divider()
                AtlasResearchControls(assistant: store, options: .constant(.init(tool: .github, keywords: "swiftlang/swift"))) {}
                Divider()
                AtlasResearchControls(assistant: store, options: .constant(.init(tool: .wikipedia, swarm: true))) {}
                Divider()
                AtlasResearchControls(assistant: store, options: .constant(.init(tool: .calculator))) {}
            }.frame(width: 300, alignment: .leading).padding(15)
                .background(scheme == .dark ? Color(white: 0.115) : .white)
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: content)
            host.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width == 330)
            #expect(host.fittingSize.height > 330 && host.fittingSize.height < 920)
            if let path = ProcessInfo.processInfo.environment["ATLAS_RESEARCH_LAYOUT_PREVIEW"] {
                let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                defer { window.close() }
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(scheme == .light ? "tools-light.png" : "tools-dark.png"))
            }
        }
        if let path = ProcessInfo.processInfo.environment["ATLAS_RESEARCH_LAYOUT_PREVIEW"] {
            let vault = EncryptedVault(directory: temp.appendingPathComponent("browser"), keyStore: MemoryVaultKeyStore())
            let browser = BrowserStore(restoreSession: false, library: LibraryStore(directory: temp, vault: vault), resourceDefaults: defaults)
            defer { browser.closeWindow() }
            store.messages = [
                .init(role: .user, content: "What is Swift?"),
                .init(role: .assistant, content: "Swift is a programming language [1] maintained as an open source project【2】.", research: receipt)
            ]
            let view = HStack(spacing: 0) {
                NewTabView(store: browser).frame(width: 820)
                Divider()
                AssistantPanel(store: browser, assistant: store).frame(width: 330)
            }.frame(height: 730).environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame.size = host.fittingSize
            let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("composer.png"))
        }
    }
}
