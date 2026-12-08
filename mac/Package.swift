// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GoQuiet",
    platforms: [.macOS(.v15)],
    targets: [
        // Session rules, state file, streak maths. No AppKit, no root: unit-tested.
        .target(name: "GoQuietShared"),
        // Root LaunchDaemon: owns the pf anchor and the stored end time.
        .executableTarget(name: "GoQuietHelper", dependencies: ["GoQuietShared"]),
        // The app: one big button, menu-bar icon.
        .executableTarget(name: "GoQuiet", dependencies: ["GoQuietShared"]),
        .testTarget(name: "GoQuietSharedTests", dependencies: ["GoQuietShared"]),
    ],
    swiftLanguageModes: [.v5]
)
