import Foundation

/// When you're on speakers, the mic also hears the other side, so their words show up twice: once from the
/// system audio ("Them") and again, a fraction of a second later and a bit garbled, from the mic ("Me").
/// Hardware echo cancellation fixes most of it when macOS allows it; this catches the rest by text and time.
///
/// Time is what tells an echo from an answer. An echoed word is heard at the same moment it's played, while
/// someone who answers "Yes, we can" repeats words said a while before. So a word only counts as echoed
/// when the other side said that same word just then.
public enum EchoFilter {
    /// How much later (or, with the two clocks slightly apart, earlier) the mic hears a word than the Mac plays it.
    static let delay = -0.3...0.7
    /// When only a line's start and end are known, its words are spread evenly over it, which is less exact.
    static let roughDelay = -1.0...1.5
    static let threshold = 0.6

    /// A "me" line is an echo when most of its words are ones the other side was saying at that very moment.
    public static func isEcho(_ me: Segment, of others: [Segment]) -> Bool {
        guard me.speaker == .me else { return false }
        let mine = timed(me)
        // A word or two ("okay", "next week") is too little to go on: better a line twice than one missing.
        guard mine.count >= 3 else { return false }
        let nearby = others.filter { $0.speaker == .them && $0.start <= me.end + 2 && $0.end >= me.start - 2 }
        guard !nearby.isEmpty else { return false }
        let exact = !me.words.isEmpty && nearby.allSatisfy { !$0.words.isEmpty }
        let allowed = exact ? delay : roughDelay
        var said: [String: [TimeInterval]] = [:]
        for word in nearby.flatMap(timed) { said[word.text, default: []].append(word.start) }
        let echoed = mine.filter { word in said[word.text]?.contains { allowed.contains(word.start - $0) } ?? false }
        return Double(echoed.count) / Double(mine.count) >= threshold
    }

    /// The line's words, folded for comparing, with when each was said.
    static func timed(_ s: Segment) -> [TimedWord] {
        if !s.words.isEmpty { return s.words.flatMap { w in words(w.text).map { TimedWord($0, at: w.start) } } }
        let all = words(s.text)
        let step = (s.end - s.start) / Double(max(all.count, 1))
        return all.enumerated().map { TimedWord($1, at: s.start + Double($0) * step) }
    }

    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
