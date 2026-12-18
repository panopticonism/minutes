import Foundation

/// Who said it. The microphone is the user; everything the Mac plays (Zoom, Meet, Teams…) is "them".
public enum Speaker: String, Codable, Sendable, CaseIterable, Hashable {
    case me, them

    public var label: String { self == .me ? "Me" : "Them" }
}

/// A word as the speech model heard it, with when it was said (seconds from the start of the meeting).
public struct TimedWord: Hashable, Sendable {
    public var text: String
    public var start: TimeInterval

    public init(_ text: String, at start: TimeInterval) {
        self.text = text
        self.start = start
    }
}

/// One finalized stretch of speech. Times are seconds from the start of the meeting.
public struct Segment: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var speaker: Speaker
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    /// Which voice on that side, when there's more than one: "them-2", "them-3"… (from telling voices
    /// apart, or set by hand). Nil means the side's main voice.
    public var voice: String?
    /// When each word was said, while the transcript is being made (see `EchoFilter`). Not saved.
    public var words: [TimedWord] = []

    enum CodingKeys: String, CodingKey { case id, speaker, start, end, text, voice }

    public init(id: UUID = UUID(), speaker: Speaker, start: TimeInterval, end: TimeInterval, text: String, voice: String? = nil,
                words: [TimedWord] = []) {
        self.words = words
        self.id = id
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.voice = voice
    }

    /// "me", "them", or a voice like "them-2": the key speaker names are stored under.
    public var voiceKey: String { voice ?? speaker.rawValue }
}

public enum Voices {
    /// The name shown for a voice when the user hasn't named it. `keys` are the meeting's voices: once the
    /// other side has more than one, its first voice is "Speaker 1" rather than "Them".
    public static func defaultName(_ key: String, among keys: [String] = []) -> String {
        if key == "me" { return "Me" }
        if key == "them" { return severalOthers(keys) ? "Speaker 1" : "Them" }
        if key.hasPrefix("them-"), let n = Int(key.dropFirst(5)) { return "Speaker \(n)" }
        return key
    }

    public static func speaker(of key: String) -> Speaker { key == "me" ? .me : .them }

    /// Whether the other side was split into several voices (any "them-2", "them-3"…).
    public static func severalOthers(_ keys: [String]) -> Bool { keys.contains { $0.hasPrefix("them-") } }

    /// Voice keys in a natural order: me, them, them-2, them-3…
    public static func sorted(_ keys: some Sequence<String>) -> [String] {
        func rank(_ k: String) -> Int { k == "me" ? 0 : k == "them" ? 1 : 1 + (Int(k.dropFirst(5)) ?? 99) }
        return Set(keys).sorted { rank($0) < rank($1) }
    }
}

public struct Meeting: Codable, Hashable, Sendable, Identifiable {
    /// Folder name, e.g. `2026-12-11-143005`. Safe as a path component (see `MeetingStore.isValidID`).
    public var id: String
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    /// Hidden meetings never reach an AI: the MCP server acts as if they don't exist.
    public var hiddenFromClaude: Bool
    /// BCP-47 locale the transcript was made in.
    public var locale: String?
    /// The `MeetingFolder.id` this meeting is filed in; nil (or an unknown id) means unfiled.
    public var folderID: String?
    /// Names the user gave voices in this meeting, by voice key ("them" → "Dana").
    public var speakerNames: [String: String]
    /// People invited, from the calendar event this meeting was recorded during.
    public var attendees: [String]
    /// The calendar event's identifier, if the title came from one.
    public var calendarEventID: String?
    /// Where each side's kept audio starts on the meeting's clock, by speaker ("me", "them"): its file
    /// begins this many seconds after `startedAt` (the speech model loads first). Missing means 0.
    public var audioOffsets: [String: TimeInterval]
    /// Seconds the recording was paused. Not part of the meeting's length.
    public var pausedFor: TimeInterval
    /// What went wrong while recording (a side that stopped, missing permission), kept so it can be told later.
    public var warnings: [String]

    public init(id: String, title: String, startedAt: Date, endedAt: Date? = nil, hiddenFromClaude: Bool = false,
                locale: String? = nil, folderID: String? = nil, speakerNames: [String: String] = [:],
                attendees: [String] = [], calendarEventID: String? = nil, audioOffsets: [String: TimeInterval] = [:],
                pausedFor: TimeInterval = 0, warnings: [String] = []) {
        self.warnings = warnings
        self.audioOffsets = audioOffsets
        self.pausedFor = pausedFor
        self.speakerNames = speakerNames
        self.attendees = attendees
        self.calendarEventID = calendarEventID
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.hiddenFromClaude = hiddenFromClaude
        self.locale = locale
        self.folderID = folderID
    }

    /// How long was recorded: start to end, less any time paused.
    public var duration: TimeInterval? { endedAt.map { max(0, $0.timeIntervalSince(startedAt) - pausedFor) } }

    /// What to call a voice: the user's name for it, or "Me" / "Them", or "Speaker 1", "Speaker 2"… when the
    /// other side has several voices (`keys`: the voices in the transcript).
    public func speakerName(_ key: String, among keys: [String] = []) -> String {
        let n = speakerNames[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? Voices.defaultName(key, among: keys) : n
    }

    /// Names voices the way this transcript needs them.
    public func speakerNamer(for segments: [Segment]) -> (String) -> String {
        let keys = Array(Set(segments.map(\.voiceKey)))
        return { [self] key in speakerName(key, among: keys) }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, startedAt, endedAt, hiddenFromClaude, locale, folderID, speakerNames, attendees, calendarEventID, audioOffsets, pausedFor, warnings
    }

    /// Seconds into a side's audio file for a moment on the meeting's clock (negative: before the file starts).
    public func audioTime(_ meetingTime: TimeInterval, speaker: Speaker) -> TimeInterval {
        meetingTime - (audioOffsets[speaker.rawValue] ?? 0)
    }

    /// The meeting's clock for a moment in a side's audio file.
    public func meetingTime(_ audioTime: TimeInterval, speaker: Speaker) -> TimeInterval {
        audioTime + (audioOffsets[speaker.rawValue] ?? 0)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled meeting"
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        hiddenFromClaude = try c.decodeIfPresent(Bool.self, forKey: .hiddenFromClaude) ?? false
        locale = try c.decodeIfPresent(String.self, forKey: .locale)
        folderID = try c.decodeIfPresent(String.self, forKey: .folderID)
        speakerNames = try c.decodeIfPresent([String: String].self, forKey: .speakerNames) ?? [:]
        attendees = try c.decodeIfPresent([String].self, forKey: .attendees) ?? []
        calendarEventID = try c.decodeIfPresent(String.self, forKey: .calendarEventID)
        audioOffsets = try c.decodeIfPresent([String: TimeInterval].self, forKey: .audioOffsets) ?? [:]
        pausedFor = try c.decodeIfPresent(TimeInterval.self, forKey: .pausedFor) ?? 0
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }
}

/// A user-made group of meetings ("Sales calls", "1:1s"). Kept in `folders.json`; meetings point at it by id,
/// so renaming a folder never touches the meetings, and the folders on disk never move.
public struct MeetingFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Hides every meeting in the folder from AI, on top of each meeting's own switch.
    public var hiddenFromClaude: Bool
    public var createdAt: Date

    public init(id: String = UUID().uuidString.lowercased(), name: String, hiddenFromClaude: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.hiddenFromClaude = hiddenFromClaude
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey { case id, name, hiddenFromClaude, createdAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled folder"
        hiddenFromClaude = try c.decodeIfPresent(Bool.self, forKey: .hiddenFromClaude) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
    }
}

/// Which meetings a list or search covers.
public enum FolderScope: Hashable, Sendable {
    case all
    case unfiled
    case folder(String)
}

/// Settings both the app and the MCP server read, kept next to the meetings.
public struct SharedSettings: Codable, Sendable, Equatable {
    /// Master switch for AI access (any MCP client, and the in-app chat): when off, every tool refuses.
    /// The key keeps its old name so existing settings files still load.
    public var claudeAccess: Bool

    public init(claudeAccess: Bool = true) { self.claudeAccess = claudeAccess }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        claudeAccess = try c.decodeIfPresent(Bool.self, forKey: .claudeAccess) ?? false // Minutes always writes it
    }
}

/// Who was speaking when, on one side of the call (from speaker separation).
public struct SpeakerTurn: Sendable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var speaker: String

    public init(start: TimeInterval, end: TimeInterval, speaker: String) {
        self.start = start
        self.end = end
        self.speaker = speaker
    }

    /// The same turn, moved by `seconds` (from an audio file's clock to the meeting's).
    public func shifted(by seconds: TimeInterval) -> SpeakerTurn {
        SpeakerTurn(start: start + seconds, end: end + seconds, speaker: speaker)
    }
}

extension Voices {
    /// Labels the other side's lines by who was speaking. The first voice heard stays "them" (keeping any
    /// name given to Them); the next ones become "them-2", "them-3", … in the order they first speak.
    /// With only one voice found, every line goes back to plain "them". The user's own lines are untouched.
    public static func assign(_ turns: [SpeakerTurn], to segments: [Segment]) -> [Segment] {
        assignment(turns, to: segments).segments
    }

    /// The labelled segments, and which voice key each speaker found in the audio became
    /// ("them", "them-2"…), so a voiceprint can follow its speaker.
    public static func assignment(_ turns: [SpeakerTurn], to segments: [Segment]) -> (segments: [Segment], keys: [String: String]) {
        func best(for seg: Segment) -> String? {
            var overlap: [String: TimeInterval] = [:]
            for t in turns {
                let o = min(seg.end, t.end) - max(seg.start, t.start)
                if o > 0 { overlap[t.speaker, default: 0] += o }
            }
            if let top = overlap.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) {
                return top.key
            }
            // No overlap (very short line, or a gap in detection): the nearest turn within 1.5 s.
            let near = turns.map { t -> (String, TimeInterval) in
                (t.speaker, max(t.start - seg.end, seg.start - t.end, 0))
            }.min { $0.1 < $1.1 }
            return near.flatMap { $0.1 <= 1.5 ? $0.0 : nil }
        }

        let them = segments.indices.filter { segments[$0].speaker == .them }.sorted { segments[$0].start < segments[$1].start }
        var found: [Int: String] = [:]
        var order: [String] = []
        for i in them {
            guard let s = best(for: segments[i]) else { continue }
            found[i] = s
            if !order.contains(s) { order.append(s) }
        }
        var out = segments
        for i in them {
            guard order.count > 1, let s = found[i], let rank = order.firstIndex(of: s) else {
                out[i].voice = nil
                continue
            }
            out[i].voice = rank == 0 ? nil : "them-\(rank + 1)"
        }
        var keys: [String: String] = [:]
        for (rank, s) in order.enumerated() { keys[s] = rank == 0 ? "them" : "them-\(rank + 1)" }
        return (out, keys)
    }
}
