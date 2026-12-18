import Foundation

/// A run of consecutive segments by the same speaker. Shown as one block, in `paragraphs` when it's long.
public struct Turn: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var speaker: Speaker
    public var start: TimeInterval
    public var text: String
    /// "me", "them", "them-2"…
    public var voice: String = "them"
    /// What this turn was made from, in order.
    public var segments: [Segment] = []
    public var segmentIDs: [UUID] { segments.map(\.id) }
}

extension Turn {
    /// The turn's words in readable paragraphs. A new one starts where the speaker paused between two sentences
    /// or, when they talk on, at the end of a sentence once the paragraph is a few lines long.
    public var paragraphs: [String] {
        let sentences = segments.flatMap(Self.sentences)
        var left = sentences.reduce(0) { $0 + $1.words }
        guard left > Self.comfortable else { return [text] }
        var out: [String] = [], current: [String] = [], length = 0
        var last: Sentence?
        for s in sentences {
            if let last, left >= Self.shortest {
                let paused = s.start - last.end >= Self.pause
                let full = length >= Self.comfortable || (paused && length >= Self.short)
                // Speech the model gave no full stops: rather a break between two phrases than none at all.
                let endless = length >= Self.longest
                if last.isComplete ? full : endless {
                    out.append(current.joined(separator: " "))
                    (current, length) = ([], 0)
                }
            }
            current.append(s.text)
            length += s.words
            left -= s.words
            last = s
        }
        out.append(current.joined(separator: " "))
        return out
    }

    /// Paragraph lengths in words, and the pause in seconds that counts as one between thoughts.
    private static let shortest = 15, short = 25, comfortable = 60, longest = 120
    private static let pause: TimeInterval = 1

    private struct Sentence {
        var text: String
        var words: Int
        var start: TimeInterval
        var end: TimeInterval
        var isComplete: Bool
    }

    /// A segment's sentences, sharing out its time by words. Only gaps between segments are real pauses.
    private static func sentences(_ segment: Segment) -> [Sentence] {
        var texts: [String] = []
        segment.text.enumerateSubstrings(in: segment.text.startIndex..., options: [.bySentences]) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { texts.append(s) }
        }
        let counts = texts.map { $0.split(whereSeparator: \.isWhitespace).count }
        let perWord = (segment.end - segment.start) / Double(max(1, counts.reduce(0, +)))
        var at = segment.start
        return zip(texts, counts).map { text, count in
            let start = at
            at += perWord * Double(count)
            let end = text.last { !"\"'”’)»".contains($0) }
            return Sentence(text: text, words: count, start: start, end: at, isComplete: end.map { ".?!…。？！".contains($0) } ?? false)
        }
    }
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
            if var last = turns.last, last.voice == seg.voiceKey, seg.start - lastEnd <= maxGap {
                last.text += " " + seg.text
                last.segments.append(seg)
                turns[turns.count - 1] = last
            } else {
                turns.append(Turn(id: seg.id, speaker: seg.speaker, start: seg.start, text: seg.text,
                                  voice: seg.voiceKey, segments: [seg]))
            }
            lastEnd = max(lastEnd, seg.end)
        }
        return turns
    }

    /// `names` maps voice keys to names (a meeting's `speakerNamer`); without it, "Me" / "Them", or
    /// "Speaker 1", "Speaker 2"… when the other side has several voices.
    public static func transcriptText(_ segments: [Segment], names: ((String) -> String)? = nil) -> String {
        let keys = Array(Set(segments.map(\.voiceKey)))
        let name = names ?? { Voices.defaultName($0, among: keys) }
        return turns(segments).map { "[\(timestamp($0.start))] \(name($0.voice)): \($0.text)" }.joined(separator: "\n")
    }

    public static func wordCount(_ segments: [Segment]) -> Int {
        segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    public static func dateLine(_ meeting: Meeting, short: Bool = false) -> String {
        let f = DateFormatter()
        f.dateStyle = short ? .medium : .full
        f.timeStyle = .short
        var s = f.string(from: meeting.startedAt)
        if let d = meeting.duration { s += " · \(duration(d))" }
        return s
    }

    public enum Section: String, CaseIterable, Sendable { case summary, notes, transcript }

    /// The whole meeting as markdown, for the AI or for copying.
    public static func markdown(meeting: Meeting, segments: [Segment], notes: String, summary: String?,
                                sections: Set<Section> = Set(Section.allCases), folder: String? = nil,
                                headingLevel: Int = 1, chapters: [Chapter] = []) -> String {
        let h = String(repeating: "#", count: max(1, min(headingLevel, 4)))
        var out = "\(h) \(meeting.title)\n\n"
        out += "- id: `\(meeting.id)`\n- when: \(dateLine(meeting))\n"
        out += "- folder: \(folder ?? "Unfiled")\n"
        if meeting.endedAt == nil { out += "- status: still recording\n" }
        let voices = Voices.sorted(segments.map(\.voiceKey) + ["me", "them"])
        let name = meeting.speakerNamer(for: segments)
        let several = Voices.severalOthers(voices)
        out += "- speakers: " + voices.map { k -> String in
            let who = k == "me" ? "the user (microphone)"
                : several ? "a voice on the other side (computer audio)" : "the other side (computer audio)"
            return "\"\(name(k))\" is \(who)"
        }.joined(separator: "; ") + "\n"
        if !meeting.attendees.isEmpty { out += "- invited: \(meeting.attendees.joined(separator: ", "))\n" }
        if sections.contains(.summary) {
            out += "\n\(h)# Summary\n\n" + (summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "_No summary saved yet._") + "\n"
        }
        if sections.contains(.notes) {
            let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            out += "\n\(h)# User's notes\n\n" + (n.isEmpty ? "_None._" : n) + "\n"
        }
        if !chapters.isEmpty {
            out += "\n\(h)# Chapters\n\n" + chapters.map { "- \(timestamp($0.start)) \($0.title)" }.joined(separator: "\n") + "\n"
        }
        if sections.contains(.transcript) {
            out += "\n\(h)# Transcript\n\n" + (segments.isEmpty ? "_Empty._" : transcriptText(segments, names: name)) + "\n"
        }
        return out
    }
}
