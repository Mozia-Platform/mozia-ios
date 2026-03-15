// swift-tools-version: 5.9
import PackageDescription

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
            path: "Sources/Mozia"
        ),
        .testTarget(
            name: "MoziaTests",
            dependencies: ["Mozia"],
            path: "Tests/MoziaTests"
        ),
    ]
)
