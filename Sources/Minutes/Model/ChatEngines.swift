import Foundation
import MinutesCore

// The in-app chat runs a question through one of these engines. Each gets the Minutes tools and nothing
// else: CLI agents get the bundled MCP server (with their shell, file and web tools turned off), and a
// local model server gets the same tools called in-process. All of them obey AI access and hiding,
// because the tools themselves enforce it.

enum EngineKind: String, CaseIterable, Identifiable {
    case claudeCode, opencode, localServer, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .opencode: "opencode"
        case .localServer: "Local model"
        case .custom: "Custom command"
        }
    }

    /// Where the meeting text the AI reads ends up. Shown under the chat box.
    var destination: String {
        switch self {
        case .claudeCode: "Uses your Claude subscription. Meeting text it reads goes to Anthropic."
        case .opencode: "Meeting text it reads goes to the provider of the opencode model you use."
        case .localServer: "Runs on this Mac. Nothing leaves it."
        case .custom: "Meeting text goes wherever that command sends it."
        }
    }

    var symbol: String {
        switch self {
        case .localServer: "lock.laptopcomputer"
        default: "network"
        }
    }
}

enum ChatPrefs {
    static let engine = "chatEngine"
    static let claudeModel = "chatClaudeModel"
    static let opencodeModel = "chatOpencodeModel"
    static let localURL = "chatLocalURL"
    static let localModel = "chatLocalModel"
    static let customCommand = "chatCustomCommand"
    static let defaultLocalURL = "http://localhost:11434/v1"

    static var selectedEngine: EngineKind {
        EngineKind(rawValue: UserDefaults.standard.string(forKey: engine) ?? "") ?? .claudeCode
    }

    static func string(_ key: String) -> String {
        (UserDefaults.standard.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum AgentEvent {
    /// More answer text, streamed.
    case text(String)
    /// The answer so far, replaced (engines that send whole parts, or the final clean answer).
    case answer(String)
    /// Something the agent did, like "Read folder “Sales calls”".
    case step(String)
}

struct ChatEngineError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

protocol ChatEngine {
    var name: String { get }
    func run(prompt: String) -> AsyncThrowingStream<AgentEvent, Error>
}

enum ChatEngines {
    static func make(_ kind: EngineKind, store: MeetingStore) throws -> ChatEngine {
        switch kind {
        case .claudeCode: return try ClaudeCodeEngine(store: store, model: ChatPrefs.string(ChatPrefs.claudeModel))
        case .opencode: return try OpencodeEngine(store: store, model: ChatPrefs.string(ChatPrefs.opencodeModel))
        case .localServer:
            return try LocalServerEngine(store: store,
                                         baseURL: ChatPrefs.string(ChatPrefs.localURL).isEmpty ? ChatPrefs.defaultLocalURL : ChatPrefs.string(ChatPrefs.localURL),
                                         model: ChatPrefs.string(ChatPrefs.localModel))
        case .custom: return try CustomCommandEngine(store: store, template: ChatPrefs.string(ChatPrefs.customCommand))
        }
    }

    /// The MCP server inside this app bundle.
    static var mcpServerURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/minutes-mcp")
    }

    /// A folder of our own for agents to run in (owner-only), so no project's instructions or files are in reach.
    static func workDir(_ store: MeetingStore) throws -> URL {
        let dir = store.root.appendingPathComponent("Agent", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        return dir
    }

    /// Environment for agent processes: a usable PATH (apps start with a bare one) and the data folder.
    static func environment(_ store: MeetingStore) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin"]
        env["PATH"] = (extra + [(env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")]).joined(separator: ":")
        env["MINUTES_DATA_DIR"] = store.root.path
        env["MINUTES_MCP"] = mcpServerURL.path
        return env
    }

    static func describe(_ tool: String, _ args: [String: Any]) -> String {
        ChatPrompt.describe(tool: tool, arguments: args)
    }
}

// MARK: - Finding command-line tools

enum CLILocator {
    private static var cache: [String: URL] = [:]

    static func find(_ name: String) -> URL? {
        if name.contains("/") {
            let url = URL(fileURLWithPath: (name as NSString).expandingTildeInPath)
            return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
        }
        if let hit = cache[name] { return hit }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin",
                    "\(home)/.bun/bin", "\(home)/.volta/bin", "\(home)/.cargo/bin", "/usr/bin"]
        for d in dirs {
            let p = "\(d)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) {
                cache[name] = URL(fileURLWithPath: p)
                return cache[name]
            }
        }
        // Last resort: ask a login shell, which knows the user's own PATH.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v -- \(name.replacingOccurrences(of: "'", with: ""))"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(3)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return nil }
        cache[name] = URL(fileURLWithPath: path)
        return cache[name]
    }
}

// MARK: - Running a process and reading its output line by line

enum ProcessLines {
    /// Runs the tool and yields stdout lines. Cancelling the stream stops the process.
    /// On a non-zero exit with no useful output, the end of stderr becomes the error.
    static func run(_ exe: URL, _ args: [String], cwd: URL, env: [String: String], stdin: String? = nil,
                    onLine: @escaping (String) throws -> Void) async throws {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.currentDirectoryURL = cwd
        p.environment = env
        let out = Pipe(), err = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input

        let errBuffer = ErrBuffer()
        err.fileHandleForReading.readabilityHandler = { h in errBuffer.append(h.availableData) }

        try p.run()
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? input.fileHandleForWriting.close()

        try await withTaskCancellationHandler {
            for try await line in out.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                try onLine(line)
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
        p.waitUntilExit()
        err.fileHandleForReading.readabilityHandler = nil
        try Task.checkCancellation()
        if p.terminationStatus != 0 {
            let tail = errBuffer.text.split(whereSeparator: \.isNewline).suffix(4).joined(separator: "\n")
            throw ChatEngineError(message: "\(exe.lastPathComponent) stopped with an error (\(p.terminationStatus)).\(tail.isEmpty ? "" : "\n\(tail)")")
        }
    }

    private final class ErrBuffer: @unchecked Sendable {
        private var data = Data()
        private let lock = NSLock()
        func append(_ d: Data) { lock.lock(); if data.count < 64_000 { data.append(d) }; lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }
}

private func json(_ line: String) -> [String: Any]? {
    guard let d = line.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

// MARK: - Claude Code (headless, your subscription)

struct ClaudeCodeEngine: ChatEngine {
    let name = "Claude Code"
    let exe: URL
    let store: MeetingStore
    let model: String

    init(store: MeetingStore, model: String) throws {
        guard let exe = CLILocator.find("claude") else {
            throw ChatEngineError(message: "Claude Code isn't installed. Install it from claude.com/claude-code, or pick another engine.")
        }
        self.exe = exe
        self.store = store
        self.model = model
    }

    func run(prompt: String) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let config: [String: Any] = ["mcpServers": ["minutes": [
                        "command": ChatEngines.mcpServerURL.path,
                        "env": ["MINUTES_DATA_DIR": store.root.path],
                    ]]]
                    let configJSON = String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
                    var args = ["-p", prompt,
                                "--system-prompt", ChatPrompt.system,
                                "--mcp-config", configJSON, "--strict-mcp-config",
                                "--tools", "", // no shell, files or web: only the Minutes tools
                                "--allowedTools", "mcp__minutes",
                                "--setting-sources", "",
                                "--no-session-persistence",
                                "--output-format", "stream-json", "--verbose", "--include-partial-messages"]
                    if !model.isEmpty { args += ["--model", model] }
                    var finished = false
                    try await ProcessLines.run(exe, args, cwd: try ChatEngines.workDir(store), env: ChatEngines.environment(store)) { line in
                        guard let d = json(line), let type = d["type"] as? String else { return }
                        switch type {
                        case "stream_event":
                            if let e = d["event"] as? [String: Any], e["type"] as? String == "content_block_delta",
                               let delta = e["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                               let t = delta["text"] as? String {
                                cont.yield(.text(t))
                            }
                        case "assistant":
                            let blocks = (d["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                            for b in blocks where b["type"] as? String == "tool_use" {
                                cont.yield(.step(ChatEngines.describe(b["name"] as? String ?? "", b["input"] as? [String: Any] ?? [:])))
                            }
                        case "result":
                            finished = true
                            let result = d["result"] as? String ?? ""
                            if d["is_error"] as? Bool == true {
                                throw ChatEngineError(message: result.isEmpty ? "Claude Code returned an error." : result)
                            }
                            cont.yield(.answer(result))
                        default: break
                        }
                    }
                    if !finished { throw ChatEngineError(message: "Claude Code stopped without an answer.") }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - opencode

struct OpencodeEngine: ChatEngine {
    let name = "opencode"
    let exe: URL
    let store: MeetingStore
    let model: String

    init(store: MeetingStore, model: String) throws {
        guard let exe = CLILocator.find("opencode") else {
            throw ChatEngineError(message: "opencode isn't installed. Install it from opencode.ai, or pick another engine.")
        }
        self.exe = exe
        self.store = store
        self.model = model
    }

    /// A config of our own (passed with OPENCODE_CONFIG): the Minutes server, and no shell, edits or web.
    private func writeConfig() throws -> URL {
        let config: [String: Any] = [
            "mcp": ["servers": ["minutes": [
                "type": "local",
                "command": [ChatEngines.mcpServerURL.path],
                "environment": ["MINUTES_DATA_DIR": store.root.path],
            ]]],
            "permission": ["bash": "deny", "edit": "deny", "webfetch": "deny", "websearch": "deny", "external_directory": "deny"],
        ]
        let url = try ChatEngines.workDir(store).appendingPathComponent("opencode.json")
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    func run(prompt: String) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    var env = ChatEngines.environment(store)
                    env["OPENCODE_CONFIG"] = try writeConfig().path
                    var args = ["run", "--standalone", "--format", "json", "--auto"]
                    if !model.isEmpty { args += ["--model", model] }
                    args.append(ChatPrompt.system + "\n\n" + prompt)
                    var answer = ""
                    try await ProcessLines.run(exe, args, cwd: try ChatEngines.workDir(store), env: env) { line in
                        guard let d = json(line), let type = d["type"] as? String else { return }
                        let part = d["part"] as? [String: Any] ?? [:]
                        switch type {
                        case "text":
                            if let t = part["text"] as? String, !t.isEmpty {
                                answer = t
                                cont.yield(.answer(t))
                            }
                        case "tool_use":
                            let state = part["state"] as? [String: Any] ?? [:]
                            let calls = ((state["metadata"] as? [String: Any])?["metadata"] as? [String: Any])?["toolCalls"] as? [[String: Any]]
                            if let calls, !calls.isEmpty {
                                for c in calls { cont.yield(.step(ChatEngines.describe(c["tool"] as? String ?? "", [:]))) }
                            } else if let tool = part["tool"] as? String, tool != "execute" { // "execute" wraps calls listed above
                                cont.yield(.step(ChatEngines.describe(tool, state["input"] as? [String: Any] ?? [:])))
                            }
                        case "error":
                            let msg = ((d["error"] as? [String: Any])?["data"] as? [String: Any])?["message"] as? String
                                ?? (d["error"] as? [String: Any])?["message"] as? String ?? "opencode returned an error."
                            throw ChatEngineError(message: msg)
                        default: break
                        }
                    }
                    if answer.isEmpty { throw ChatEngineError(message: "opencode stopped without an answer.") }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Any other agent: a command line with {prompt}

struct CustomCommandEngine: ChatEngine {
    let name: String
    let exe: URL
    let args: [String]
    let promptOnStdin: Bool
    let store: MeetingStore

    init(store: MeetingStore, template: String) throws {
        let words = CustomCommandEngine.split(template)
        guard let first = words.first else {
            throw ChatEngineError(message: "Set a command under Settings → AI first, for example: codex exec --skip-git-repo-check {prompt}")
        }
        guard let exe = CLILocator.find(first) else {
            throw ChatEngineError(message: "Couldn't find “\(first)”. Check the command under Settings → AI.")
        }
        self.name = exe.lastPathComponent
        self.exe = exe
        self.args = Array(words.dropFirst())
        self.promptOnStdin = !template.contains("{prompt}")
        self.store = store
    }

    func run(prompt: String) -> AsyncThrowingStream<AgentEvent, Error> {
        let full = ChatPrompt.system + "\n\n" + prompt
        let args = self.args.map { $0.replacingOccurrences(of: "{prompt}", with: full) }
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    var answer = ""
                    try await ProcessLines.run(exe, args, cwd: try ChatEngines.workDir(store), env: ChatEngines.environment(store),
                                               stdin: promptOnStdin ? full : nil) { line in
                        answer += (answer.isEmpty ? "" : "\n") + line
                        cont.yield(.answer(answer))
                    }
                    if answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw ChatEngineError(message: "\(name) printed nothing.")
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Splits a command line into words, honouring '…' and "…" quotes. No other shell features.
    static func split(_ s: String) -> [String] {
        var words: [String] = [], cur = "", quote: Character?, inWord = false
        for ch in s {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
            } else if ch == "'" || ch == "\"" {
                quote = ch; inWord = true
            } else if ch.isWhitespace {
                if inWord { words.append(cur); cur = ""; inWord = false }
            } else {
                cur.append(ch); inWord = true
            }
        }
        if inWord { words.append(cur) }
        return words
    }
}

// MARK: - A model server on this Mac (Ollama, LM Studio, llama.cpp: OpenAI-compatible)

struct LocalServerEngine: ChatEngine {
    let name: String
    let base: URL
    let model: String
    let store: MeetingStore

    init(store: MeetingStore, baseURL: String, model: String) throws {
        base = try LocalServerEngine.validated(baseURL)
        guard !model.isEmpty else {
            throw ChatEngineError(message: "Pick a model for the local server under Settings → AI.")
        }
        self.model = model
        self.name = model
        self.store = store
    }

    /// Only addresses on this Mac are allowed: the whole point is that nothing leaves it.
    static func validated(_ s: String) throws -> URL {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host?.lowercased() else {
            throw ChatEngineError(message: "The local server address isn't a valid URL, e.g. \(ChatPrefs.defaultLocalURL).")
        }
        guard ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".localhost") else {
            throw ChatEngineError(message: "Minutes only talks to a model server on this Mac (localhost). “\(host)” isn't allowed.")
        }
        return url
    }

    private static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral // no cookies, cache or credentials kept
        c.timeoutIntervalForRequest = 600
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c)
    }

    static func models(baseURL: String) async throws -> [String] {
        let base = try validated(baseURL)
        let (data, _) = try await session.data(from: base.appendingPathComponent("models"))
        let list = ((try JSONSerialization.jsonObject(with: data)) as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return list.compactMap { $0["id"] as? String }.sorted()
    }

    private static var toolDefinitions: [[String: Any]] {
        MCPServer.tools.map { t in
            ["type": "function", "function": [
                "name": t["name"] as? String ?? "",
                "description": t["description"] as? String ?? "",
                "parameters": t["inputSchema"] ?? ["type": "object", "properties": [:]],
            ]]
        }
    }

    func run(prompt: String) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let server = MCPServer(store: store)
                    var messages: [[String: Any]] = [["role": "system", "content": ChatPrompt.system],
                                                     ["role": "user", "content": prompt]]
                    for _ in 0..<10 {
                        try Task.checkCancellation()
                        var req = URLRequest(url: base.appendingPathComponent("chat/completions"))
                        req.httpMethod = "POST"
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.httpBody = try JSONSerialization.data(withJSONObject: [
                            "model": model, "messages": messages, "tools": Self.toolDefinitions, "stream": false,
                        ])
                        let (data, resp) = try await Self.session.data(for: req)
                        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                            throw ChatEngineError(message: "The local server sent something that isn't JSON.")
                        }
                        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                            let msg = (obj["error"] as? [String: Any])?["message"] as? String ?? obj["error"] as? String
                            throw ChatEngineError(message: "The local server refused (\(http.statusCode)). \(msg ?? "")")
                        }
                        guard let message = ((obj["choices"] as? [[String: Any]])?.first)?["message"] as? [String: Any] else {
                            throw ChatEngineError(message: "The local server's answer had no message.")
                        }
                        let calls = message["tool_calls"] as? [[String: Any]] ?? []
                        if calls.isEmpty {
                            let text = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            if text.isEmpty { throw ChatEngineError(message: "The model answered with nothing.") }
                            cont.yield(.answer(text))
                            cont.finish()
                            return
                        }
                        messages.append(message)
                        for call in calls {
                            let fn = call["function"] as? [String: Any] ?? [:]
                            let name = fn["name"] as? String ?? ""
                            let rawArgs = fn["arguments"]
                            let args: [String: Any] = (rawArgs as? [String: Any])
                                ?? ((rawArgs as? String).flatMap { $0.data(using: .utf8) }
                                    .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                            cont.yield(.step(ChatEngines.describe(name, args)))
                            let result = server.callTool(name, arguments: args)
                            var toolMessage: [String: Any] = ["role": "tool", "content": result.text]
                            if let id = call["id"] as? String { toolMessage["tool_call_id"] = id }
                            toolMessage["name"] = name
                            messages.append(toolMessage)
                        }
                    }
                    throw ChatEngineError(message: "The model kept calling tools without answering. Try a more specific question.")
                } catch let e as URLError where e.code == .cannotConnectToHost || e.code == .cannotFindHost {
                    cont.finish(throwing: ChatEngineError(message: "No model server is running at \(base.absoluteString). Start Ollama or LM Studio's server."))
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}
