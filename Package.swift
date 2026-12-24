// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TACTIX Meridian",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Atlas", targets: ["Atlas"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")
    ],
    targets: [
        // The browser API visible to Swift is implemented by the XPC client.
        // Only AtlasHost.xpc links CEF and the Chromium wrapper.
        .target(name: "ChromiumBridge", path: "Sources/ChromiumIsolation",
                sources: ["Client.mm", "Session.mm", "Presentation.mm", "Prompts.mm"],
                publicHeadersPath: "include",
                cxxSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedFramework("Cocoa"), .linkedLibrary("c++"),
                                 .linkedFramework("Metal"), .linkedFramework("IOSurface"),
                                 .linkedFramework("QuartzCore"), .linkedFramework("CoreVideo"),
                                 .linkedFramework("Security"), .linkedFramework("UniformTypeIdentifiers")]),
        .executableTarget(name: "Atlas", dependencies: [
            "ChromiumBridge", .product(name: "Sparkle", package: "Sparkle"),
            .product(name: "MCP", package: "swift-sdk")
        ], path: "Sources/Atlas", swiftSettings: [.swiftLanguageMode(.v5)],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "AtlasTests", dependencies: ["Atlas"], path: "Tests/AtlasTests", exclude: ["Fixtures"], swiftSettings: [.swiftLanguageMode(.v5)])
    ],
    cxxLanguageStandard: .cxx20
)
