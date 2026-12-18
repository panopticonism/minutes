import Foundation

/// Meetings on disk, one folder each:
///
///     ~/Library/Application Support/Minutes/
///       settings.json
///       folders.json       [MeetingFolder]; meetings point at one by `folderID`
///       folders-backup.json  the same list, used when the first can't be read
///       Meetings/2026-12-11-143005/
///         meeting.json     metadata
///         transcript.json  [Segment]
///         notes.md         the user's own notes
///         summary.md       written by an AI through MCP (optional)
///         me.m4a, them.m4a only if "Keep audio" is on
///         me.aac, them.aac  while recording: readable even if Minutes is cut off (see `LiveAudio`)
///         echoes.json      microphone lines left out because they repeated the speakers (optional)
///         recording.lock   held by the copy of Minutes that's recording it
///         them-original.m4a  as first saved, if its speed had to be repaired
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
    /// so ids that come from an AI client can never point outside the meetings folder.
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

    /// The sides whose audio was kept, and where it is.
    public func audioFiles(for id: String) -> [Speaker: URL] {
        var files: [Speaker: URL] = [:]
        for s in Speaker.allCases {
            if let url = try? audioURL(for: id, speaker: s), fm.fileExists(atPath: url.path) { files[s] = url }
        }
        return files
    }

    /// Where a side's audio is written while recording, in a format that can be read back however it ends.
    public func liveAudioURL(for id: String, speaker: Speaker) throws -> URL {
        try folder(for: id).appendingPathComponent("\(speaker.rawValue).aac")
    }

    /// Audio still in its recording format: being recorded, or left when Minutes was cut off.
    public func liveAudioFiles(for id: String) -> [Speaker: URL] {
        var files: [Speaker: URL] = [:]
        for s in Speaker.allCases {
            if let url = try? liveAudioURL(for: id, speaker: s), fm.fileExists(atPath: url.path) { files[s] = url }
        }
        return files
    }

    /// Puts repaired audio in place of a side's file. The original stays next to it as `them-original.m4a`.
    public func replaceAudio(for id: String, speaker: Speaker, with repaired: URL) throws {
        let current = try audioURL(for: id, speaker: speaker)
        let original = try folder(for: id).appendingPathComponent("\(speaker.rawValue)-original.m4a")
        if fm.fileExists(atPath: original.path) {
            try fm.removeItem(at: current) // repaired before: the original is already kept
        } else {
            try fm.moveItem(at: current, to: original)
        }
        try fm.moveItem(at: repaired, to: current)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: current.path)
    }

    public func ensureDirectories() throws {
        for dir in [root, meetingsDir] where !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    // MARK: Meetings

    public func createMeeting(startedAt: Date = Date(), title: String? = nil, folderID: String? = nil) throws -> Meeting {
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
        let meeting = Meeting(id: id, title: title ?? Self.defaultTitle(for: startedAt), startedAt: startedAt, folderID: folderID)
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

    /// Changes a meeting as it is on disk right now and saves it, so edits made elsewhere in the meantime
    /// (the AI renaming it over MCP, the app filing it) aren't overwritten by an older copy. Returns the result.
    @discardableResult
    public func updateMeeting(id: String, _ change: (inout Meeting) -> Void) throws -> Meeting {
        _ = try folder(for: id) // an invalid id says so, rather than "not found"
        // The app and the MCP server both change meetings: one at a time, or the later save undoes the other's.
        let lock = FileLock(root.appendingPathComponent("changes.lock"), wait: true)
        defer { withExtendedLifetime(lock) {} }
        guard var m = meeting(id: id) else { throw StoreError.notFound(id) }
        change(&m)
        try save(m)
        return m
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

    /// With no settings file yet, the defaults. A file that's there but can't be read may have said that AI
    /// access is off, so then it is.
    public func loadSettings() -> SharedSettings {
        do { return try Self.decoder.decode(SharedSettings.self, from: Data(contentsOf: settingsURL)) }
        catch CocoaError.fileReadNoSuchFile { return SharedSettings() }
        catch { return SharedSettings(claudeAccess: false) }
    }

    /// False when there's a settings file that can't be read.
    public var settingsAreReadable: Bool {
        guard fm.fileExists(atPath: settingsURL.path) else { return true }
        return (try? Self.decoder.decode(SharedSettings.self, from: Data(contentsOf: settingsURL))) != nil
    }

    public func saveSettings(_ settings: SharedSettings) throws {
        try ensureDirectories()
        try write(Self.encoder.encode(settings), to: settingsURL)
    }

    // MARK: Folders

    public var foldersURL: URL { root.appendingPathComponent("folders.json") }

    /// Names that would be confusing next to the app's own rows (and to the AI, which addresses folders by name).
    public static let reservedFolderNames = ["unfiled", "all meetings", "all"]

    var foldersBackupURL: URL { root.appendingPathComponent("folders-backup.json") }

    /// All folders, sorted by name the way Finder sorts. None when the list can't be read; every meeting that
    /// was in one is then hidden from AI (see `isHiddenFromClaude`).
    public func folders() -> [MeetingFolder] { (try? readFolders()) ?? [] }

    /// Throws when there is a list of folders but it can't be read, so it's never replaced by a shorter one.
    func readFolders() throws -> [MeetingFolder] {
        for url in [foldersURL, foldersBackupURL] {
            if let data = try? Data(contentsOf: url), let list = try? Self.decoder.decode([MeetingFolder].self, from: data) {
                return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        guard !fm.fileExists(atPath: foldersURL.path), !fm.fileExists(atPath: foldersBackupURL.path) else {
            throw StoreError.foldersUnreadable
        }
        return []
    }

    public var foldersAreReadable: Bool { (try? readFolders()) != nil }

    public func saveFolders(_ folders: [MeetingFolder]) throws {
        try ensureDirectories()
        let data = try Self.encoder.encode(folders)
        try write(data, to: foldersURL)
        try write(data, to: foldersBackupURL)
    }

    /// Makes the second copy for a list saved before there was one.
    public func backUpFolders() {
        guard !fm.fileExists(atPath: foldersBackupURL.path), let data = try? Data(contentsOf: foldersURL),
              (try? Self.decoder.decode([MeetingFolder].self, from: data)) != nil else { return }
        try? write(data, to: foldersBackupURL)
    }

    public func meetingFolder(id: String) -> MeetingFolder? { folders().first { $0.id == id } }

    /// Case- and accent-insensitive lookup by name.
    public func meetingFolder(named name: String) -> MeetingFolder? {
        let key = Self.fold(name.trimmingCharacters(in: .whitespacesAndNewlines))
        return folders().first { Self.fold($0.name) == key }
    }

    /// Trims and checks a folder name: 1–80 characters, one line, not reserved, not already used by another folder.
    public func validatedFolderName(_ name: String, excluding id: String? = nil) throws -> String {
        let n = name.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n.count <= 80 else { throw FolderError.badName }
        guard !Self.reservedFolderNames.contains(Self.fold(n)) else { throw FolderError.reserved(n) }
        if let other = meetingFolder(named: n), other.id != id { throw FolderError.duplicate(n) }
        return n
    }

    @discardableResult
    public func createFolder(named name: String) throws -> MeetingFolder {
        let list = try readFolders()
        let folder = MeetingFolder(name: try validatedFolderName(name))
        try saveFolders(list + [folder])
        return folder
    }

    public func updateFolder(_ folder: MeetingFolder) throws {
        var f = folder
        var list = try readFolders()
        f.name = try validatedFolderName(folder.name, excluding: folder.id)
        guard let i = list.firstIndex(where: { $0.id == f.id }) else { throw FolderError.notFound }
        list[i] = f
        try saveFolders(list)
    }

    /// Removes the folder; its meetings become unfiled, never deleted. Meetings of a folder that was hidden from
    /// the AI stay hidden individually, so deleting a folder never exposes anything.
    public func deleteFolder(id: String) throws {
        let list = try readFolders()
        guard let folder = list.first(where: { $0.id == id }) else { throw FolderError.notFound }
        for m in meetings() where m.folderID == id {
            try updateMeeting(id: m.id) {
                $0.folderID = nil
                if folder.hiddenFromClaude { $0.hiddenFromClaude = true }
            }
        }
        try saveFolders(list.filter { $0.id != id })
    }

    public func move(meetingID: String, toFolder folderID: String?) throws {
        if let folderID, meetingFolder(id: folderID) == nil { throw FolderError.notFound }
        try updateMeeting(id: meetingID) { $0.folderID = folderID }
    }

    /// True when the AI must not see the meeting: hidden itself, or filed in a hidden folder. A folder that
    /// isn't in the list may have been a hidden one, so it counts as hidden.
    public func isHiddenFromClaude(_ m: Meeting, folders: [MeetingFolder]) -> Bool {
        guard !m.hiddenFromClaude else { return true }
        guard let id = m.folderID else { return false }
        return folders.first { $0.id == id }?.hiddenFromClaude ?? true
    }

    /// Hides a meeting from AI or shows it again. Showing one whose folder is gone makes it unfiled, since
    /// the missing folder would keep it hidden.
    @discardableResult
    public func setHidden(_ hidden: Bool, id: String) throws -> Meeting {
        let folders = hidden ? [] : try readFolders()
        return try updateMeeting(id: id) { m in
            m.hiddenFromClaude = hidden
            if !hidden, let f = m.folderID, !folders.contains(where: { $0.id == f }) { m.folderID = nil }
        }
    }

    /// The folder a meeting is effectively in (nil for unfiled, including a dangling folder id).
    public func folder(of m: Meeting, in folders: [MeetingFolder]) -> MeetingFolder? {
        m.folderID.flatMap { id in folders.first { $0.id == id } }
    }

    public func meetings(in scope: FolderScope, includeHidden: Bool) -> [Meeting] {
        let folders = folders()
        return meetings().filter { m in
            guard includeHidden || !isHiddenFromClaude(m, folders: folders) else { return false }
            switch scope {
            case .all: return true
            case .unfiled: return folder(of: m, in: folders) == nil
            case .folder(let id): return folder(of: m, in: folders)?.id == id
            }
        }
    }

    // MARK: Search

    public struct Hit: Sendable, Hashable {
        public enum Place: String, Sendable { case title, summary, notes, transcript }
        public var place: Place
        public var speaker: Speaker?
        /// The name of who said it, for transcript hits.
        public var who: String?
        public var time: TimeInterval?
        public var snippet: String
    }

    public struct SearchResult: Sendable {
        public var meeting: Meeting
        public var hits: [Hit]
    }

    /// Case- and accent-insensitive: a line matches when it contains every word of the query.
    /// Reads every meeting, so the window runs it in the background; a cancelled task gets nothing.
    public func search(_ query: String, includeHidden: Bool, in scope: FolderScope = .all, maxHitsPerMeeting: Int = 5) -> [SearchResult] {
        let terms = query.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }.filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }
        func matches(_ text: String) -> Bool {
            let t = Self.fold(text)
            return terms.allSatisfy { t.contains($0) }
        }
        var results: [SearchResult] = []
        for m in meetings(in: scope, includeHidden: includeHidden) {
            if Task.isCancelled { return [] }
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
            let segments = transcript(id: m.id)
            let name = m.speakerNamer(for: segments)
            for seg in segments where matches(seg.text) {
                hits.append(Hit(place: .transcript, speaker: seg.speaker, who: name(seg.voiceKey), time: seg.start, snippet: seg.text))
            }
            if !hits.isEmpty { results.append(SearchResult(meeting: m, hits: Array(hits.prefix(maxHitsPerMeeting)))) }
        }
        return results
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    // MARK: Helpers

    func write(_ data: Data, to url: URL) throws {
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

public enum FolderError: LocalizedError, Equatable {
    case badName, reserved(String), duplicate(String), notFound

    public var errorDescription: String? {
        switch self {
        case .badName: "A folder name needs 1 to 80 characters."
        case .reserved(let n): "“\(n)” is reserved. Pick another name."
        case .duplicate(let n): "There's already a folder called “\(n)”."
        case .notFound: "That folder no longer exists."
        }
    }
}

public enum StoreError: LocalizedError, Equatable {
    case invalidID(String)
    case notFound(String)
    case foldersUnreadable
    case voicesUnreadable

    public var errorDescription: String? {
        switch self {
        case .invalidID(let id): "“\(id)” is not a valid meeting id."
        case .notFound(let id): "The meeting “\(id)” no longer exists."
        case .foldersUnreadable: "The list of folders can't be read, so Minutes left it alone. Meetings in folders are hidden from AI until it's back. To start a new list, move folders.json and folders-backup.json out of Minutes' data folder."
        case .voicesUnreadable: "The list of known voices can't be read, so Minutes left it alone. To start a new one, move voices.json out of Minutes' data folder."
        }
    }
}
