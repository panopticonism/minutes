import Foundation
import Testing
@testable import MinutesCore

@Suite struct RecordingHealthTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aSideThatNeverStartsIsReportedOnce() {
        var w = SideWatch(from: t0)
        #expect(w.observe(lastAudio: nil, now: t0 + 7) == nil)
        #expect(w.observe(lastAudio: nil, now: t0 + 8) == .stopped(since: t0))
        #expect(w.observe(lastAudio: nil, now: t0 + 60) == nil)
    }

    @Test func aSwitchOfDeviceStaysQuiet() {
        var w = SideWatch(from: t0)
        #expect(w.observe(lastAudio: t0 + 10, now: t0 + 14) == nil)
        #expect(w.observe(lastAudio: t0 + 15, now: t0 + 15) == nil)
    }

    @Test func comingBackReportsWhatWasMissed() {
        var w = SideWatch(from: t0)
        #expect(w.observe(lastAudio: t0 + 10, now: t0 + 20) == .stopped(since: t0 + 10))
        #expect(w.observe(lastAudio: t0 + 50, now: t0 + 50) == .recovered(from: t0 + 10, to: t0 + 50))
        #expect(w.observe(lastAudio: t0 + 51, now: t0 + 51) == nil)
    }

    @Test func aPauseIsNotSilence() {
        var w = SideWatch(from: t0)
        w.reset(t0 + 600)
        #expect(w.observe(lastAudio: t0 + 10, now: t0 + 601) == nil)
        #expect(w.observe(lastAudio: t0 + 10, now: t0 + 608) == .stopped(since: t0 + 600))
    }

    @Test func theMenuBarMovesOnlyWithRealSound() {
        #expect(SoundLevel.step(0, of: 6) == 0)
        #expect(SoundLevel.step(0.12, of: 6) == 0) // a quiet room
        #expect(SoundLevel.step(0.21, of: 6) == 1) // the softest sound still shows
        #expect(SoundLevel.step(0.5, of: 6) == 4)
        #expect(SoundLevel.step(1, of: 6) == 6)
    }

    @Test func theMenuBarNamesTheSideThatIsMissing() {
        #expect(SoundLevel.problem([.me: .hearing, .them: .quiet]) == nil)
        #expect(SoundLevel.problem([.me: .missing, .them: .quiet]) == "No mic")
        #expect(SoundLevel.problem([.me: .hearing, .them: .missing]) == "No Mac audio")
        #expect(SoundLevel.problem([.me: .missing, .them: .missing]) == "No sound")
    }

    @Test func warningsAreSavedWithTheMeeting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(root: root)
        let m = try store.createMeeting()
        #expect(store.meeting(id: m.id)?.warnings == [])
        try store.updateMeeting(id: m.id) { $0.warnings = ["The microphone stopped."] }
        #expect(store.meeting(id: m.id)?.warnings == ["The microphone stopped."])
    }

    @Test func linesMergeInOrderWithoutEchoes() {
        var s: [Segment] = [], echoes: [Segment] = []
        let said = "we should move the launch to the first week of March"
        TranscriptMerge.insert(Segment(speaker: .me, start: 10.4, end: 14, text: said), into: &s, echoes: &echoes)
        TranscriptMerge.insert(Segment(speaker: .me, start: 20, end: 22, text: "sounds good to me"), into: &s, echoes: &echoes)
        TranscriptMerge.insert(Segment(speaker: .them, start: 10, end: 14, text: said), into: &s, echoes: &echoes)
        #expect(s.map(\.speaker) == [.them, .me])
        #expect(s.map(\.start) == [10, 20])
        #expect(echoes.map(\.start) == [10.4])
    }
}
