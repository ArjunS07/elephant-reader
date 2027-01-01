// swift-tools-version: 6.0
import PackageDescription

// Platform-neutral code the Apple clients share: the /v1 models and API
// client, account storage, the on-disk response cache, and the text-quote
// anchoring that highlights use. ElephantKit is Foundation only, so `swift
// test` runs it; ElephantUI holds the SwiftUI pieces both apps share.
let package = Package(
    name: "ElephantKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "ElephantKit", targets: ["ElephantKit"]),
        .library(name: "ElephantUI", targets: ["ElephantUI"]),
    ],
    targets: [
        .target(name: "ElephantKit", swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "ElephantUI", dependencies: ["ElephantKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "ElephantKitTests", dependencies: ["ElephantKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
