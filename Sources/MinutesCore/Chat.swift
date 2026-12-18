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
    /// Ids of the meetings this answer draws on, directly or through earlier answers. Nil when not known.
    public var sources: [String]?
    /// Answered by a model on this Mac, so it isn't passed on to one elsewhere.
    public var stayedOnMac: Bool?

    /// Answers from before this was noted down still name their engine.
    var isLocal: Bool { stayedOnMac ?? (engine?.hasPrefix("Local model") ?? false) }

    public init(role: Role, text: String, steps: [String] = [], error: String? = nil, engine: String? = nil, createdAt: Date = Date(),
                sources: [String]? = nil, stayedOnMac: Bool? = nil) {
        self.sources = sources
        self.stayedOnMac = stayedOnMac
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

/// Which earlier turns of a chat may go along with a new question. Answers hold meeting text, so one is left
/// out, with its question, once a meeting it draws on is hidden or deleted, and one from a model on this Mac
/// isn't sent to a model elsewhere.
public struct ChatHistory: Sendable {
    public private(set) var messages: [ChatMessage] = []
    /// The meetings the kept answers draw on; nil when that isn't known for all of them.
    public private(set) var sources: Set<String>? = []
    public private(set) var leftOutHidden = false
    public private(set) var leftOutLocal = false

    public init(_ all: [ChatMessage], toThisMac: Bool, store: MeetingStore) {
        let folders = store.folders()
        func mayShare(_ id: String) -> Bool { store.meeting(id: id).map { !store.isHiddenFromClaude($0, folders: folders) } ?? false }
        let hidden = store.meetings().filter { store.isHiddenFromClaude($0, folders: folders) }
        var questions: [ChatMessage] = []
        for m in all {
            guard m.role == .assistant else {
                questions.append(m)
                continue
            }
            defer { questions = [] }
            if m.isLocal, !toThisMac {
                leftOutLocal = true
                continue
            }
            // Not known what it draws on: it could be any meeting there was at the time.
            let shareable = m.sources.map { $0.allSatisfy(mayShare) } ?? !hidden.contains { $0.startedAt < m.createdAt }
            guard shareable else {
                leftOutHidden = true
                continue
            }
            messages += questions + [m]
            // An answer that failed isn't passed on, so it doesn't matter what it read.
            guard m.error == nil, !m.text.isEmpty else { continue }
            sources = m.sources.flatMap { own in sources?.union(own) }
        }
        messages += questions
    }

    /// What the chat shows when something was left out.
    public var note: String? {
        switch (leftOutHidden, leftOutLocal) {
        case (true, true): "Left out earlier answers: some were about meetings now hidden from AI, some from your local model"
        case (true, false): "Left out earlier answers that may be about meetings now hidden from AI"
        case (false, true): "Left out earlier answers from your local model"
        case (false, false): nil
        }
    }
}

extension ChatContext {
    /// Why this chat can't be continued: what it's about is hidden from AI now, or gone. Nil when it can.
    public func unavailable(in store: MeetingStore) -> String? {
        switch kind {
        case .meeting:
            guard let m = store.meeting(id: ref) else { return "The meeting this chat is about isn't in Minutes any more. Start a new chat to ask about others." }
            return store.isHiddenFromClaude(m, folders: store.folders())
                ? "The meeting this chat is about is hidden from AI now. Start a new chat to ask about others." : nil
        case .folder:
            guard let f = store.meetingFolder(named: ref) else { return "The folder this chat is about isn't there any more, or has a new name. Start a new chat to ask about others." }
            return f.hiddenFromClaude ? "The folder this chat is about is hidden from AI now. Start a new chat to ask about others." : nil
        }
    }
}

/// The words every chat engine gets: who it's talking to, how to use the Minutes tools, and the conversation.
public enum ChatPrompt {
    public static let system = """
    You are the assistant inside Minutes, a private meeting recorder on the user's Mac. You answer questions \
    about the user's recorded meetings using the Minutes tools (list_folders, list_meetings, search_meetings, \
    get_meeting, read_folder). Always look meetings up with the tools rather than guessing. In transcripts \
    "Me" is the user; "Them", "Speaker 1", "Speaker 2" and names the user gave are the other people on the call. When a question names a folder, use read_folder \
    or search_meetings with that folder. Name the meetings you used (title and date) and quote the transcript \
    with timestamps when it helps. When you point at a moment in a transcript, make its timestamp a \
    link: [12:04](minutes://meeting/<meeting id>?t=12:04), using the meeting's id from get_meeting or \
    read_folder; the user can click it to jump there and play it. Keep answers short and in plain markdown. Only save a summary or title \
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

// MARK: - Saved prompts

/// A question the user asks often, picked with "/" in the question box.
public struct SavedPrompt: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var text: String

    public init(id: String = UUID().uuidString, title: String, text: String) {
        self.id = id
        self.title = title
        self.text = text
    }

    public static let builtIn: [SavedPrompt] = [
        SavedPrompt(id: "builtin-actions", title: "Action items",
                    text: "List the action items, with who owns each and any due date. Cite where each was agreed."),
        SavedPrompt(id: "builtin-decisions", title: "Decisions",
                    text: "What was decided? One line per decision, with a citation to where it was agreed."),
        SavedPrompt(id: "builtin-open", title: "Open questions",
                    text: "Which questions were raised but not answered? Cite where each came up."),
        SavedPrompt(id: "builtin-followup", title: "Follow-up email",
                    text: "Draft a short follow-up email to the other attendees: thanks, decisions, action items with owners, next steps. Plain text, ready to paste."),
        SavedPrompt(id: "builtin-brief", title: "Brief for someone who missed it",
                    text: "Write a five-bullet brief for someone who missed this: what it was about, what was decided, what they need to know or do."),
        SavedPrompt(id: "builtin-summary", title: "Summarize and save",
                    text: "Summarize this meeting: decisions, action items with owners, and open questions. Save the summary to Minutes."),
    ]

    /// Prompts whose title or text matches what's typed after "/", best first.
    public static func matching(_ query: String, in prompts: [SavedPrompt]) -> [SavedPrompt] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return prompts }
        let byTitle = prompts.filter { $0.title.localizedStandardContains(q) }
        let byText = prompts.filter { !byTitle.contains($0) && $0.text.localizedStandardContains(q) }
        return byTitle.sorted { a, b in
            a.title.lowercased().hasPrefix(q.lowercased()) && !b.title.lowercased().hasPrefix(q.lowercased())
        } + byText
    }
}

// MARK: - Citations

/// Links in answers that point at a moment in a meeting: `minutes://meeting/<id>?t=12:04`.
public enum Citation {
    public static let scheme = "minutes"

    public static func url(meetingID: String, time: TimeInterval) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "meeting"
        c.path = "/" + meetingID
        c.queryItems = [URLQueryItem(name: "t", value: TranscriptFormatter.timestamp(time))]
        return c.url
    }

    /// The meeting and time a citation link points at; nil for anything else.
    public static func parse(_ url: URL) -> (meetingID: String, time: TimeInterval)? {
        guard url.scheme == scheme, url.host == "meeting",
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let id = c.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !id.isEmpty, id.count <= 128, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        let t = c.queryItems?.first(where: { $0.name == "t" })?.value ?? "0"
        return (id, time(t) ?? 0)
    }

    /// "12:04", "1:02:03" or plain seconds ("724").
    static func time(_ s: String) -> TimeInterval? {
        let parts = s.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! }
    }
}
