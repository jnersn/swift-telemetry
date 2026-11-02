// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftTelemetry",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v15),
    ],
    products: [
        .library(name: "SwiftTelemetry", targets: ["SwiftTelemetry"]),
    ],
    dependencies: [
        // Pinned to an exact version on purpose: the privacy properties of this
        // package (identifier override, disabled session stats) depend on SDK behaviour.
        .package(url: "https://github.com/TelemetryDeck/SwiftSDK.git", exact: "2.14.2"),
    ],
    targets: [
        .target(
            name: "SwiftTelemetry",
            dependencies: [
                .product(name: "TelemetryDeck", package: "SwiftSDK"),
            ],
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "SwiftTelemetryTests",
            dependencies: ["SwiftTelemetry"]
        ),
    ]
)
