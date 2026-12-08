// swift-tools-version: 6.0
import PackageDescription

// The package's version is not declared here: SwiftPM takes it from the git
// tag (`1.4.0`, …) that a dependency resolves to.

/// Compiler settings shared by every target. Swift 6 language mode already
/// means complete strict-concurrency checking; these add what it doesn't.
let swiftSettings: [SwiftSetting] = [
    // `any` is required for existential types (SE-0335), so an existential's
    // dynamic-dispatch cost is always visible at its use site.
    .enableUpcomingFeature("ExistentialAny"),
    // Imports are internal unless marked `public` (SE-0409): a client of
    // RestoreKit does not implicitly see OSLog, Observation or SwiftUI.
    .enableUpcomingFeature("InternalImportsByDefault")
]

let package = Package(
    name: "RestoreKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .visionOS(.v1)
    ],
    products: [
        .library(name: "RestoreKit", targets: ["RestoreKit"])
    ],
    targets: [
        .target(
            name: "RestoreKit",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "RestoreKitTests",
            dependencies: ["RestoreKit"],
            swiftSettings: swiftSettings
        ),
        // Public API only (no @testable), so it also runs optimized:
        // swift test -c release --filter RestoreKitPerformanceTests
        .testTarget(
            name: "RestoreKitPerformanceTests",
            dependencies: ["RestoreKit"],
            swiftSettings: swiftSettings
        )
    ],
    swiftLanguageModes: [.v6]
)
