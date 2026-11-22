// swift-tools-version: 5.9
import PackageDescription

// Complete strict-concurrency checking in Swift 5 language mode; the sources also build
// cleanly in Swift 6 language mode (`-swift-version 6`).
let strictConcurrency: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "Mozia",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
    ],
    products: [
        .library(
            name: "Mozia",
            targets: ["Mozia"]
        ),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "Mozia",
            dependencies: [],
            path: "Sources/Mozia",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "MoziaTests",
            dependencies: ["Mozia"],
            path: "Tests/MoziaTests",
            swiftSettings: strictConcurrency
        ),
    ]
)
