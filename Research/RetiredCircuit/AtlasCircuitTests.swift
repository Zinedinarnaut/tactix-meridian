import AppKit
import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Atlas Circuit", .serialized)
struct AtlasCircuitTests {
    @Test func controllerResponse() throws {
        let sample = #"{"generation":1,"running":{"gateway":true,"entry":true,"middle":true,"exit":true},"result":{"status":"passed","elapsedMs":12.3,"originHits":1}}"#
        let state = try AtlasCircuitSnapshot.parse(Data(sample.utf8))
        #expect(state.running.count == 4)
        #expect(state.result?.status == "passed")
        for (key, value) in [("entry", "unknown"), ("passed", "blocked"), ("passed", "other"),
                             ("12.3", "-1"), (#""generation":1"#, #""generation":0"#)] {
            let invalid = Data(sample.replacingOccurrences(of: key, with: value).utf8)
            #expect(throws: (any Error).self) { try AtlasCircuitSnapshot.parse(invalid) }
        }
    }

    private func finish(_ model: AtlasCircuitModel) async throws {
        let deadline = ContinuousClock.now + .seconds(16)
        while model.isBusy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(!model.isBusy)
    }

    @Test func missingHelperAndCancelledReply() async throws {
        let model = AtlasCircuitModel(helper: URL(fileURLWithPath: "/nonexistent/AtlasCircuit"))
        model.start()
        try await finish(model)
        #expect(model.errorMessage != nil && model.snapshot == nil)
        model.start()
        model.stop()
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.errorMessage == nil && model.snapshot == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CIRCUIT_BIN"] != nil))
    func localRoundTrip() async throws {
        let helper = try #require(ProcessInfo.processInfo.environment["ATLAS_CIRCUIT_BIN"])
        let model = AtlasCircuitModel(helper: URL(fileURLWithPath: helper))
        defer { model.stop() }
        try render(model, "idle", .light)
        model.start()
        try await finish(model)
        let first = try #require(model.snapshot)
        #expect(first.running.values.allSatisfy { $0 })
        model.refresh()
        model.probe()
        try await finish(model)
        #expect(model.snapshot?.result?.status == "passed")
        try render(model, "delivered", .dark)
        model.pause()
        try await finish(model)
        #expect(model.snapshot?.running["middle"] == false)
        #expect(model.snapshot?.result == nil)
        model.probe()
        try await finish(model)
        #expect(model.snapshot?.result?.status == "blocked")
        #expect(model.snapshot?.result?.originHits == 0)
        try render(model, "blocked", .light)
        model.rebuild()
        try await finish(model)
        #expect(model.snapshot?.generation == first.generation + 1)
        #expect(model.snapshot?.result == nil)
        model.probe()
        try await finish(model)
        #expect(model.snapshot?.result?.status == "passed")
        model.stop()
        #expect(model.snapshot == nil && !model.isBusy && model.errorMessage == nil)
    }

    private func render(_ model: AtlasCircuitModel, _ name: String, _ scheme: ColorScheme) throws {
        let panel = AtlasCircuitPanel(model: model, siteHost: "a-long-domain-name.for-testing.example.org")
            .environment(\.colorScheme, scheme)
        let view = NSHostingView(rootView: panel)
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        view.frame.size = view.fittingSize
        #expect(abs(view.bounds.width - 344) < 1)
        #expect((280...490).contains(view.bounds.height))
        guard let output = ProcessInfo.processInfo.environment["ATLAS_CIRCUIT_PREVIEW"] else { return }
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = try #require(bitmap.representation(using: .png, properties: [:]))
        try image.write(to: URL(fileURLWithPath: output).appendingPathComponent("circuit-\(name).png"))
    }
}
