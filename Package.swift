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
        // App-icon generator. Foundation + CoreGraphics only, and deliberately depended on by
        // nothing: packaging/icon/make-icon.sh compiles these sources directly with swiftc.
        .target(name: "LaunchDeckIcon"),
        // The test target depends on both so the icon palette can be pinned to the design
        // tokens. The LIBRARY must not: make-icon.sh compiles its three sources with a bare swiftc.
        .testTarget(
            name: "LaunchDeckIconTests", dependencies: ["LaunchDeckIcon", "LaunchDeckCore"]),
    ]
)
