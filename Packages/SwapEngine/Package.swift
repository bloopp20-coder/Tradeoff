// swift-tools-version: 6.0
import PackageDescription

// Pure scheduling logic. No UI; Foundation only for dates and time zones (WallClock),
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
