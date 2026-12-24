// swift-tools-version: 6.0
import PackageDescription

// Built separately so macOS 14 never needs to load a macOS 15 SwiftUI binary.
let package = Package(
    name: "AtlasTextual",
    platforms: [.macOS(.v15)],
    products: [.library(name: "AtlasTextual", type: .dynamic, targets: ["AtlasTextual"])],
    dependencies: [.package(url: "https://github.com/gonzalezreal/textual.git", exact: "0.5.0")],
    targets: [.target(name: "AtlasTextual", dependencies: [.product(name: "Textual", package: "textual")])]
)
