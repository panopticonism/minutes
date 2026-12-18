import Foundation
import Testing
@testable import MinutesCore

@Suite struct ParagraphTests {
    /// "Word word … word." with `n` words.
    private func sentence(_ n: Int, stop: String = ".") -> String {
        "Word" + String(repeating: " word", count: n - 1) + stop
    }

    /// One segment per sentence, each said at two words a second, with the gap given before it.
    private func turn(_ parts: [(gap: TimeInterval, text: String)]) -> Turn {
        var at: TimeInterval = 0
        let segments = parts.map { part -> Segment in
            let start = at + part.gap
            at = start + Double(TranscriptEdit.words(part.text).count) / 2
            return Segment(speaker: .them, start: start, end: at, text: part.text)
        }
        let turns = TranscriptFormatter.turns(segments)
        #expect(turns.count == 1)
        return turns[0]
    }

    private func lengths(_ t: Turn) -> [Int] { t.paragraphs.map { TranscriptEdit.words($0).count } }

    @Test func shortTurnsStayWhole() {
        let t = turn([(0, sentence(20)), (3, sentence(20)), (3, sentence(15))])
        #expect(t.paragraphs == [t.text])
    }

    @Test func aPauseBetweenSentencesStartsAParagraph() {
        #expect(lengths(turn([(0, sentence(30)), (0.2, sentence(10)), (2, sentence(30))])) == [40, 30])
        // Too little said before the pause to stand alone.
        #expect(lengths(turn([(0, sentence(10)), (2, sentence(40)), (2, sentence(30))])) == [50, 30])
    }

    @Test func talkingOnBreaksAtTheEndOfASentence() {
        #expect(lengths(turn((0..<8).map { _ in (0.1, sentence(20)) })) == [60, 60, 40])
        // The same words in one long segment.
        let one = turn([(0, (0..<8).map { _ in sentence(20) }.joined(separator: " "))])
        #expect(lengths(one) == [60, 60, 40])
    }

    @Test func neverInTheMiddleOfASentence() {
        // The speaker stopped to think halfway: the segment has no full stop.
        let t = turn([(0, sentence(40)), (0.1, sentence(30, stop: "")), (3, sentence(20)), (0.1, sentence(30))])
        #expect(lengths(t) == [90, 30])
    }

    @Test func noTinyParagraphAtTheEnd() {
        #expect(lengths(turn([(0, sentence(40)), (0.1, sentence(30)), (2, sentence(5))])) == [75])
    }

    @Test func speechWithoutFullStopsStillBreaks() {
        #expect(lengths(turn((0..<10).map { _ in (0.3, sentence(20, stop: "")) })) == [120, 80])
    }

    @Test func paragraphsKeepEveryWordAndEditAsBefore() {
        let t = turn((0..<9).map { i in (Double(i % 3), sentence(17)) })
        let shown = t.paragraphs.joined(separator: "\n\n")
        #expect(TranscriptEdit.words(shown) == TranscriptEdit.words(t.text))
        #expect(TranscriptEdit.apply(shown, to: t.segmentIDs, in: t.segments) == t.segments)
    }
}
