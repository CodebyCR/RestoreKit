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
        )
    ]
)
