import Foundation

/// A run of consecutive segments by the same speaker, shown as one paragraph.
public struct Turn: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var speaker: Speaker
    public var start: TimeInterval
    public var text: String
}

public enum TranscriptFormatter {
    /// `03:07` or `1:02:45`.
    public static func timestamp(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded(.down)))
        let (h, m, sec) = (s / 3600, (s % 3600) / 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    public static func duration(_ t: TimeInterval) -> String {
        let minutes = Int((t / 60).rounded())
        if minutes < 1 { return "<1 min" }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }

    /// Merges consecutive segments of one speaker, unless there's a long pause between them.
    public static func turns(_ segments: [Segment], maxGap: TimeInterval = 8) -> [Turn] {
        var turns: [Turn] = []
        var lastEnd: TimeInterval = -.infinity
        for seg in segments.sorted(by: { $0.start < $1.start }) {
            if var last = turns.last, last.speaker == seg.speaker, seg.start - lastEnd <= maxGap {
                last.text += " " + seg.text
                turns[turns.count - 1] = last
            } else {
                turns.append(Turn(id: seg.id, speaker: seg.speaker, start: seg.start, text: seg.text))
            }
            lastEnd = max(lastEnd, seg.end)
        }
        return turns
    }

    public static func transcriptText(_ segments: [Segment]) -> String {
        turns(segments).map { "[\(timestamp($0.start))] \($0.speaker.label): \($0.text)" }.joined(separator: "\n")
    }

    public static func wordCount(_ segments: [Segment]) -> Int {
        segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    public static func dateLine(_ meeting: Meeting) -> String {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .short
        var s = f.string(from: meeting.startedAt)
        if let d = meeting.duration { s += " · \(duration(d))" }
        return s
    }

    public enum Section: String, CaseIterable, Sendable { case summary, notes, transcript }

    /// The whole meeting as markdown, for the AI or for copying.
    public static func markdown(meeting: Meeting, segments: [Segment], notes: String, summary: String?,
                                sections: Set<Section> = Set(Section.allCases), folder: String? = nil,
                                headingLevel: Int = 1) -> String {
        let h = String(repeating: "#", count: max(1, min(headingLevel, 4)))
        var out = "\(h) \(meeting.title)\n\n"
        out += "- id: `\(meeting.id)`\n- when: \(dateLine(meeting))\n"
        out += "- folder: \(folder ?? "Unfiled")\n"
        if meeting.endedAt == nil { out += "- status: still recording\n" }
        out += "- speakers: \"Me\" is the user (microphone); \"Them\" is everyone else (computer audio)\n"
        if sections.contains(.summary) {
            out += "\n\(h)# Summary\n\n" + (summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "_No summary saved yet._") + "\n"
        }
        if sections.contains(.notes) {
            let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            out += "\n\(h)# User's notes\n\n" + (n.isEmpty ? "_None._" : n) + "\n"
        }
        if sections.contains(.transcript) {
            out += "\n\(h)# Transcript\n\n" + (segments.isEmpty ? "_Empty._" : transcriptText(segments)) + "\n"
        }
        return out
    }
}
