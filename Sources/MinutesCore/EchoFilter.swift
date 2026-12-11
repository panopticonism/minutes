import Foundation

/// When you're on speakers, the mic also hears the other side, so their words show up twice: once from the
/// system audio ("Them") and again, slightly later and a bit garbled, from the mic ("Me").
/// Hardware echo cancellation fixes most of it when macOS allows it; this catches the rest by text.
public enum EchoFilter {
    /// A "me" segment is an echo when most of its words appear in "them" speech within a few seconds of it.
    public static func isEcho(_ me: Segment, of others: [Segment], window: TimeInterval = 4, threshold: Double = 0.6) -> Bool {
        guard me.speaker == .me else { return false }
        let mine = words(me.text)
        guard mine.count >= 2 else {
            // Single words ("yes", "okay") are too ambiguous to call an echo.
            return false
        }
        let nearby = others.filter {
            $0.speaker == .them && $0.start <= me.end + window && $0.end >= me.start - window
        }
        guard !nearby.isEmpty else { return false }
        let theirs = Set(nearby.flatMap { words($0.text) })
        let shared = mine.filter { theirs.contains($0) }.count
        return Double(shared) / Double(mine.count) >= threshold
    }

    /// Drops echoed "me" segments from a whole transcript.
    public static func clean(_ segments: [Segment]) -> [Segment] {
        segments.filter { !isEcho($0, of: segments) }
    }

    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
