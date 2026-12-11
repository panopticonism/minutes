import Foundation

/// Meetings on disk, one folder each:
///
///     ~/Library/Application Support/Minutes/
///       settings.json
///       Meetings/2026-12-11-143005/
///         meeting.json     metadata
///         transcript.json  [Segment]
///         notes.md         the user's own notes
///         summary.md       written by Claude through MCP (optional)
///         me.m4a, them.m4a only if "Keep audio" is on
///
/// Folders are created owner-only (0700).
public final class MeetingStore: @unchecked Sendable {
    public let root: URL
    public var meetingsDir: URL { root.appendingPathComponent("Meetings", isDirectory: true) }
    private let fm = FileManager.default

    public static var defaultRoot: URL {
        if let dir = ProcessInfo.processInfo.environment["MINUTES_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Minutes", isDirectory: true)
    }

    public init(root: URL = MeetingStore.defaultRoot) {
        self.root = root
    }

    // MARK: Paths

    /// A meeting id is a single, plain path component. Anything else (slashes, `..`, hidden names) is rejected,
    /// so ids that come from Claude can never point outside the meetings folder.
    public static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, !id.hasPrefix("."), !id.contains("..") else { return false }
        return id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
            && id.unicodeScalars.allSatisfy { $0.isASCII }
    }

    public func folder(for id: String) throws -> URL {
        guard Self.isValidID(id) else { throw StoreError.invalidID(id) }
        return meetingsDir.appendingPathComponent(id, isDirectory: true)
    }

    public func audioURL(for id: String, speaker: Speaker) throws -> URL {
        try folder(for: id).appendingPathComponent("\(speaker.rawValue).m4a")
    }

    public func ensureDirectories() throws {
        for dir in [root, meetingsDir] where !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    // MARK: Meetings

    public func createMeeting(startedAt: Date = Date(), title: String? = nil) throws -> Meeting {
        try ensureDirectories()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = f.string(from: startedAt)
        var id = base
        var n = 2
        while fm.fileExists(atPath: try folder(for: id).path) {
            id = "\(base)-\(n)"
            n += 1
        }
        try fm.createDirectory(at: try folder(for: id), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let meeting = Meeting(id: id, title: title ?? Self.defaultTitle(for: startedAt), startedAt: startedAt)
        try save(meeting)
        return meeting
    }

    public static func defaultTitle(for date: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEdMMMHHmm")
        return "Meeting, \(f.string(from: date))"
    }

    /// All meetings, newest first. Folders without a readable meeting.json are skipped.
    public func meetings() -> [Meeting] {
        guard let names = try? fm.contentsOfDirectory(atPath: meetingsDir.path) else { return [] }
        return names.compactMap { meeting(id: $0) }.sorted { $0.startedAt > $1.startedAt }
    }

    public func meeting(id: String) -> Meeting? {
        guard let url = try? folder(for: id).appendingPathComponent("meeting.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(Meeting.self, from: data)
    }

    public func save(_ meeting: Meeting) throws {
        let data = try Self.encoder.encode(meeting)
        try write(data, to: folder(for: meeting.id).appendingPathComponent("meeting.json"))
    }

    /// Moves the meeting's folder to the Trash (recoverable), never a hard delete.
    public func trash(id: String) throws {
        try fm.trashItem(at: folder(for: id), resultingItemURL: nil)
    }

    // MARK: Contents

    public func transcript(id: String) -> [Segment] {
        guard let url = try? folder(for: id).appendingPathComponent("transcript.json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decoder.decode([Segment].self, from: data)) ?? []
    }

    public func saveTranscript(_ segments: [Segment], id: String) throws {
        try write(Self.encoder.encode(segments), to: folder(for: id).appendingPathComponent("transcript.json"))
    }

    public func notes(id: String) -> String {
        guard let url = try? folder(for: id).appendingPathComponent("notes.md") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    public func saveNotes(_ notes: String, id: String) throws {
        try write(Data(notes.utf8), to: folder(for: id).appendingPathComponent("notes.md"))
    }

    public func summary(id: String) -> String? {
        guard let url = try? folder(for: id).appendingPathComponent("summary.md"),
              let s = try? String(contentsOf: url, encoding: .utf8),
              !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    public func saveSummary(_ summary: String, id: String) throws {
        try write(Data(summary.utf8), to: folder(for: id).appendingPathComponent("summary.md"))
    }

    // MARK: Settings

    public var settingsURL: URL { root.appendingPathComponent("settings.json") }

    public func loadSettings() -> SharedSettings {
        guard let data = try? Data(contentsOf: settingsURL) else { return SharedSettings() }
        return (try? Self.decoder.decode(SharedSettings.self, from: data)) ?? SharedSettings()
    }

    public func saveSettings(_ settings: SharedSettings) throws {
        try ensureDirectories()
        try write(Self.encoder.encode(settings), to: settingsURL)
    }

    // MARK: Search

    public struct Hit: Sendable, Hashable {
        public enum Place: String, Sendable { case title, summary, notes, transcript }
        public var place: Place
        public var speaker: Speaker?
        public var time: TimeInterval?
        public var snippet: String
    }

    public struct SearchResult: Sendable {
        public var meeting: Meeting
        public var hits: [Hit]
    }

    /// Case- and accent-insensitive: a line matches when it contains every word of the query.
    public func search(_ query: String, includeHidden: Bool, maxHitsPerMeeting: Int = 5) -> [SearchResult] {
        let terms = query.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }.filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }
        func matches(_ text: String) -> Bool {
            let t = Self.fold(text)
            return terms.allSatisfy { t.contains($0) }
        }
        var results: [SearchResult] = []
        for m in meetings() where includeHidden || !m.hiddenFromClaude {
            var hits: [Hit] = []
            if matches(m.title) { hits.append(Hit(place: .title, snippet: m.title)) }
            if let s = summary(id: m.id) {
                for line in s.split(separator: "\n") where matches(String(line)) {
                    hits.append(Hit(place: .summary, snippet: String(line)))
                }
            }
            for line in notes(id: m.id).split(separator: "\n") where matches(String(line)) {
                hits.append(Hit(place: .notes, snippet: String(line)))
            }
            for seg in transcript(id: m.id) where matches(seg.text) {
                hits.append(Hit(place: .transcript, speaker: seg.speaker, time: seg.start, snippet: seg.text))
            }
            if !hits.isEmpty { results.append(SearchResult(meeting: m, hits: Array(hits.prefix(maxHitsPerMeeting)))) }
        }
        return results
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    // MARK: Helpers

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

public enum StoreError: LocalizedError {
    case invalidID(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID(let id): "“\(id)” is not a valid meeting id."
        }
    }
}
