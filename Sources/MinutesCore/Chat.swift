import Foundation

/// One message in an in-app chat about meetings.
public struct ChatMessage: Codable, Identifiable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public var id: String
    public var role: Role
    public var text: String
    /// What the assistant did on the way ("Searched meetings for “launch”"), shown small above its answer.
    public var steps: [String]
    public var error: String?
    /// Which engine answered (a display name like "Claude Code"), so old answers stay attributed.
    public var engine: String?
    public var createdAt: Date

    public init(role: Role, text: String, steps: [String] = [], error: String? = nil, engine: String? = nil, createdAt: Date = Date()) {
        self.id = UUID().uuidString.lowercased()
        self.role = role
        self.text = text
        self.steps = steps
        self.error = error
        self.engine = engine
        self.createdAt = createdAt
    }
}

/// What a chat is about, when it was started from a meeting or a folder.
public struct ChatContext: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case meeting, folder }
    public var kind: Kind
    /// Meeting id, or folder name (the tools address folders by name).
    public var ref: String
    /// What the user sees: the meeting's title and date, or the folder's name.
    public var label: String

    public init(kind: Kind, ref: String, label: String) {
        self.kind = kind
        self.ref = ref
        self.label = label
    }
}

public struct Chat: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var context: ChatContext?
    public var createdAt: Date
    public var updatedAt: Date
    public var messages: [ChatMessage]

    public init(title: String = "New Chat", context: ChatContext? = nil, createdAt: Date = Date()) {
        self.id = UUID().uuidString.lowercased()
        self.title = title
        self.context = context
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.messages = []
    }

    /// A short title from the first question.
    public static func title(from question: String) -> String {
        let line = question.split(whereSeparator: \.isNewline).first.map(String.init) ?? question
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "New Chat" }
        return t.count > 60 ? String(t.prefix(57)).trimmingCharacters(in: .whitespaces) + "…" : t
    }
}

/// Chats live next to the meetings, owner-only, one JSON file each: `Chats/<id>.json`.
public struct ChatStore: Sendable {
    public let dir: URL

    public init(root: URL) {
        dir = root.appendingPathComponent("Chats", isDirectory: true)
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    public func chats() -> [Chat] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(Chat.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func save(_ chat: Chat) throws {
        guard Self.validID(chat.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = dir.appendingPathComponent("\(chat.id).json")
        try enc.encode(chat).write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Deleting a chat removes its file outright: it only holds answers that can be asked again.
    public func delete(id: String) throws {
        guard Self.validID(id) else { return }
        let url = dir.appendingPathComponent("\(id).json")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// The words every chat engine gets: who it's talking to, how to use the Minutes tools, and the conversation.
public enum ChatPrompt {
    public static let system = """
    You are the assistant inside Minutes, a private meeting recorder on the user's Mac. You answer questions \
    about the user's recorded meetings using the Minutes tools (list_folders, list_meetings, search_meetings, \
    get_meeting, read_folder). Always look meetings up with the tools rather than guessing. In transcripts \
    "Me" is the user and "Them" is everyone else on the call. When a question names a folder, use read_folder \
    or search_meetings with that folder. Name the meetings you used (title and date) and quote the transcript \
    with timestamps when it helps. Keep answers short and in plain markdown. Only save a summary or title \
    when the user asks you to. If a meeting can't be found it may be hidden from AI; say so rather than invent it.
    """

    /// One self-contained prompt: earlier turns (text only) and the new question. Every engine runs
    /// statelessly, so nothing about the chat is kept by the agent's own session history.
    public static func prompt(history: [ChatMessage], question: String, context: ChatContext? = nil,
                              maxHistoryCharacters: Int = 24_000) -> String {
        let body = conversation(history: history, question: question, maxHistoryCharacters: maxHistoryCharacters)
        switch context?.kind {
        case .meeting?:
            return "This chat is about one meeting: “\(context!.label)” (id \(context!.ref)). Read it with get_meeting before answering, and answer about that meeting unless the user asks otherwise.\n\n" + body
        case .folder?:
            return "This chat is about the folder “\(context!.ref)”. Use read_folder or search_meetings with that folder, and answer about its meetings unless the user asks otherwise.\n\n" + body
        case nil:
            return body
        }
    }

    private static func conversation(history: [ChatMessage], question: String, maxHistoryCharacters: Int) -> String {
        var turns: [String] = []
        var used = 0
        for m in history.reversed() where m.error == nil && !m.text.isEmpty {
            let line = (m.role == .user ? "User: " : "Assistant: ") + m.text
            if used + line.count > maxHistoryCharacters { break }
            used += line.count
            turns.insert(line, at: 0)
        }
        guard !turns.isEmpty else { return question }
        return """
        Conversation so far:

        \(turns.joined(separator: "\n\n"))

        New question from the user:

        \(question)
        """
    }

    /// A short human description of a tool call, for the steps line above an answer.
    public static func describe(tool: String, arguments: [String: Any]) -> String {
        let base = tool.replacingOccurrences(of: "mcp__minutes__", with: "")
            .replacingOccurrences(of: "minutes_", with: "")
            .replacingOccurrences(of: "minutes.", with: "")
        let folder = (arguments["folder"] as? String).map { " in “\($0)”" } ?? ""
        switch base {
        case "list_folders": return "Listed folders"
        case "read_folder": return "Read folder “\(arguments["folder"] as? String ?? "?")”"
        case "list_meetings": return "Listed meetings" + folder
        case "get_meeting":
            let id = arguments["id"] as? String ?? ""
            return id == "latest" ? "Read the latest meeting" : "Read a meeting"
        case "search_meetings": return "Searched for “\(arguments["query"] as? String ?? "")”" + folder
        case "save_summary": return "Saved a summary"
        case "set_meeting_title": return "Renamed a meeting"
        default: return "Used \(base)"
        }
    }
}
