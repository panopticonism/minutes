import Foundation

/// Who said it. The microphone is the user; everything the Mac plays (Zoom, Meet, Teams…) is "them".
public enum Speaker: String, Codable, Sendable, CaseIterable, Hashable {
    case me, them

    public var label: String { self == .me ? "Me" : "Them" }
}

/// One finalized stretch of speech. Times are seconds from the start of the meeting.
public struct Segment: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var speaker: Speaker
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(id: UUID = UUID(), speaker: Speaker, start: TimeInterval, end: TimeInterval, text: String) {
        self.id = id
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct Meeting: Codable, Hashable, Sendable, Identifiable {
    /// Folder name, e.g. `2026-12-11-143005`. Safe as a path component (see `MeetingStore.isValidID`).
    public var id: String
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    /// Hidden meetings never reach Claude: the MCP server acts as if they don't exist.
    public var hiddenFromClaude: Bool
    /// BCP-47 locale the transcript was made in.
    public var locale: String?

    public init(id: String, title: String, startedAt: Date, endedAt: Date? = nil, hiddenFromClaude: Bool = false, locale: String? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.hiddenFromClaude = hiddenFromClaude
        self.locale = locale
    }

    public var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }

    enum CodingKeys: String, CodingKey { case id, title, startedAt, endedAt, hiddenFromClaude, locale }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled meeting"
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        hiddenFromClaude = try c.decodeIfPresent(Bool.self, forKey: .hiddenFromClaude) ?? false
        locale = try c.decodeIfPresent(String.self, forKey: .locale)
    }
}

/// Settings both the app and the MCP server read, kept next to the meetings.
public struct SharedSettings: Codable, Sendable, Equatable {
    /// Master switch: when off, every MCP tool refuses.
    public var claudeAccess: Bool

    public init(claudeAccess: Bool = true) { self.claudeAccess = claudeAccess }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        claudeAccess = try c.decodeIfPresent(Bool.self, forKey: .claudeAccess) ?? true
    }
}
