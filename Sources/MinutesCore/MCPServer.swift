import Foundation

/// JSON-RPC handling for the stdio MCP server. One request in, at most one response out.
///
/// Privacy rules enforced here, not left to the AI client (Claude, Codex, Gemini, opencode, a local model…):
/// - The master switch (`SharedSettings.claudeAccess`) off → every tool call is refused.
/// - Meetings marked "Hide from AI", and every meeting in a folder marked so, are invisible: not listed, not
///   searchable, not readable, not writable. Hidden folders are invisible too.
/// - The AI can read folders but not create, rename, delete or move anything between them.
/// - Writes are limited to a meeting's title and its AI-written summary. Transcripts, the user's notes and audio
///   are never changed, and nothing can be deleted.
public final class MCPServer {
    public static let modernVersion = "2026-07-28"
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    /// The app's version (the server ships inside Minutes.app); "dev" when run outside the bundle.
    public static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    public static let instructions = """
    Minutes holds the user's recorded meetings, transcribed on their Mac. In transcripts, "Me" is the user \
    (their microphone) and everyone else comes from the computer's audio: "Them", or "Speaker 1", "Speaker 2"… \
    when Minutes told several people apart, or the names the user gave them. Each meeting lists its speakers. \
    Timestamps count from the start of the meeting. The user files meetings into folders by type \
    (for example "Sales calls" or "1:1s"); list_folders shows them. Use list_meetings or search_meetings to find a \
    meeting, then get_meeting to read it. For questions about a whole folder, use read_folder (summaries first; \
    add transcripts when the answer needs detail), or search_meetings with the folder argument. Quote the \
    transcript when answering, with timestamps. Only save a summary or title when the user asks for it.
    """

    let store: MeetingStore
    let now: () -> Date
    /// Links in a tool's answer came with 2025-06-18; an older client may not take one.
    private var takesLinks = true
    /// Told the ids of the meetings each answer reveals anything of, so Ask can leave an earlier answer out
    /// once a meeting it came from is hidden.
    public var onRead: (([String]) -> Void)?

    public init(store: MeetingStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    // MARK: Transport

    public func handle(line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            return encode(error(id: NSNull(), code: -32700, message: "Parse error"))
        }
        guard let msg = obj as? [String: Any] else {
            return encode(error(id: NSNull(), code: -32600, message: "Send one JSON-RPC message per line"))
        }
        guard let response = handle(message: msg) else { return nil }
        return encode(response)
    }

    public func handle(message m: [String: Any]) -> [String: Any]? {
        let id = m["id"]
        let hasID = id != nil && !(id is NSNull)
        guard let method = m["method"] as? String else {
            // a response to something we never asked, or junk
            return hasID ? error(id: id!, code: -32600, message: "Invalid request") : nil
        }
        guard hasID, let id else { return nil } // notifications: initialized, cancelled…

        let params = m["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any]
        var modern = false
        if let v = meta?["io.modelcontextprotocol/protocolVersion"] as? String {
            guard v == Self.modernVersion else {
                return error(id: id, code: -32022, message: "Unsupported protocol version",
                             data: ["supported": supportedVersions, "requested": v])
            }
            modern = true
        }

        var result: [String: Any]
        switch method {
        case "initialize" where !modern:
            let asked = params["protocolVersion"] as? String ?? ""
            takesLinks = !["2025-03-26", "2024-11-05"].contains(asked)
            result = [
                "protocolVersion": Self.legacyVersions.contains(asked) ? asked : Self.legacyVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": serverInfo,
                "instructions": Self.instructions,
            ]
        case "server/discover":
            result = ["supportedVersions": supportedVersions, "capabilities": ["tools": [String: Any]()],
                      "instructions": Self.instructions]
            if modern { result["ttlMs"] = 3_600_000; result["cacheScope"] = "public" }
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": Self.tools]
            if modern { result["ttlMs"] = 60_000; result["cacheScope"] = "private" }
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            // An unknown tool is a protocol error. Everything else that goes wrong (a missing argument, a meeting
            // that isn't there) is a tool result with isError, so the AI reads it and can correct itself.
            guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
                return error(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            let out = run(name, args)
            let links = modern || takesLinks ? out.links : []
            result = ["content": [["type": "text", "text": out.text]] + links, "isError": out.isError]
        default:
            return error(id: id, code: -32601, message: "Method not found: \(method)")
        }
        if modern {
            result["resultType"] = "complete"
            result["_meta"] = ["io.modelcontextprotocol/serverInfo": serverInfo]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    var supportedVersions: [String] { [Self.modernVersion] + Self.legacyVersions }
    var serverInfo: [String: Any] { ["name": "minutes", "title": "Minutes", "version": Self.version] }

    func error(id: Any, code: Int, message: String, data: [String: Any]? = nil) -> [String: Any] {
        var e: [String: Any] = ["code": code, "message": message]
        if let data { e["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": e]
    }

    func encode(_ obj: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Tools

    struct ToolError: Error { var message: String }
    struct Output { var text: String; var isError = false; var links: [[String: Any]] = [] }

    static let folderArg: [String: Any] = [
        "type": "string",
        "description": "Only meetings in this folder (name from list_folders, any case). \"Unfiled\" means meetings in no folder.",
    ]

    public static let tools: [[String: Any]] = [
        [
            "name": "list_folders",
            "title": "List folders",
            "description": "List the folders the user groups meetings into, with how many meetings each holds and the newest meeting's date.",
            "inputSchema": ["type": "object", "properties": [String: Any](), "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "read_folder",
            "title": "Read a folder",
            "description": "Read the meetings in one folder at once, newest first, as markdown, to answer questions across them. Default sections: summary and notes; add transcript when you need what was actually said. Long folders are cut off with a note saying how many meetings were left out.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "folder": folderArg,
                    "sections": [
                        "type": "array",
                        "items": ["type": "string", "enum": ["summary", "notes", "transcript"]],
                        "description": "Which parts of each meeting to include. Default: summary and notes.",
                    ],
                    "from": ["type": "string", "description": "Earliest day to include, YYYY-MM-DD (local time)."],
                    "to": ["type": "string", "description": "Last day to include, YYYY-MM-DD (local time)."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "Max meetings. Default 25."],
                ],
                "required": ["folder"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "list_meetings",
            "title": "List meetings",
            "description": "List recorded meetings, newest first, with id, title, folder, date, length and whether a summary exists.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "folder": folderArg,
                    "from": ["type": "string", "description": "Earliest day to include, YYYY-MM-DD (local time)."],
                    "to": ["type": "string", "description": "Last day to include, YYYY-MM-DD (local time)."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200, "description": "Default 20."],
                ],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_meeting",
            "title": "Read a meeting",
            "description": "Read one meeting as markdown: summary, the user's notes and the full transcript. Use id \"latest\" for the most recent meeting.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Meeting id from list_meetings or search_meetings, or \"latest\"."],
                    "sections": [
                        "type": "array",
                        "items": ["type": "string", "enum": ["summary", "notes", "transcript"]],
                        "description": "Which parts to include. Default: all.",
                    ],
                ],
                "required": ["id"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "search_meetings",
            "title": "Search meetings",
            "description": "Find meetings whose title, summary, notes or transcript contain all the words of the query (case- and accent-insensitive). Returns matching lines with timestamps.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Words to look for."],
                    "folder": folderArg,
                    "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "Max meetings. Default 10."],
                ],
                "required": ["query"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "save_summary",
            "title": "Save a summary",
            "description": "Save a markdown summary for a meeting; the Minutes app shows it on the meeting's Summary tab. Replaces any earlier summary. Never changes the transcript or the user's notes. Only use when the user asks.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string"],
                    "summary": ["type": "string", "description": "Markdown. Headings, bullet lists and **bold** render in the app."],
                ],
                "required": ["id", "summary"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ],
        [
            "name": "set_meeting_title",
            "title": "Rename a meeting",
            "description": "Give a meeting a better title. Only use when the user asks.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string"],
                    "title": ["type": "string", "maxLength": 200],
                ],
                "required": ["id", "title"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ],
    ]

    /// Runs a tool in-process (the in-app chat with a local model uses this). Same rules as over MCP.
    public func callTool(_ name: String, arguments: [String: Any]) -> (text: String, isError: Bool) {
        let out = run(name, arguments)
        return (out.text, out.isError)
    }

    private func run(_ name: String, _ arguments: [String: Any]) -> Output {
        do {
            return try call(name, arguments)
        } catch let e as ToolError {
            return Output(text: e.message, isError: true)
        } catch {
            return Output(text: error.localizedDescription, isError: true)
        }
    }

    func call(_ name: String, _ args: [String: Any]) throws -> Output {
        guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
            throw ToolError(message: "Unknown tool: \(name)")
        }
        guard store.loadSettings().claudeAccess else {
            return Output(text: "AI access is turned off in the Minutes app (Settings → AI). Ask the user to turn it on if they want you to read their meetings.", isError: true)
        }
        switch name {
        case "list_folders": return listFolders()
        case "read_folder": return try readFolder(args)
        case "list_meetings": return try listMeetings(args)
        case "get_meeting": return try getMeeting(args)
        case "search_meetings": return try searchMeetings(args)
        case "save_summary": return try saveSummary(args)
        case "set_meeting_title": return try setTitle(args)
        default: throw ToolError(message: "Unknown tool: \(name)")
        }
    }

    var visibleMeetings: [Meeting] { store.meetings(in: .all, includeHidden: false) }
    var visibleFolders: [MeetingFolder] { store.folders().filter { !$0.hiddenFromClaude } }

    /// Resolves the optional `folder` argument. Hidden and missing folders give the same answer.
    func scope(_ args: [String: Any], required: Bool = false) throws -> FolderScope {
        guard let raw = (args["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            if required { throw ToolError(message: "Missing folder. Use list_folders to see the folder names.") }
            return .all
        }
        if MeetingStore.fold(raw) == "unfiled" { return .unfiled }
        let key = MeetingStore.fold(raw)
        guard let f = visibleFolders.first(where: { MeetingStore.fold($0.name) == key || $0.id == raw }) else {
            throw ToolError(message: "No folder named “\(raw)”. Use list_folders to see the folder names.")
        }
        return .folder(f.id)
    }

    func folderName(of m: Meeting) -> String {
        store.folder(of: m, in: store.folders())?.name ?? "Unfiled"
    }

    func dateRange(_ args: [String: Any]) throws -> (Date?, Date?) {
        let cal = Calendar.current
        var from: Date?, to: Date?
        if let s = args["from"] as? String {
            guard let d = Self.day(s) else { throw ToolError(message: "from must be YYYY-MM-DD") }
            from = cal.startOfDay(for: d)
        }
        if let s = args["to"] as? String {
            guard let d = Self.day(s) else { throw ToolError(message: "to must be YYYY-MM-DD") }
            to = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: d))
        }
        return (from, to)
    }

    func listFolders() -> Output {
        let meetings = visibleMeetings
        let folders = store.folders()
        var lines: [String] = []
        for f in visibleFolders {
            let inside = meetings.filter { $0.folderID == f.id }
            var line = "- \(f.name): \(inside.count) meeting\(inside.count == 1 ? "" : "s")"
            if let newest = inside.first { line += ", newest \(TranscriptFormatter.dateLine(newest))" }
            lines.append(line)
        }
        let unfiled = meetings.filter { store.folder(of: $0, in: folders) == nil }
        if !unfiled.isEmpty { lines.append("- Unfiled: \(unfiled.count) meeting\(unfiled.count == 1 ? "" : "s") in no folder") }
        guard !lines.isEmpty else { return Output(text: "There are no folders or meetings yet.") }
        return Output(text: (visibleFolders.isEmpty ? "The user hasn't made any folders yet.\n" : "Folders:\n") + lines.joined(separator: "\n"))
    }

    /// Roughly 100k tokens of text; beyond this read_folder stops and says what it left out.
    static let readFolderBudget = 400_000

    func readFolder(_ args: [String: Any]) throws -> Output {
        let scope = try scope(args, required: true)
        let (from, to) = try dateRange(args)
        let limit = min(max(intArg(args["limit"]) ?? 25, 1), 100)
        var sections: Set<TranscriptFormatter.Section> = [.summary, .notes]
        if let list = args["sections"] as? [String], !list.isEmpty {
            sections = Set(list.compactMap(TranscriptFormatter.Section.init(rawValue:)))
            if sections.isEmpty { throw ToolError(message: "sections may contain summary, notes and transcript") }
        }
        let name: String
        switch scope {
        case .folder(let id): name = store.meetingFolder(id: id)?.name ?? "Folder"
        default: name = "Unfiled"
        }
        let all = store.meetings(in: scope, includeHidden: false).filter { m in
            (from.map { m.startedAt >= $0 } ?? true) && (to.map { m.startedAt < $0 } ?? true)
        }
        onRead?(all.prefix(limit).map(\.id))
        guard !all.isEmpty else { return Output(text: "No meetings in \(name)\(from != nil || to != nil ? " in that date range" : "").") }
        var out = "# \(name)\n\n\(all.count) meeting\(all.count == 1 ? "" : "s"), newest first.\n"
        var included = 0
        for m in all.prefix(limit) {
            let part = "\n" + TranscriptFormatter.markdown(meeting: m, segments: store.transcript(id: m.id),
                                                            notes: store.notes(id: m.id), summary: store.summary(id: m.id),
                                                            sections: sections, folder: name, headingLevel: 2,
                                                            chapters: store.chapters(id: m.id))
            if included > 0 && out.utf8.count + part.utf8.count > Self.readFolderBudget { break }
            out += part
            included += 1
        }
        if included < all.count {
            out += "\n---\n\(all.count - included) older meeting\(all.count - included == 1 ? " was" : "s were") left out"
            out += included < min(limit, all.count)
                ? " to keep this readable. Ask for fewer sections, a date range, or read single meetings with get_meeting."
                : ". Raise limit or use a date range to see them."
        }
        return Output(text: out)
    }

    /// Looks up a visible meeting. Hidden and missing meetings give the same answer.
    func visibleMeeting(_ args: [String: Any]) throws -> Meeting {
        guard let id = (args["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty else {
            throw ToolError(message: "Missing id")
        }
        if id == "latest" {
            guard let m = visibleMeetings.first else { throw ToolError(message: "There are no meetings yet.") }
            onRead?([m.id])
            return m
        }
        guard MeetingStore.isValidID(id), let m = store.meeting(id: id),
              !store.isHiddenFromClaude(m, folders: store.folders()) else {
            throw ToolError(message: "No meeting with id \(id). Use list_meetings or search_meetings to find ids.")
        }
        onRead?([m.id])
        return m
    }

    func listMeetings(_ args: [String: Any]) throws -> Output {
        let limit = min(max(intArg(args["limit"]) ?? 20, 1), 200)
        let scope = try scope(args)
        let (from, to) = try dateRange(args)
        let all = store.meetings(in: scope, includeHidden: false).filter { m in
            (from.map { m.startedAt >= $0 } ?? true) && (to.map { m.startedAt < $0 } ?? true)
        }
        guard !all.isEmpty else { return Output(text: "No meetings found.") }
        let shown = all.prefix(limit)
        onRead?(shown.map(\.id))
        var lines = ["\(all.count) meeting\(all.count == 1 ? "" : "s")\(all.count > shown.count ? ", newest \(shown.count) shown" : ""):"]
        for m in shown {
            let segs = store.transcript(id: m.id)
            var parts = [TranscriptFormatter.dateLine(m), "\(TranscriptFormatter.wordCount(segs)) words"]
            if m.endedAt == nil { parts.append("still recording") }
            parts.append(store.summary(id: m.id) == nil ? "no summary" : "has summary")
            lines.append("- `\(m.id)` — \(m.title) — \(folderName(of: m)) — " + parts.joined(separator: ", "))
        }
        return Output(text: lines.joined(separator: "\n"))
    }

    func getMeeting(_ args: [String: Any]) throws -> Output {
        let m = try visibleMeeting(args)
        var sections = Set(TranscriptFormatter.Section.allCases)
        if let list = args["sections"] as? [String], !list.isEmpty {
            sections = Set(list.compactMap(TranscriptFormatter.Section.init(rawValue:)))
            if sections.isEmpty { throw ToolError(message: "sections may contain summary, notes and transcript") }
        }
        let text = TranscriptFormatter.markdown(meeting: m, segments: store.transcript(id: m.id),
                                                notes: store.notes(id: m.id), summary: store.summary(id: m.id),
                                                sections: sections, folder: folderName(of: m),
                                                chapters: store.chapters(id: m.id))
        return Output(text: text)
    }

    func searchMeetings(_ args: [String: Any]) throws -> Output {
        guard let q = args["query"] as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ToolError(message: "Missing query")
        }
        let limit = min(max(intArg(args["limit"]) ?? 10, 1), 50)
        let results = store.search(q, includeHidden: false, in: try scope(args), maxHitsPerMeeting: .max)
        guard !results.isEmpty else { return Output(text: "No meetings mention “\(q)”.") }
        onRead?(results.prefix(limit).map(\.meeting.id))
        var out: [String] = []
        for r in results.prefix(limit) {
            out.append("### \(r.meeting.title) (`\(r.meeting.id)`, \(folderName(of: r.meeting)), \(TranscriptFormatter.dateLine(r.meeting)))")
            for h in r.hits.prefix(5) {
                switch h.place {
                case .transcript:
                    out.append("- [\(TranscriptFormatter.timestamp(h.time ?? 0))] \(h.who ?? h.speaker?.label ?? ""): \(h.snippet)")
                default:
                    out.append("- (\(h.place.rawValue)) \(h.snippet)")
                }
            }
            out.append("")
        }
        if results.count > limit { out.append("…and \(results.count - limit) more meetings.") }
        return Output(text: out.joined(separator: "\n"), links: results.prefix(limit).map(Self.link))
    }

    /// Opens the meeting in Minutes, where the words were said if they were.
    static func link(_ r: MeetingStore.SearchResult) -> [String: Any] {
        let hit = r.hits.first { $0.place == .transcript } ?? r.hits.first { $0.place != .title }
        var l: [String: Any] = [
            "type": "resource_link", "uri": Citation.url(meetingID: r.meeting.id, time: hit?.time ?? 0)?.absoluteString ?? "",
            "name": r.meeting.id, "title": r.meeting.title, "mimeType": "text/markdown",
            "annotations": ["lastModified": r.meeting.startedAt.formatted(.iso8601)],
        ]
        if let hit { l["description"] = hit.snippet }
        return l
    }

    func saveSummary(_ args: [String: Any]) throws -> Output {
        let m = try visibleMeeting(args)
        guard let s = args["summary"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError(message: "Missing summary")
        }
        guard s.utf8.count <= 200_000 else { throw ToolError(message: "Summary is too long") }
        try store.saveSummary(s, id: m.id)
        return Output(text: "Saved the summary for “\(m.title)”. It shows in the Minutes app.")
    }

    func setTitle(_ args: [String: Any]) throws -> Output {
        let m = try visibleMeeting(args)
        let title = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard !title.isEmpty, title.count <= 200 else { throw ToolError(message: "title must be 1–200 characters") }
        try store.updateMeeting(id: m.id) { $0.title = title } // only the title: the user may be hiding it right now
        return Output(text: "Renamed `\(m.id)` to “\(title)”.")
    }

    // MARK: Helpers

    func intArg(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return d.isFinite ? Int(min(max(d, -1e9), 1e9)) : nil } // Int(1e30) would crash
        if let s = v as? String { return Int(s) }
        return nil
    }

    static func day(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }
}
