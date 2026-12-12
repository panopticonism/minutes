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
    /// Hidden meetings never reach an AI: the MCP server acts as if they don't exist.
    public var hiddenFromClaude: Bool
    /// BCP-47 locale the transcript was made in.
    public var locale: String?
    /// The `MeetingFolder.id` this meeting is filed in; nil (or an unknown id) means unfiled.
    public var folderID: String?

    public init(id: String, title: String, startedAt: Date, endedAt: Date? = nil, hiddenFromClaude: Bool = false,
                locale: String? = nil, folderID: String? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.hiddenFromClaude = hiddenFromClaude
        self.locale = locale
        self.folderID = folderID
    }

    public var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }

    enum CodingKeys: String, CodingKey { case id, title, startedAt, endedAt, hiddenFromClaude, locale, folderID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled meeting"
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        hiddenFromClaude = try c.decodeIfPresent(Bool.self, forKey: .hiddenFromClaude) ?? false
        locale = try c.decodeIfPresent(String.self, forKey: .locale)
        folderID = try c.decodeIfPresent(String.self, forKey: .folderID)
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
        claudeAccess = try c.decodeIfPresent(Bool.self, forKey: .claudeAccess) ?? true
    }
}
