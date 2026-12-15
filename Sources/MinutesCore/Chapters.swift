import Foundation

/// A stretch of a meeting about one subject, starting at a time on the meeting's clock.
public struct Chapter: Codable, Hashable, Sendable {
    public var start: TimeInterval
    public var title: String

    public init(start: TimeInterval, title: String) {
        self.start = start
        self.title = title
    }
}

/// Splits a transcript into chapters with a small language model that can only read a few thousand words
/// at a time: the transcript goes in as numbered lines, a window at a time, and the model names the line
/// each new subject starts on. This part has no model in it, so it can be tested: it builds the windows
/// and turns the model's guesses into clean chapters.
public enum ChapterPlanner {
    /// One numbered line per speaker turn.
    public struct Line: Sendable, Equatable {
        public var number: Int
        public var start: TimeInterval
        public var text: String
    }

    /// The model's answer for a window: the line a subject starts on, and its title.
    public struct Guess: Sendable, Equatable {
        public var line: Int
        public var title: String
        public init(line: Int, title: String) {
            self.line = line
            self.title = title
        }
    }

    /// Meetings shorter than this get no chapters: there's nothing to find your way around.
    public static let minimumLength: TimeInterval = 4 * 60
    /// A chapter shorter than this is folded into the one before it.
    public static let minimumChapter: TimeInterval = 60

    /// The transcript as numbered lines ("12 [03:07] Dana: …"), long turns cut short.
    public static func lines(_ segments: [Segment], names: (String) -> String, maxTurnLength: Int = 400) -> [Line] {
        TranscriptFormatter.turns(segments).enumerated().map { i, t in
            var words = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.count > maxTurnLength { words = String(words.prefix(maxTurnLength)) + "…" }
            return Line(number: i, start: t.start,
                        text: "\(i) [\(TranscriptFormatter.timestamp(t.start))] \(names(t.voice)): \(words)")
        }
    }

    /// The window of lines starting at `start`: as many as fit in `budget` characters (at least one).
    public static func window(_ lines: [Line], from start: Int, budget: Int = 9000) -> ArraySlice<Line> {
        var end = start
        var size = 0
        while end < lines.count, end == start || size + lines[end].text.count + 1 <= budget {
            size += lines[end].text.count + 1
            end += 1
        }
        return lines[start..<end]
    }

    /// After the model has read a window: which of its guesses to keep, and where the next window starts.
    /// The subject the window ends in may carry on past its last line, so the next window starts again at
    /// that subject's first line (with the whole subject in view) and that guess is decided there instead.
    /// `previous` is the subject before the next window starts, to tell the model.
    public static func advance(window: ArraySlice<Line>, guesses: [Guess], isLast: Bool,
                               previous: String?) -> (keep: [Guess], next: Int, previous: String?) {
        let sorted = guesses.filter { window.indices.contains($0.line) }.sorted { $0.line < $1.line }
        let after = window.endIndex
        guard !isLast, let last = sorted.last, last.line > window.startIndex else {
            return (sorted, after, sorted.last?.title ?? previous)
        }
        let keep = Array(sorted.dropLast())
        return (keep, last.line, keep.last?.title ?? previous)
    }

    /// The lines around guess `index` to look at again for exactly where its subject starts: up to
    /// `radius` lines either side, never reaching the guesses before or after it.
    public static func neighbourhood(of index: Int, in guesses: [Guess], lines: [Line], radius: Int = 8) -> ArraySlice<Line> {
        let g = guesses[index].line
        let low = max(index > 0 ? guesses[index - 1].line + 1 : 0, g - radius, 0)
        let high = min(index + 1 < guesses.count ? guesses[index + 1].line - 1 : lines.count - 1, g + radius, lines.count - 1)
        guard low <= high else { return lines[g...g] }
        return lines[low...high]
    }

    /// Guesses in order, one per line.
    public static func ordered(_ guesses: [Guess]) -> [Guess] {
        var seen = Set<Int>()
        return guesses.sorted { $0.line < $1.line }.filter { seen.insert($0.line).inserted }
    }

    /// Clean chapters from every window's guesses: lines that don't exist are dropped, the first
    /// chapter starts at the beginning, a chapter that repeats the title before it or is too short is
    /// folded into the one before, and titles are tidied.
    public static func chapters(from guesses: [Guess], lines: [Line]) -> [Chapter] {
        guard let first = lines.first else { return [] }
        let byNumber = Dictionary(uniqueKeysWithValues: lines.map { ($0.number, $0.start) })
        var found: [Chapter] = guesses.compactMap { g in
            guard let start = byNumber[g.line] else { return nil }
            let title = tidy(g.title)
            return title.isEmpty ? nil : Chapter(start: start, title: title)
        }
        found.sort { $0.start < $1.start }
        guard !found.isEmpty else { return [] }
        found[0].start = first.start

        var out: [Chapter] = []
        for c in found {
            if let last = out.last {
                if c.start == last.start { continue }
                if c.title.compare(last.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { continue }
                // Less than a minute after the one before: too short to be its own chapter.
                if c.start - last.start < minimumChapter { continue }
            }
            out.append(c)
        }
        return out
    }

    /// "  'Q3 launch date.' " → "Q3 launch date"
    static func tidy(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’.:;-–— "))
        if t.count > 60 { t = String(t.prefix(60)).trimmingCharacters(in: .whitespaces) + "…" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }
}

extension MeetingStore {
    public func chapters(id: String) -> [Chapter] {
        guard let url = try? folder(for: id).appendingPathComponent("chapters.json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decoder.decode([Chapter].self, from: data)) ?? []
    }

    /// Saves the chapters, or removes the file when there are none.
    public func saveChapters(_ chapters: [Chapter], id: String) throws {
        let url = try folder(for: id).appendingPathComponent("chapters.json")
        if chapters.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } else {
            try write(Self.encoder.encode(chapters), to: url)
        }
    }
}
