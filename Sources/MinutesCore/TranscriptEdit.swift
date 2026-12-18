import Foundation

/// Corrections to a saved transcript. A turn on screen is made of several timed segments, so an edit to its
/// text is worked back into them: untouched sentences keep their exact words and times.
public enum TranscriptEdit {
    /// Replaces the words of the segments `ids` (one turn) with `text`. With `split`, everything from that word
    /// on goes to another voice. Empty text removes the turn.
    public static func apply(_ text: String, to ids: [UUID], in segments: [Segment],
                             split: (word: Int, voice: String)? = nil) -> [Segment] {
        let wanted = Set(ids)
        let turn = segments.filter { wanted.contains($0.id) }.sorted { $0.start < $1.start }
        guard !turn.isEmpty else { return segments }
        let new = words(text)
        var edited: [Segment] = []
        let owner = owners(of: new, from: turn)
        for (n, segment) in turn.enumerated() {
            let mine = owner.indices.filter { owner[$0] == n }
            guard let first = mine.first, let last = mine.last else { continue }
            var kept = segment
            let its = Array(new[first...last])
            if its != words(segment.text) { kept.text = its.joined(separator: " ") }
            guard let split, split.word > 0, split.word <= last else {
                edited.append(kept)
                continue
            }
            guard split.word > first else {
                edited.append(kept.said(by: split.voice))
                continue
            }
            // The change of speaker falls inside this segment: share its time out by words.
            let share = Double(split.word - first) / Double(its.count)
            let middle = segment.start + (segment.end - segment.start) * share
            var before = kept, after = Segment(speaker: segment.speaker, start: middle, end: segment.end, text: "")
            before.text = new[first..<split.word].joined(separator: " ")
            before.end = middle
            after.text = new[split.word...last].joined(separator: " ")
            edited += [before, after.said(by: split.voice)]
        }
        return (segments.filter { !wanted.contains($0.id) } + edited).sorted { $0.start < $1.start }
    }

    public static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// The word a cursor sits before, when there are words on both sides of it. Inside a word, the next one.
    /// `offset` counts UTF-16 units, as text editors do.
    public static func splitWord(at offset: Int, in text: String) -> Int? {
        let utf16 = text as NSString
        guard offset > 0, offset < utf16.length else { return nil }
        let before = words(utf16.substring(to: offset)).count
        return before > 0 && before < words(text).count ? before : nil
    }

    /// For each new word, which segment it belongs to: where it already was, or where the words it replaces were.
    private static func owners(of new: [String], from turn: [Segment]) -> [Int] {
        let old = turn.enumerated().flatMap { n, s in words(s.text).map { (word: $0, segment: n) } }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: old.map(\.word)) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        var owner: [Int] = []
        var i = 0
        while owner.count < new.count {
            var gone: [Int] = []
            while removed.contains(i) { gone.append(old[i].segment); i += 1 }
            var added = 0
            while inserted.contains(owner.count + added) { added += 1 }
            if added > 0 {
                let place = owner.last ?? (i < old.count ? old[i].segment : 0)
                owner += (0..<added).map { gone.isEmpty ? place : gone[$0 * gone.count / added] }
            } else if i < old.count {
                owner.append(old[i].segment)
                i += 1
            } else {
                owner.append(owner.last ?? 0)
            }
        }
        return owner
    }
}

extension Segment {
    /// The same words, said by another voice ("me", "them", "them-2"…).
    public func said(by key: String) -> Segment {
        var s = self
        s.speaker = Voices.speaker(of: key)
        s.voice = key == "me" || key == "them" ? nil : key
        return s
    }
}
