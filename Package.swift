// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LaunchDeck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LaunchDeck", targets: ["LaunchDeck"]),
        .library(name: "LaunchDeckCore", targets: ["LaunchDeckCore"]),
    ],
    targets: [
        // Pure logic: no AppKit, no SwiftUI. Everything testable lives here.
        .target(name: "LaunchDeckCore"),
        .executableTarget(name: "LaunchDeck", dependencies: ["LaunchDeckCore"]),
        .testTarget(
            name: "LaunchDeckCoreTests",
            dependencies: ["LaunchDeckCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
