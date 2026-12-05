// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RestoreKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "RestoreKit", targets: ["RestoreKit"])
    ],
    targets: [
        .target(
            name: "RestoreKit"
        ),
        .testTarget(
            name: "RestoreKitTests",
            dependencies: ["RestoreKit"]
        ),
        // Public API only (no @testable), so it also runs optimized:
        // swift test -c release --filter RestoreKitPerformanceTests
        .testTarget(
            name: "RestoreKitPerformanceTests",
            dependencies: ["RestoreKit"]
        )
    ]
)
