import Foundation
import Testing
import AppKit
@testable import Atlas

@MainActor @Suite("Dot research browser", .serialized)
struct DotBrowserTests {
    @Test func addressesAndPublicSearchStaySeparate() throws {
        let plain = DotBrowserPolicy.destination("example.org/articles", provider: .google)
        #expect(plain?.absoluteString == "https://example.org/articles")
        let search = try #require(DotBrowserPolicy.destination("red pandas", provider: .duckDuckGo))
        #expect(search == SearchProvider.duckDuckGo.url(for: "red pandas"))
        for text in ["javascript:alert(1)", "data:text/plain,hello", "file:///private/test", "http://example.org",
                     "https://guest@example.org", "https://example.org/?token=abc", "https://localhost",
                     "https://example.local", "https://127.0.0.1", "https://[::1]", "person@example.org",
                     "sk-proj-1234567890123456", "atlas://settings", "example.com:8080"] {
            #expect(DotBrowserPolicy.destination(text, provider: .google) == nil, "Unexpected URL or search for \(text)")
        }
    }

    @Test func wheelPreservesTrackpadDistanceAndDiscreteSteps() {
        var wheel = DotBrowserWheel()
        let input = (0..<192).map { _ in wheel.consume(delta: 1, precise: true, height: 768) }
        #expect(input.filter { $0 != 0 } == [-96, -96])
        #expect(wheel.consume(delta: -12, precise: true, height: 384) == 96)
        #expect(wheel.consume(delta: -1, precise: false, height: 768) == 96)
        #expect(wheel.consume(delta: 50_000, precise: true, height: 768) == -1440)
        #expect(wheel.consume(delta: .infinity, precise: true, height: 768) == 0)
    }

    @Test func decodedFrameReturnsAnonymousStreamCredit() throws {
        let payload = try DotBrowserCommand.frameDecoded.payload()
        let fields = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: String])
        #expect(fields == ["op": "activity"])
        #expect(!DotBrowserCommand.frameDecoded.isMotion)
    }

    @Test func browserCommandsAreBoundedAndOnlyHandshakeIdentifiesSession() throws {
        let id = UUID()
        let start = try DotBrowserCommand.stream(id).payload()
        let fields = try #require(JSONSerialization.jsonObject(with: Data(start.utf8)) as? [String: String])
        #expect(fields == ["op":"stream", "session": id.uuidString.lowercased()])
        let input: [DotBrowserCommand] = [
            .takeOver, .pointer(x: 1023, y: 767, phase: .down, button: 0),
            .scroll(x: 1, y: 27, dy: -1500), .key("Return", modifiers: 0),
            .text("Hello"), .giveBack, .navigate(URL(string: "https://example.org")!), .close
        ]
        for command in input {
            let payload = try command.payload()
            let fields = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
            #expect(fields["session"] == nil)
            #expect(fields["op"] is String)
        }
        let invalid: [DotBrowserCommand] = [
            .navigate(URL(string: "https://127.0.0.1/")!),
            .pointer(x: 1024, y: 767, phase: .down, button: 1),
            .pointer(x: 12, y: -1, phase: .up, button: 0),
            .pointer(x: 0, y: 0, phase: .move, button: 4),
            .scroll(x: 0, y: 0, dy: -1501), .key("Tab", modifiers: 16),
            .key("x+y", modifiers: 0), .text(String(repeating: "🐾", count: 513))
        ]
        for command in invalid { #expect(throws: CTOSAccountError.invalidResponse) { _ = try command.payload() } }
        let point = try #require(DotBrowserInput.point(.init(x: 256, y: 192), in: .init(width: 512, height: 384)))
        #expect(point.x == 512 && point.y == 384)
        #expect(DotBrowserInput.point(.init(x: 512, y: 9), in: .init(width: 512, height: 384)) == nil)
    }

    @Test func keyboardMapping() throws {
        let command = try key("l", code: 37, flags: .command)
        #expect(DotBrowserInput.shortcut(command) == .key("l", modifiers: 8))
        let commandT = try key("T", code: 17, flags: [.command, .shift])
        #expect(DotBrowserInput.shortcut(commandT) == .key("t", modifiers: 9))
        let optionLeft = try key("", code: 123, flags: .option)
        #expect(DotBrowserInput.shortcut(optionLeft) == .key("Left", modifiers: 4))
        let delete = try key("", code: 51, flags: [])
        #expect(DotBrowserInput.shortcut(delete) == .key("BackSpace", modifiers: 0))
        let quit = try key("q", code: 12, flags: .command)
        #expect(DotBrowserInput.shortcut(quit) == nil)
    }

    private func key(_ text: String, code: UInt16, flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: text,
                         charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    @Test func sessionAndFrameValidation() throws {
        let id = UUID()
        for reply in [
            ["session": UUID().uuidString, "jpeg": try DotPiFixture.jpeg().base64EncodedString()],
            ["session": id.uuidString, "text": "unrequested text"],
            ["session": id.uuidString, "jpeg": "YWJj"],
            ["session": id.uuidString, "jpeg": try DotPiFixture.jpeg(width: 64).base64EncodedString()]
        ] {
            let data = try JSONSerialization.data(withJSONObject: reply)
            #expect(throws: CTOSAccountError.invalidResponse) { _ = try DotBrowserFrame.decode(data, session: id) }
        }
        let valid = try JSONSerialization.data(withJSONObject: ["session": id.uuidString, "jpeg": try DotPiFixture.jpeg().base64EncodedString()])
        let reply = try DotBrowserFrame.decode(valid, session: id)
        #expect(reply.image.width == 1024 && reply.image.height == 768)
        let denied = try JSONSerialization.data(withJSONObject: ["session": id.uuidString, "error": "blocked"])
        #expect(throws: DotBrowserFailure.blocked) { _ = try DotBrowserFrame.decode(denied, session: id) }
    }

    @Test func binaryJPEGMatchesJSONAndRejectsBadEnvelopes() throws {
        let id = UUID()
        let jpeg = try DotPiFixture.jpeg()
        let fields = ["session": id.uuidString, "title": "🌐 Atlas"]
        func packet(_ metadata: [String: String], _ image: Data) throws -> Data {
            let encoded = try JSONSerialization.data(withJSONObject: metadata)
            var data = Data("ATF1".utf8)
            withUnsafeBytes(of: UInt32(encoded.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(encoded)
            data.append(image)
            return data
        }
        let valid = try packet(fields, jpeg)
        let frame = try DotBrowserFrame.decodeBinary(valid, session: id)
        var json = fields
        json["jpeg"] = jpeg.base64EncodedString()
        let legacy = try DotBrowserFrame.decode(JSONSerialization.data(withJSONObject: json), session: id)
        #expect(frame.title == legacy.title && frame.session == legacy.session)
        #expect(frame.image.width == 1024 && frame.image.height == 768)
        var badSize = valid
        badSize[4] = 0xff
        let malformed: [Data] = [
            Data(), valid.dropFirst(), valid.dropLast(), badSize, valid.prefix(12),
            try packet(["session": UUID().uuidString], jpeg),
            try packet(["session": id.uuidString, "error": "busy"], jpeg),
            try packet(["session": id.uuidString, "jpeg": "YQ=="], jpeg),
            try packet(["session": id.uuidString, "title": String(repeating: "x", count: 2049)], jpeg),
            try packet(fields, DotPiFixture.jpeg(width: 64)),
            try packet(fields, Data([0xff, 0xd8, 0xff, 0xd9])),
            try packet(fields, Data(repeating: 0, count: DotBrowserFrame.limit))
        ]
        for data in malformed {
            #expect(throws: CTOSAccountError.invalidResponse) {
                _ = try DotBrowserFrame.decodeBinary(data, session: id)
            }
        }
    }
}

@MainActor final class DotPiFixture {
    @MainActor final class Socket: DotBrowserStream {
        var input: [DotBrowserCommand] = []
        var reader: CheckedContinuation<DotBrowserFrame, Error>?
        var closed = false
        var pingDelay = Duration.zero
        var pings = 0
        func send(_ input: DotBrowserCommand) async throws { self.input.append(input) }
        func receive() async throws -> DotBrowserFrame {
            guard !closed else { throw URLError(.cancelled) }
            return try await withCheckedThrowingContinuation { reader = $0 }
        }
        func ping() async throws {
            pings += 1
            if pingDelay > .zero { try await Task.sleep(for: pingDelay) }
        }
        func drop() { reader?.resume(throwing: URLError(.networkConnectionLost)); reader = nil }
        nonisolated func cancel() {
            Task { @MainActor in self.closed = true; self.drop() }
        }
    }
    var valid = true
    var busyOnce = false
    var delay = Duration.zero
    var connections: [(id: UUID, socket: Socket)] = []
    var closed: [UUID] = []
    var url = URL(string: "https://example.org/")!
    var owner = DotBrowserAccess.Owner(identity: "mock", authentication: UUID(), connection: UUID())
    var access: DotBrowserAccess {
        .init(owner: owner, current: { self.valid }, close: { self.closed.append($0) }) { id in
            try await Task.sleep(for: self.delay)
            if self.busyOnce { self.busyOnce = false; throw DotBrowserFailure.busy }
            let socket = Socket()
            self.connections.append((id, socket))
            return DotBrowserConnection(stream: socket, first: .init(session: id, image: try Self.image(), title: "Test desktop"))
        }
    }

    static func image(width: Int = 1024) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: 768, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.94, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 768))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Research preview" as NSString).draw(at: NSPoint(x: 72, y: 594),
            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 42), .foregroundColor: NSColor.black])
        ("Synthetic 1024 × 768 viewport" as NSString).draw(at: NSPoint(x: 72, y: 548),
            withAttributes: [.font: NSFont.systemFont(ofSize: 25), .foregroundColor: NSColor.darkGray])
        NSGraphicsContext.restoreGraphicsState()
        return try #require(context.makeImage())
    }
    static func jpeg(width: Int = 1024) throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: try image(width: width))
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }
}
