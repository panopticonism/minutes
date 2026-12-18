import Foundation
import Testing
@testable import MinutesCore

@Suite struct TranscriptEditTests {
    private let a = Segment(speaker: .them, start: 0, end: 4, text: "Most people who state had finished.")
    private let b = Segment(speaker: .them, start: 5, end: 9, text: "We have two open rolls.")
    private let c = Segment(speaker: .me, start: 10, end: 12, text: "Sounds good.")
    private var all: [Segment] { [a, b, c] }

    @Test func fixingAWordKeepsEverySentencesTime() {
        let out = TranscriptEdit.apply("Most people who stayed had finished. We have two open roles.", to: [a.id, b.id], in: all)
        #expect(out.map(\.text) == ["Most people who stayed had finished.", "We have two open roles.", "Sounds good."])
        #expect(out.map(\.start) == [0, 5, 10] && out.map(\.end) == [4, 9, 12])
        #expect(out.map(\.id) == all.map(\.id))
    }

    @Test func addedWordsStayWhereTheyWereTyped() {
        let out = TranscriptEdit.apply("Well, Most people who state had finished. We have two open rolls. Really.", to: [a.id, b.id], in: all)
        #expect(out[0].text == "Well, Most people who state had finished.")
        #expect(out[1].text == "We have two open rolls. Really.")
    }

    @Test func removedSentencesAndEmptyTextGoAway() {
        #expect(TranscriptEdit.apply("We have two open rolls.", to: [a.id, b.id], in: all).map(\.id) == [b.id, c.id])
        #expect(TranscriptEdit.apply("  \n", to: [a.id, b.id], in: all) == [c])
    }

    @Test func rewritingEverythingKeepsTheTurn() {
        let out = TranscriptEdit.apply("Completely different", to: [a.id, b.id], in: all)
        #expect(out.prefix { $0.id != c.id }.map(\.text).joined(separator: " ") == "Completely different")
        #expect(out.first?.start == 0)
    }

    @Test func theRestCanGoToSomeoneElse() {
        // Between two sentences: the second changes hands, with its own time.
        let text = a.text + " " + b.text
        let between = TranscriptEdit.apply(text, to: [a.id, b.id], in: all, split: (6, "them-2"))
        #expect(between.map(\.voiceKey) == ["them", "them-2", "me"])
        #expect(between.map(\.id) == all.map(\.id))
        // In the middle of one: it becomes two, sharing its time by words.
        let inside = TranscriptEdit.apply(text, to: [a.id, b.id], in: all, split: (3, "me"))
        #expect(inside.map(\.text) == ["Most people who", "state had finished.", b.text, c.text])
        #expect(inside.map(\.voiceKey) == ["them", "me", "me", "me"])
        #expect(inside[0].end == 2 && inside[1].start == 2 && inside[1].end == 4)
    }

    @Test func anEditAndASplitTogether() {
        let out = TranscriptEdit.apply("Most people who stayed had finished. We have two open roles.", to: [a.id, b.id], in: all, split: (6, "them-3"))
        #expect(out.map(\.text) == ["Most people who stayed had finished.", "We have two open roles.", c.text])
        #expect(out[1].voiceKey == "them-3")
    }

    @Test func theCursorDecidesTheSplit() {
        let text = "Roles 🙂, right? Yes, one."
        #expect(TranscriptEdit.splitWord(at: (text as NSString).range(of: "Yes").location, in: text) == 3)
        #expect(TranscriptEdit.splitWord(at: (text as NSString).range(of: " Yes").location, in: text) == 3)
        #expect(TranscriptEdit.splitWord(at: 2, in: text) == 1) // inside "Roles"
        #expect(TranscriptEdit.splitWord(at: 0, in: text) == nil)
        #expect(TranscriptEdit.splitWord(at: (text as NSString).length, in: text) == nil)
    }

    @Test func aSplitAtEitherEndChangesNothingBefore() {
        #expect(TranscriptEdit.apply(a.text, to: [a.id], in: all, split: (0, "me")) == all)
        #expect(TranscriptEdit.apply(a.text, to: [a.id], in: all, split: (99, "me")) == all)
    }
}
