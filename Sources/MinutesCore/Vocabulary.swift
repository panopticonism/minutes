import Foundation

/// Words and names the transcriber tends to get wrong, and how to fix them after recognition.
///
/// Apple's on-device meeting transcriber ignores custom-word hints, so Minutes corrects the finished text:
/// - a plain line ("Kubernetes") fixes close mishearings that aren't real words ("Kubernet's",
///   "kuber netes") and wrong capitalisation;
/// - a rule line ("cooper netties -> Kubernetes") replaces that exact phrase, for mishearings that are
///   real words and so can't be caught safely by sound alone.
public struct Vocabulary: Sendable, Equatable {
    public var terms: [String]
    public var rules: [(heard: String, meant: String)]

    public static func == (a: Vocabulary, b: Vocabulary) -> Bool {
        a.terms == b.terms && a.rules.map(\.heard) == b.rules.map(\.heard) && a.rules.map(\.meant) == b.rules.map(\.meant)
    }

    public init(terms: [String] = [], rules: [(heard: String, meant: String)] = []) {
        self.terms = terms
        self.rules = rules
    }

    /// One entry per line; "heard -> meant" (or →) makes a rule. Blank lines and # comments are skipped.
    public init(parsing text: String) {
        var terms: [String] = []
        var rules: [(String, String)] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let r = line.range(of: "->") ?? line.range(of: "→") {
                let heard = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                let meant = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !heard.isEmpty, !meant.isEmpty { rules.append((heard, meant)) }
            } else {
                terms.append(line)
            }
        }
        self.terms = terms
        self.rules = rules
    }

    public var isEmpty: Bool { terms.isEmpty && rules.isEmpty }

    /// Adds names (e.g. a meeting's attendees) as terms.
    public func adding(_ more: [String]) -> Vocabulary {
        var v = self
        for t in more where !t.isEmpty && !v.terms.contains(t) { v.terms.append(t) }
        return v
    }

    /// The terms as hints for engines that take them.
    public var hints: [String] { terms + rules.map(\.meant) }

    /// Corrects recognized text. `isWord` says whether a word is spelled right (a real word); real words are
    /// never replaced by sound alone, only by rules.
    public func correct(_ text: String, isWord: (String) -> Bool) -> String {
        guard !isEmpty else { return text }
        var out = text
        for rule in rules {
            out = Self.replacePhrase(rule.heard, with: rule.meant, in: out)
        }
        let candidates = terms.compactMap { term -> (term: String, key: String)? in
            let key = Self.key(term)
            return key.count >= 3 ? (term, key) : nil
        }
        guard !candidates.isEmpty else { return out }

        // Every window of 1–3 words that sounds like a term; then the closest ones win, shorter on a tie.
        let ns = out as NSString
        let tokens = Self.wordRegex.matches(in: out, range: NSRange(location: 0, length: ns.length)).map(\.range)
        var found: [(span: Range<Int>, term: String, distance: Int)] = []
        for width in 1...3 where tokens.count >= width {
            for start in 0...(tokens.count - width) {
                let span = start..<(start + width)
                let words = span.map { ns.substring(with: tokens[$0]) }
                let joined = Self.key(words.joined())
                for c in candidates {
                    guard let d = Self.closeness(joined, c.key) else { continue }
                    if d > 0 {
                        let real = words.map { isWord(Self.stripPossessive($0)) }
                        // Sound-alike fixes only for words that aren't real words, and never swallowing a real
                        // word at either end; spacing and case fixes (d == 0) always.
                        if real.allSatisfy({ $0 }) || (width > 1 && (real.first! || real.last!)) { continue }
                    }
                    found.append((span, c.term, d))
                }
            }
        }
        var replacements: [(NSRange, String)] = []
        var used = IndexSet()
        for f in found.sorted(by: { ($0.distance, $0.span.count) < ($1.distance, $1.span.count) }) {
            if f.span.contains(where: used.contains) { continue }
            used.insert(integersIn: f.span)
            let range = NSRange(location: tokens[f.span.lowerBound].location,
                                length: NSMaxRange(tokens[f.span.upperBound - 1]) - tokens[f.span.lowerBound].location)
            if ns.substring(with: range) != f.term { replacements.append((range, f.term)) }
        }
        let result = NSMutableString(string: out)
        for (range, term) in replacements.sorted(by: { $0.0.location > $1.0.location }) {
            result.replaceCharacters(in: range, with: term)
        }
        return result as String
    }

    // MARK: Helpers

    private static let wordRegex = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}][\\p{L}\\p{N}'’]*")

    /// Lowercase letters and digits only, accents folded: "Oisín" → "oisin", "Kubernet's" → "kubernets".
    static func key(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func stripPossessive(_ w: String) -> String {
        for suffix in ["'s", "’s"] where w.lowercased().hasSuffix(suffix) { return String(w.dropLast(2)) }
        return w
    }

    /// Close enough to be a mishearing: few edits for the length, never for very short words.
    /// The edit distance when it's small enough for the length; nil when too far apart.
    static func closeness(_ a: String, _ b: String) -> Int? {
        if a == b { return 0 }
        let n = max(a.count, b.count)
        let allowed = n <= 4 ? 0 : n <= 6 ? 1 : n <= 9 ? 2 : 3
        guard allowed > 0, abs(a.count - b.count) <= allowed else { return nil }
        let d = distance(Array(a), Array(b), limit: allowed)
        return d <= allowed ? d : nil
    }

    private static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        var prev = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var cur = [i] + Array(repeating: 0, count: b.count)
            var best = cur[0]
            for j in 1...max(b.count, 1) where !b.isEmpty {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                best = min(best, cur[j])
            }
            if best > limit { return best }
            prev = cur
        }
        return a.isEmpty ? b.count : prev[b.count]
    }

    private static func replacePhrase(_ heard: String, with meant: String, in text: String) -> String {
        let words = heard.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty,
              let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + words.joined(separator: "\\s+") + "(?![\\p{L}\\p{N}])",
                                                options: [.caseInsensitive])
        else { return text }
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                           withTemplate: NSRegularExpression.escapedTemplate(for: meant))
    }
}
