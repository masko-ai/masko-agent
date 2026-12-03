// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "masko",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.5.0"),
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui.git", from: "2.4.0"),
        .package(url: "https://github.com/PostHog/posthog-ios.git", from: "3.62.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/masko-ai/masko-player", from: "0.1.24")
    ],
    targets: [
        .executableTarget(
            name: "masko",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
                .product(name: "PostHog", package: "posthog-ios"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "MaskoPlayer", package: "masko-player"),
                .product(name: "MaskoOverlay", package: "masko-player")
            ],
            path: "Sources",
            exclude: ["masko-agent.entitlements", "HookSender", "MCPBridge", "MCPBridgeCore"],
            resources: [
                .copy("Resources/AppIcon.icns"),
                .copy("Resources/Fonts"),
                .copy("Resources/Images"),
                .copy("Resources/Extensions"),
                .copy("Resources/HermesPlugin"),
                .copy("Resources/OpenCodePlugin")
            ],
            // A universal build merges each package into one object, and
            // Xcode 16's linker crashes on the player's: dav1d's arm64
            // assembly lacks subsections_via_symbols, so the merged object
            // does too. The classic linker reads it. Remove once the player
            // ships dav1d objects that merge cleanly.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-ld_classic"])]
        ),
        .executableTarget(
            name: "hook-sender",
            path: "Sources/HookSender",
            // SwiftPM links Foundation into every executable. hook-sender
            // does not use it, and loading it was about half of what an
            // agent event cost, so the linker drops libraries no symbol uses.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-dead_strip_dylibs"])]
        ),
        // The local Masko MCP over stdio: agents run it, it forwards to the
        // app's POST /mcp. Its pure parts live in MCPBridgeCore so they are
        // tested without starting the executable.
        .target(
            name: "MCPBridgeCore",
            path: "Sources/MCPBridgeCore"
        ),
        .executableTarget(
            name: "masko-agent-mcp",
            dependencies: ["MCPBridgeCore"],
            path: "Sources/MCPBridge"
        ),
        .testTarget(
            name: "maskoTests",
            dependencies: ["masko", "MCPBridgeCore"],
            path: "Tests",
            exclude: ["Fixtures", "EventBusTests/Fixtures", "InvariantTests/Python"]
        )
    ]
)
