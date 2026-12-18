import Foundation
import MinutesCore

// Minutes MCP server: newline-delimited JSON-RPC over stdin/stdout.
// It reads the local meetings folder and nothing else. It opens no network connections.

let args = CommandLine.arguments.dropFirst()
if args.contains("--version") {
    print("minutes-mcp \(MCPServer.version)")
    exit(0)
}
if args.contains("--help") || args.contains("-h") {
    print("""
    minutes-mcp — lets an AI assistant read your Minutes meetings over MCP (stdio).
    Works with any MCP client: Claude, Codex, Gemini CLI, opencode, Cursor, LM Studio and others.

    Claude Code:     claude mcp add --scope user minutes -- "\(CommandLine.arguments[0])"
    Codex:           codex mcp add minutes -- "\(CommandLine.arguments[0])"
    opencode:        opencode mcp add minutes --global -- "\(CommandLine.arguments[0])"
    Others:          Minutes → Settings → AI → Connect other apps

    Data folder: \(MeetingStore.defaultRoot.path)  (override with MINUTES_DATA_DIR)
    """)
    exit(0)
}

let server = MCPServer(store: MeetingStore())
// Only set by Minutes itself, for a question asked in the app.
if let path = ProcessInfo.processInfo.environment[ReadLog.variable], !path.isEmpty {
    let log = ReadLog(url: URL(fileURLWithPath: path))
    log.begin()
    server.onRead = log.add
}
let out = FileHandle.standardOutput
while let line = readLine(strippingNewline: true) {
    if line.allSatisfy(\.isWhitespace) { continue }
    if let reply = server.handle(line: line) {
        out.write(Data((reply + "\n").utf8))
    }
}
