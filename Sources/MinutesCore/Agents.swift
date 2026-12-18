import Foundation

// The parts of the in-app chat engines that don't need the app: reading what agent command lines print,
// checking addresses and commands, and editing other apps' config files. Kept here so they're tested.

/// What an agent reports while answering.
public enum AgentEvent: Equatable, Sendable {
    /// More answer text, streamed.
    case text(String)
    /// The answer so far, replaced (engines that send whole parts, or the final clean answer).
    case answer(String)
    /// Something the agent did, like "Read folder “Sales calls”".
    case step(String)
    /// The ids of the meetings the answer draws on, when that's known.
    case read([String])
}

/// The meetings an agent read during one question, written down by the Minutes MCP server it ran. The app
/// names the file in the server's environment, reads it when the answer is in, and deletes it.
public struct ReadLog: Sendable {
    public static let variable = "MINUTES_READ_LOG"
    public let url: URL
    public init(url: URL) { self.url = url }

    /// Called as the server starts, so "read nothing" can be told from "nobody kept track".
    public func begin() {
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    }

    public func add(_ ids: [String]) {
        guard !ids.isEmpty, let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data((ids.joined(separator: "\n") + "\n").utf8))
    }

    /// The ids, each once; nil when the server never started. Deletes the file.
    public func take() -> [String]? {
        defer { try? FileManager.default.removeItem(at: url) }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return Array(Set(text.split(separator: "\n").map(String.init))).sorted()
    }
}

public struct AgentError: LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// One line of Claude Code's `--output-format stream-json`.
public enum ClaudeCodeOutput {
    public enum Line: Equatable {
        case events([AgentEvent])
        /// The final line: the answer, or an error to show.
        case result(Result<String, AgentError>)
    }

    public static func parse(_ line: String) -> Line {
        guard let d = jsonObject(line), let type = d["type"] as? String else { return .events([]) }
        switch type {
        case "stream_event":
            if let e = d["event"] as? [String: Any], e["type"] as? String == "content_block_delta",
               let delta = e["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let t = delta["text"] as? String {
                return .events([.text(t)])
            }
        case "assistant":
            let blocks = (d["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return .events(blocks.filter { $0["type"] as? String == "tool_use" }.map {
                .step(ChatPrompt.describe(tool: $0["name"] as? String ?? "", arguments: $0["input"] as? [String: Any] ?? [:]))
            })
        case "result":
            let result = d["result"] as? String ?? ""
            if d["is_error"] as? Bool == true {
                return .result(.failure(AgentError(result.isEmpty ? "Claude Code returned an error." : result)))
            }
            return .result(.success(result))
        default: break
        }
        return .events([])
    }
}

/// One line of `opencode run --format json`.
public enum OpencodeOutput {
    public static func parse(_ line: String) throws -> [AgentEvent] {
        guard let d = jsonObject(line), let type = d["type"] as? String else { return [] }
        let part = d["part"] as? [String: Any] ?? [:]
        switch type {
        case "text":
            if let t = part["text"] as? String, !t.isEmpty { return [.answer(t)] }
        case "tool_use":
            let state = part["state"] as? [String: Any] ?? [:]
            let calls = ((state["metadata"] as? [String: Any])?["metadata"] as? [String: Any])?["toolCalls"] as? [[String: Any]]
            if let calls, !calls.isEmpty {
                return calls.map { .step(ChatPrompt.describe(tool: $0["tool"] as? String ?? "", arguments: [:])) }
            }
            if let tool = part["tool"] as? String, tool != "execute" { // "execute" wraps the calls listed above
                return [.step(ChatPrompt.describe(tool: tool, arguments: state["input"] as? [String: Any] ?? [:]))]
            }
        case "error":
            let error = d["error"] as? [String: Any]
            let message = (error?["data"] as? [String: Any])?["message"] as? String ?? error?["message"] as? String
            throw AgentError(message ?? "opencode returned an error.")
        default: break
        }
        return []
    }
}

public enum CommandLineWords {
    /// Splits a command line into words, honouring '…' and "…" quotes. No other shell features.
    public static func split(_ s: String) -> [String] {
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

/// The local model server's address: only this Mac is allowed, since the point is that nothing leaves it.
public enum LocalAddress {
    public static let example = "http://localhost:11434/v1"

    public static func validated(_ s: String) throws -> URL {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host?.lowercased(), url.user == nil else {
            throw AgentError("The local server address isn't a valid URL, e.g. \(example).")
        }
        guard isThisMac(host) else {
            throw AgentError("Minutes only talks to a model server on this Mac (localhost). “\(host)” isn't allowed.")
        }
        return url
    }

    public static func isThisMac(_ host: String) -> Bool {
        let h = host.lowercased()
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(h) || h.hasSuffix(".localhost")
    }
}

/// Ollama also offers models that run on its own servers, through the same address on this Mac.
public enum CloudModel {
    /// Named as one: "gpt-oss:120b-cloud" or "kimi-k2:cloud" (Ollama's own rule).
    public static func isNamed(_ model: String) -> Bool {
        let parts = model.trimmingCharacters(in: .whitespaces).lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 1, let tag = parts.last, !tag.contains("/") else { return false }
        return tag == "cloud" || tag.hasSuffix("-cloud")
    }

    /// Whether Ollama's description of a model (from /api/show, or an entry of /api/tags) names a server it
    /// runs on. This also finds a cloud model that was copied to another name.
    public static func isDescribed(_ model: [String: Any]) -> Bool {
        (model["remote_host"] as? String)?.isEmpty == false
    }

    /// The models in an /api/tags answer that run elsewhere.
    public static func names(inTags data: Data) -> Set<String> {
        let models = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["models"] as? [[String: Any]] ?? []
        return Set(models.filter(isDescribed).flatMap { [$0["name"], $0["model"]].compactMap { $0 as? String } })
    }
}

/// Claude Desktop's `claude_desktop_config.json`, with Minutes' MCP server added.
public enum ClaudeDesktopConfig {
    /// The config with `mcpServers.minutes` set to `command`, everything else kept. Empty or missing data
    /// starts a new config; anything that isn't a JSON object is refused, so the user's file is never lost.
    public static func adding(command: String, to data: Data?) throws -> Data {
        var config: [String: Any] = [:]
        if let data, !data.isEmpty {
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw AgentError("Claude Desktop's config file isn't valid JSON, so it was left alone.")
            }
            config = obj
        }
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers["minutes"] = ["command": command]
        config["mcpServers"] = servers
        return try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

/// Decides when a call has started or ended from what's using the microphone, polled every couple of
/// seconds: two sightings in a row to start (brief mic checks don't count), four misses to end (a quick
/// mute-and-rejoin doesn't end it).
public struct CallTracker<Call: Equatable>: Sendable where Call: Sendable {
    public enum Change: Equatable { case started(Call), ended(Call) }

    public private(set) var current: Call?
    private var candidate: Call?
    private var seen = 0
    private var missed = 0
    let startAfter: Int
    let endAfter: Int

    public init(startAfter: Int = 2, endAfter: Int = 4) {
        self.startAfter = startAfter
        self.endAfter = endAfter
    }

    /// Feed one poll's result: the call apps using the mic, and those still playing sound. A call that's going
    /// on only ends when its own app does neither, so muting in an app that then lets go of the mic doesn't
    /// end it, and another app on the mic doesn't keep it going. Returns a change when there is one.
    public mutating func observe(_ onMic: [Call], playing: [Call] = []) -> Change? {
        if let current { return observe(onMic.contains(current) || playing.contains(current) ? current : nil) }
        return observe(onMic.first { $0 == candidate } ?? onMic.first)
    }

    mutating func observe(_ found: Call?) -> Change? {
        if let found {
            missed = 0
            guard current == nil else { return nil }
            seen = candidate == found ? seen + 1 : 1
            candidate = found
            guard seen >= startAfter else { return nil }
            current = found
            return .started(found)
        }
        seen = 0
        candidate = nil
        guard let c = current else { return nil }
        missed += 1
        guard missed >= endAfter else { return nil }
        current = nil
        missed = 0
        return .ended(c)
    }

    /// Detection was switched off. Not the same as a call ending, which can stop a recording.
    public mutating func reset() { self = CallTracker(startAfter: startAfter, endAfter: endAfter) }
}

func jsonObject(_ line: String) -> [String: Any]? {
    guard let d = line.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}
