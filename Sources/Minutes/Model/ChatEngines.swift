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
    static let defaultLocalURL = LocalAddress.example

    static var selectedEngine: EngineKind {
        EngineKind(rawValue: UserDefaults.standard.string(forKey: engine) ?? "") ?? .claudeCode
    }

    static func string(_ key: String) -> String {
        (UserDefaults.standard.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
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

    /// A folder of our own for agents to run in (owner-only), so no project's instructions or files are in
    /// reach. Away from the meetings, so an agent that looks around where it runs doesn't find them.
    static func workDir() throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.minutes.app", isDirectory: true)
            .appendingPathComponent("Agent", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        return dir
    }

    /// Until 0.6.0 agents ran inside the data folder; removes what's left of that.
    static func removeOldWorkDir(_ store: MeetingStore) {
        let old = store.root.appendingPathComponent("Agent", isDirectory: true)
        try? FileManager.default.removeItem(at: old.appendingPathComponent("opencode.json"))
        rmdir(old.path) // only if nothing else is in it
    }

    /// A file for the MCP server to note the meetings it hands out during one question.
    static func readLog() throws -> ReadLog {
        ReadLog(url: try workDir().appendingPathComponent("read-\(UUID().uuidString).txt"))
    }

    /// What the Minutes MCP server of an agent gets: where the meetings are, and where to note what it read.
    static func serverEnvironment(_ store: MeetingStore, _ log: ReadLog) -> [String: String] {
        ["MINUTES_DATA_DIR": store.root.path, ReadLog.variable: log.url.path]
    }

    /// Environment for agent processes: a usable PATH (apps start with a bare one). Not where the meetings
    /// are: only the MCP server needs that.
    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin"]
        env["PATH"] = (extra + [(env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")]).joined(separator: ":")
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
        // The name goes in as an argument ($1), never as part of the command, so it can't run anything.
        p.arguments = ["-lc", "command -v -- \"$1\"", "zsh", name]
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
            throw AgentError("\(exe.lastPathComponent) stopped with an error (\(p.terminationStatus)).\(tail.isEmpty ? "" : "\n\(tail)")")
        }
    }

    private final class ErrBuffer: @unchecked Sendable {
        private var data = Data()
        private let lock = NSLock()
        func append(_ d: Data) { lock.lock(); if data.count < 64_000 { data.append(d) }; lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }
}

// MARK: - Claude Code (headless, your subscription)

struct ClaudeCodeEngine: ChatEngine {
    let name = "Claude Code"
    let exe: URL
    let store: MeetingStore
    let model: String

    init(store: MeetingStore, model: String) throws {
        guard let exe = CLILocator.find("claude") else {
            throw AgentError("Claude Code isn't installed. Install it from claude.com/claude-code, or pick another engine.")
        }
        self.exe = exe
        self.store = store
        self.model = model
    }

    func run(prompt: String) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let log = try ChatEngines.readLog()
                    defer { _ = log.take() }
                    let config: [String: Any] = ["mcpServers": ["minutes": [
                        "command": ChatEngines.mcpServerURL.path,
                        "env": ChatEngines.serverEnvironment(store, log),
                    ]]]
                    let configJSON = String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
                    // The prompt (question and earlier answers) goes in on stdin, not the command line, where
                    // other accounts on this Mac could read it in the process list.
                    var args = ["-p",
                                "--system-prompt", ChatPrompt.system,
                                "--mcp-config", configJSON, "--strict-mcp-config",
                                "--tools", "", // no shell, files or web: only the Minutes tools
                                "--allowedTools", "mcp__minutes",
                                "--setting-sources", "",
                                "--no-session-persistence",
                                "--output-format", "stream-json", "--verbose", "--include-partial-messages"]
                    if !model.isEmpty { args += ["--model", model] }
                    var finished = false
                    try await ProcessLines.run(exe, args, cwd: try ChatEngines.workDir(), env: ChatEngines.environment(),
                                               stdin: prompt) { line in
                        switch ClaudeCodeOutput.parse(line) {
                        case .events(let events): events.forEach { cont.yield($0) }
                        case .result(let result):
                            finished = true
                            cont.yield(.answer(try result.get()))
                        }
                    }
                    if !finished { throw AgentError("Claude Code stopped without an answer.") }
                    if let ids = log.take() { cont.yield(.read(ids)) }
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
            throw AgentError("opencode isn't installed. Install it from opencode.ai, or pick another engine.")
        }
        self.exe = exe
        self.store = store
        self.model = model
    }

    /// A config of our own (passed with OPENCODE_CONFIG): the Minutes server, and no shell, edits or web.
    private func writeConfig(_ log: ReadLog) throws -> URL {
        let config: [String: Any] = [
            "mcp": ["servers": ["minutes": [
                "type": "local",
                "command": [ChatEngines.mcpServerURL.path],
                "environment": ChatEngines.serverEnvironment(store, log),
            ]]],
            "permission": ["bash": "deny", "edit": "deny", "webfetch": "deny", "websearch": "deny", "external_directory": "deny"],
        ]
        let url = try ChatEngines.workDir().appendingPathComponent("opencode.json")
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    func run(prompt: String) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let log = try ChatEngines.readLog()
                    defer { _ = log.take() }
                    var env = ChatEngines.environment()
                    env["OPENCODE_CONFIG"] = try writeConfig(log).path
                    var args = ["run", "--standalone", "--format", "json", "--auto"]
                    if !model.isEmpty { args += ["--model", model] }
                    args.append(ChatPrompt.system + "\n\n" + prompt)
                    var answer = ""
                    try await ProcessLines.run(exe, args, cwd: try ChatEngines.workDir(), env: env) { line in
                        for event in try OpencodeOutput.parse(line) {
                            if case .answer(let t) = event { answer = t }
                            cont.yield(event)
                        }
                    }
                    if answer.isEmpty { throw AgentError("opencode stopped without an answer.") }
                    if let ids = log.take() { cont.yield(.read(ids)) }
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
        let words = CommandLineWords.split(template)
        guard let first = words.first else {
            throw AgentError("Set a command under Settings → AI first, for example: codex exec --skip-git-repo-check {prompt}")
        }
        guard let exe = CLILocator.find(first) else {
            throw AgentError("Couldn't find “\(first)”. Check the command under Settings → AI.")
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
                    try await ProcessLines.run(exe, args, cwd: try ChatEngines.workDir(), env: ChatEngines.environment(),
                                               stdin: promptOnStdin ? full : nil) { line in
                        answer += (answer.isEmpty ? "" : "\n") + line
                        cont.yield(.answer(answer))
                    }
                    if answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw AgentError("\(name) printed nothing.")
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - A model server on this Mac (Ollama, LM Studio, llama.cpp: OpenAI-compatible)

struct LocalServerEngine: ChatEngine {
    let name: String
    let base: URL
    let model: String
    let store: MeetingStore

    init(store: MeetingStore, baseURL: String, model: String) throws {
        base = try LocalAddress.validated(baseURL)
        guard !model.isEmpty else {
            throw AgentError("Pick a model for the local server under Settings → AI.")
        }
        self.model = model
        self.name = model
        self.store = store
    }

    private static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral // no cookies, cache or credentials kept
        c.timeoutIntervalForRequest = 600
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c, delegate: StayOnThisMac(), delegateQueue: nil)
    }

    /// Refuses any redirect away from this Mac, so a local server can't send the meeting text elsewhere.
    private final class StayOnThisMac: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url?.host.map(LocalAddress.isThisMac) == true ? request : nil
        }
    }

    static func models(baseURL: String) async throws -> [String] {
        let base = try LocalAddress.validated(baseURL)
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
                    var read: [String] = []
                    server.onRead = { read += $0 }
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
                            throw AgentError("The local server sent something that isn't JSON.")
                        }
                        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                            let msg = (obj["error"] as? [String: Any])?["message"] as? String ?? obj["error"] as? String
                            throw AgentError("The local server refused (\(http.statusCode)). \(msg ?? "")")
                        }
                        guard let message = ((obj["choices"] as? [[String: Any]])?.first)?["message"] as? [String: Any] else {
                            throw AgentError("The local server's answer had no message.")
                        }
                        let calls = message["tool_calls"] as? [[String: Any]] ?? []
                        if calls.isEmpty {
                            let text = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            if text.isEmpty { throw AgentError("The model answered with nothing.") }
                            cont.yield(.answer(text))
                            cont.yield(.read(read))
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
                    throw AgentError("The model kept calling tools without answering. Try a more specific question.")
                } catch let e as URLError where e.code == .cannotConnectToHost || e.code == .cannotFindHost {
                    cont.finish(throwing: AgentError("No model server is running at \(base.absoluteString). Start Ollama or LM Studio's server."))
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}
