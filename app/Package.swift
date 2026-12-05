// swift-tools-version: 6.0
import PackageDescription

// The app holds no policy. AgentGuardCore is the engine client, parsers and
// updater checks, with the unit tests; AgentGuard is the SwiftUI shell.
let package = Package(
    name: "AgentGuard",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "AgentGuard", targets: ["AgentGuard"])],
    targets: [
        .target(name: "AgentGuardCore"),
        .executableTarget(name: "AgentGuard", dependencies: ["AgentGuardCore"]),
        .testTarget(
            name: "AgentGuardCoreTests", dependencies: ["AgentGuardCore"],
            resources: [.copy("Fixtures")]),
    ]
)
