// swift-tools-version: 6.0
import PackageDescription

// Pure scheduling logic. No UI, no Foundation-only types in the public API,
// no network, no third-party dependencies.
let package = Package(
    name: "SwapEngine",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SwapEngine", targets: ["SwapEngine"])
    ],
    targets: [
        .target(name: "SwapEngine"),
        .testTarget(name: "SwapEngineTests", dependencies: ["SwapEngine"])
    ]
)
