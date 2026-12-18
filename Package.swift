// swift-tools-version: 6.2
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Minutes",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Minutes", targets: ["Minutes"]),
        .executable(name: "minutes-mcp", targets: ["minutes-mcp"]),
    ],
    dependencies: [
        // On-device speaker separation (CoreML). Its models are bundled at build time; the app never downloads them.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6", traits: ["Diarizer"]),
    ],
    targets: [
        // Storage, transcript formatting and the MCP request handling. No networking.
        .target(name: "MinutesCore", swiftSettings: v5),
        // Audio handling that needs no device, so it can be tested. Kept out of the MCP server.
        .target(name: "MinutesAudio", swiftSettings: v5),
        // The macOS app: recording, on-device transcription, meeting library.
        .executableTarget(name: "Minutes", dependencies: ["MinutesCore", "MinutesAudio", .product(name: "FluidAudio", package: "FluidAudio")],
                          swiftSettings: v5),
        // stdio MCP server Claude Desktop / Claude Code launch locally.
        .executableTarget(name: "minutes-mcp", dependencies: ["MinutesCore"], swiftSettings: v5),
        .testTarget(name: "MinutesCoreTests", dependencies: ["MinutesCore"], swiftSettings: v5),
        .testTarget(name: "MinutesAudioTests", dependencies: ["MinutesAudio"], swiftSettings: v5),
        // Recording, saving notes and running agents, with stand-ins for the microphone and the speech model.
        .testTarget(name: "MinutesTests", dependencies: ["Minutes", "MinutesCore", "MinutesAudio"], swiftSettings: v5),
    ]
)
