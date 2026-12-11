// swift-tools-version: 6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Minutes",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Minutes", targets: ["Minutes"]),
        .executable(name: "minutes-mcp", targets: ["minutes-mcp"]),
    ],
    targets: [
        // Storage, transcript formatting and the MCP request handling. No networking.
        .target(name: "MinutesCore", swiftSettings: v5),
        // The macOS app: recording, on-device transcription, meeting library.
        .executableTarget(name: "Minutes", dependencies: ["MinutesCore"], swiftSettings: v5),
        // stdio MCP server Claude Desktop / Claude Code launch locally.
        .executableTarget(name: "minutes-mcp", dependencies: ["MinutesCore"], swiftSettings: v5),
        .testTarget(name: "MinutesCoreTests", dependencies: ["MinutesCore"], swiftSettings: v5),
    ]
)
