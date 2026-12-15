import Foundation
import Testing
@testable import MinutesCore

/// Lines 0…n-1, one every 30 seconds, alternating speakers so each line is its own turn.
private func lines(_ n: Int, length: Int = 40) -> [ChapterPlanner.Line] {
    let segs = (0..<n).map { i in
        Segment(speaker: i % 2 == 0 ? .me : .them, start: Double(i) * 30, end: Double(i) * 30 + 20,
                text: String(repeating: "w", count: length))
    }
    return ChapterPlanner.lines(segs, names: { $0 == "me" ? "Me" : "Them" })
}

@Suite struct ChapterPlannerTests {
    @Test func linesAreNumberedTimedAndCut() {
        let segs = [Segment(speaker: .me, start: 0, end: 5, text: "Hello there"),
                    Segment(speaker: .them, start: 187, end: 190, text: String(repeating: "a", count: 500))]
        let l = ChapterPlanner.lines(segs, names: { $0 == "me" ? "Me" : "Dana" })
        #expect(l.map(\.number) == [0, 1])
        #expect(l[0].text == "0 [00:00] Me: Hello there")
        #expect(l[1].text.hasPrefix("1 [03:07] Dana: aaa"))
        #expect(l[1].text.hasSuffix("…"))
        #expect(l[1].start == 187)
    }

    @Test func windowFitsTheBudgetAndAlwaysTakesOneLine() {
        let l = lines(20)  // each line is about 55 characters
        let w = ChapterPlanner.window(l, from: 0, budget: 300)
        #expect(w.startIndex == 0)
        #expect(w.map(\.text.count).reduce(0) { $0 + $1 + 1 } <= 300)
        #expect(w.count > 1)
        #expect(ChapterPlanner.window(l, from: 5, budget: 1).count == 1)
        #expect(ChapterPlanner.window(l, from: 18, budget: 10_000).indices == 18..<20)
    }

    @Test func nextWindowRestartsAtTheLastSubject() {
        let l = lines(20)
        let w = l[0..<10]
        let g = [ChapterPlanner.Guess(line: 0, title: "Roadmap"), .init(line: 6, title: "Pricing"), .init(line: 15, title: "Elsewhere")]
        let step = ChapterPlanner.advance(window: w, guesses: g, isLast: false, previous: nil)
        #expect(step.keep == [g[0]])
        #expect(step.next == 6)
        #expect(step.previous == "Roadmap")
    }

    @Test func windowWithoutANewSubjectMovesOn() {
        let l = lines(20)
        let none = ChapterPlanner.advance(window: l[10..<15], guesses: [], isLast: false, previous: "Pricing")
        #expect(none.keep.isEmpty && none.next == 15 && none.previous == "Pricing")
        // A subject starting at the window's first line can't restart there (that would never end).
        let first = ChapterPlanner.advance(window: l[10..<15], guesses: [.init(line: 10, title: "Hiring")], isLast: false, previous: "Pricing")
        #expect(first.keep.map(\.line) == [10] && first.next == 15 && first.previous == "Hiring")
        // The last window keeps everything.
        let last = ChapterPlanner.advance(window: l[15..<20], guesses: [.init(line: 17, title: "Bugs")], isLast: true, previous: nil)
        #expect(last.keep.map(\.line) == [17] && last.next == 20)
    }

    @Test func neighbourhoodStaysBetweenTheOtherGuesses() {
        let l = lines(40)
        let g = [ChapterPlanner.Guess(line: 0, title: "A"), .init(line: 12, title: "B"), .init(line: 16, title: "C")]
        #expect(ChapterPlanner.neighbourhood(of: 1, in: g, lines: l, radius: 8).indices == 4..<16)
        #expect(ChapterPlanner.neighbourhood(of: 2, in: g, lines: l, radius: 8).indices == 13..<25)
        #expect(ChapterPlanner.neighbourhood(of: 2, in: g, lines: l, radius: 30).indices == 13..<40)
    }

    @Test func orderedDropsRepeatedLines() {
        let g = ChapterPlanner.ordered([.init(line: 9, title: "B"), .init(line: 0, title: "A"), .init(line: 9, title: "B again")])
        #expect(g.map(\.line) == [0, 9])
    }

    @Test func chaptersAreCleanedUp() {
        let l = lines(30)  // 30 s apart
        let c = ChapterPlanner.chapters(from: [
            .init(line: 2, title: " 'q1 roadmap.' "),   // first chapter moves to the start
            .init(line: 8, title: "Pricing"),
            .init(line: 9, title: "Too soon"),          // 30 s after Pricing: too short, folded in
            .init(line: 12, title: "pricing"),          // same subject again
            .init(line: 99, title: "Nowhere"),          // no such line
            .init(line: 20, title: "  "),               // no title
            .init(line: 25, title: "Hiring"),
        ], lines: l)
        #expect(c == [Chapter(start: 0, title: "Q1 roadmap"), Chapter(start: 240, title: "Pricing"), Chapter(start: 750, title: "Hiring")])
        #expect(ChapterPlanner.chapters(from: [], lines: l).isEmpty)
        #expect(ChapterPlanner.chapters(from: [.init(line: 1, title: "A")], lines: []).isEmpty)
    }

    @Test func longTitlesAreShortened() {
        let t = ChapterPlanner.tidy(String(repeating: "word ", count: 30))
        #expect(t.count <= 61 && t.hasSuffix("…"))
    }
}

@Suite struct ChapterStorageTests {
    @Test func savedRemovedAndInTheMarkdown() throws {
        let s = MeetingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("minutes-ch-\(UUID().uuidString)"))
        try s.ensureDirectories()
        let m = try s.createMeeting(title: "Weekly")
        #expect(s.chapters(id: m.id).isEmpty)
        let ch = [Chapter(start: 0, title: "Roadmap"), Chapter(start: 187, title: "Pricing")]
        try s.saveChapters(ch, id: m.id)
        #expect(s.chapters(id: m.id) == ch)
        let md = TranscriptFormatter.markdown(meeting: m, segments: [], notes: "", summary: nil, chapters: ch)
        #expect(md.contains("## Chapters\n\n- 00:00 Roadmap\n- 03:07 Pricing\n"))
        #expect(!TranscriptFormatter.markdown(meeting: m, segments: [], notes: "", summary: nil).contains("Chapters"))
        try s.saveChapters([], id: m.id)
        #expect(s.chapters(id: m.id).isEmpty)
        try s.saveChapters([], id: m.id) // removing twice is fine
    }

    @Test func aiToolsSeeChapters() throws {
        let s = MeetingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("minutes-ch-\(UUID().uuidString)"))
        try s.ensureDirectories()
        let m = try s.createMeeting(title: "Weekly")
        try s.saveChapters([Chapter(start: 65, title: "Hiring")], id: m.id)
        let r = MCPServer(store: s).handle(message: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                     "params": ["name": "get_meeting", "arguments": ["id": m.id]]])!
        let text = (((r["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(text.contains("- 01:05 Hiring"))
    }
}

@Suite struct QuickOpenTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func item(_ title: String, _ kind: QuickOpen.Kind = .meeting, daysAgo: Double, keywords: String = "") -> QuickOpen.Item {
        QuickOpen.Item(kind: kind, id: title, title: title, detail: "", date: now.addingTimeInterval(-daysAgo * 86_400), keywords: keywords)
    }

    @Test func bestMatchesFirstThenNewest() {
        let items = [item("Weekly product sync", daysAgo: 1), item("Product meeting", daysAgo: 7),
                     item("Product meeting", .folder, daysAgo: 0), item("Sales: reproduct demo", daysAgo: 0),
                     item("Hiring", daysAgo: 2)]
        let r = QuickOpen.results(items, query: "prod")
        // Title starts with it (newest first), then a word starts with it, then anywhere.
        #expect(r.map(\.title) == ["Product meeting", "Product meeting", "Weekly product sync", "Sales: reproduct demo"])
        #expect(r.first?.kind == .folder)
    }

    @Test func everyWordMustMatchAndCaseAndAccentsDontMatter() {
        let items = [item("Café planning", daysAgo: 1), item("Planning", daysAgo: 0)]
        #expect(QuickOpen.results(items, query: "CAFE plan").map(\.title) == ["Café planning"])
        #expect(QuickOpen.results(items, query: "cafe zebra").isEmpty)
    }

    @Test func keywordsFindByDateOrFolder() {
        let items = [item("Standup", daysAgo: 1, keywords: "Mon 14 Dec 14 December Engineering"), item("Retro", daysAgo: 0)]
        #expect(QuickOpen.results(items, query: "14 dec").map(\.title) == ["Standup"])
        #expect(QuickOpen.results(items, query: "engineering").map(\.title) == ["Standup"])
    }

    @Test func emptyQueryGivesTheNewest() {
        let items = (0..<40).map { item("M\($0)", daysAgo: Double($0)) }
        let r = QuickOpen.results(items.shuffled(), query: "  ", limit: 5)
        #expect(r.map(\.title) == ["M0", "M1", "M2", "M3", "M4"])
    }
}
