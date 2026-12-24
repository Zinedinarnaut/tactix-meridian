import Foundation
import Testing
import ImageIO
import UniformTypeIdentifiers
@testable import Atlas

@MainActor struct DotVisualTests {
    static func photo() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 2000, height: 1500, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.9, green: 0.2, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1500))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "private-author-canary"]]
        CGImageDestinationAddImage(dest, image, metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(dest))
        return data as Data
    }

    @Test func normalizesReencodesAndDropsMetadata() throws {
        let data = try Self.photo()
        let canary = Data("private-author-canary".utf8)
        #expect(data.range(of: canary) != nil)
        let picture = try DotVisual.prepare(.paste(data))
        #expect(picture.preview.width == 1440)
        #expect(picture.preview.height == 1080)
        #expect(picture.jpeg.count <= DotVisual.maxJPEGBytes)
        #expect(picture.jpeg.range(of: canary) == nil)
        #expect(throws: AssistantError.self) { try DotVisual.prepare(.paste(Data("no image".utf8))) }
        #expect(throws: AssistantError.self) { try DotVisual.prepare(.file(URL(string: "https://example.org/image")!)) }
    }

    @Test func visualReferencesRequirePageIntent() {
        for prompt in ["Explain this graph", "What is the chart showing?", "Describe the photo here",
                       "What can you see?", "Read my screen", "What’s in this image?"] {
            #expect(DotVisualIntent.matches(prompt))
        }
        for prompt in ["Can you generate a photo?", "Summarize this text", "Search for image editors",
                       "Don't share a screenshot", "Explain the article without looking at the photos", "Hello"] {
            #expect(!DotVisualIntent.matches(prompt))
        }
    }

    @Test func regularAndVisualPayloadsUseDifferentWireTypes() throws {
        var request = AppleAssistantRequest(prompt: "What colour?", history: [], context: nil, memories: [], agent: false)
        func wire() throws -> [[String: Any]] {
            let encoded = try JSONEncoder().encode(GroqChatPayload(request))
            let root = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            return try #require(root["messages"] as? [[String: Any]])
        }
        #expect(try wire().last?["content"] as? String == "What colour?")
        let jpg = try DotVisual.prepare(.paste(Self.photo())).jpeg
        request.imageJPEG = jpg
        #expect(try GroqChatPayload(request).model == GroqAssistantClient.fastModel)
        let messages = try wire()
        let parts = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(parts.count == 2)
        #expect(parts.first?["text"] as? String == request.prompt)
        let image = try #require(parts.last?["image_url"] as? [String: String])
        #expect(image["url"] == "data:image/jpeg;base64," + jpg.base64EncodedString())
        request.history = [.init(role: .assistant, content: "private")]
        #expect(throws: AssistantError.self) { try GroqChatPayload(request) }
        request.history = []
        request.research = .init(role: .search, results: [])
        #expect(throws: AssistantError.self) { try GroqChatPayload(request) }
        request.research = nil
        request.imageJPEG = Data([0xff, 0xd8, 0xff]) + Data(count: DotVisual.maxJPEGBytes)
        #expect(throws: AssistantError.self) { try GroqChatPayload(request) }
    }

    @Test func visualTurnIsIsolatedFromChatAndTools() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let jpeg = try DotVisual.prepare(.paste(Self.photo())).jpeg
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop() }
        #expect(!dot.send("Look", imageJPEG: jpeg))
        #expect(f.apple.requests.isEmpty)
        try await f.connect()
        #expect(!dot.send("Search", options: .init(tool: .web), imageJPEG: jpeg))
        #expect(dot.send("First text"))
        try await f.wait { !dot.isRunning }
        #expect(dot.send("What colour?", imageJPEG: jpeg))
        try await f.wait { !dot.isRunning }
        let sent = try #require(f.groq.requests.last)
        #expect(sent.imageJPEG == jpeg)
        #expect(sent.history.isEmpty)
        #expect(sent.research == nil)
        #expect(dot.send("Next"))
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.last?.history.isEmpty == true)
        #expect(f.groq.requests.last?.imageJPEG == nil)
        #expect(f.groq.requests.count == 3)
        let record = try JSONEncoder().encode(dot.messages)
        #expect(!String(decoding: record, as: UTF8.self).contains(jpeg.base64EncodedString()))
    }
}
