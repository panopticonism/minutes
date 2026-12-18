import Foundation
import Testing
@testable import MinutesCore

private func tempStore() throws -> MeetingStore {
    let store = MeetingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("minutes-safety-\(UUID().uuidString)"))
    try store.ensureDirectories()
    return store
}

private let damaged = Data("{\"cut off".utf8)

/// What AI may read is decided by files. When one can't be read, AI is kept out.
@Suite struct PrivacyFilesTests {
    @Test func aDamagedSettingsFileTurnsAIAccessOff() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        #expect(s.loadSettings().claudeAccess && s.settingsAreReadable) // none yet: the default
        for content in [damaged, Data(), Data("{}".utf8)] {
            try content.write(to: s.settingsURL)
            #expect(!s.loadSettings().claudeAccess)
        }
        try damaged.write(to: s.settingsURL)
        #expect(!s.settingsAreReadable)
        #expect(MCPServer(store: s).callTool("list_meetings", arguments: [:]).isError)
    }

    @Test func aDamagedFolderListFallsBackToItsCopy() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        var f = try s.createFolder(named: "Private")
        f.hiddenFromClaude = true
        try s.updateFolder(f)
        try damaged.write(to: s.foldersURL)
        #expect(s.folders().map(\.id) == [f.id] && s.folders()[0].hiddenFromClaude)
        #expect(s.foldersAreReadable)
    }

    @Test func withoutAnyFolderListNothingIsShownOrOverwritten() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        var f = try s.createFolder(named: "Private")
        f.hiddenFromClaude = true
        try s.updateFolder(f)
        let secret = try s.createMeeting(title: "Salaries", folderID: f.id)
        let plain = try s.createMeeting(title: "Standup")
        try damaged.write(to: s.foldersURL)
        try damaged.write(to: s.foldersBackupURL)

        let server = MCPServer(store: s)
        let list = server.callTool("list_meetings", arguments: [:]).text
        #expect(list.contains("Standup") && !list.contains("Salaries"))
        #expect(server.callTool("get_meeting", arguments: ["id": secret.id]).isError)
        #expect(!server.callTool("get_meeting", arguments: ["id": plain.id]).isError)
        #expect(throws: StoreError.foldersUnreadable) { try s.createFolder(named: "New") }
        #expect(throws: StoreError.foldersUnreadable) { try s.deleteFolder(id: f.id) }
        #expect(throws: StoreError.foldersUnreadable) { try s.setHidden(false, id: secret.id) }
        #expect(try Data(contentsOf: s.foldersURL) == damaged)
    }

    @Test func aMeetingWhoseFolderIsGoneStaysHiddenUntilTheUserShowsIt() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let m = try s.createMeeting(folderID: "gone")
        #expect(s.isHiddenFromClaude(m, folders: s.folders()))
        let shown = try s.setHidden(false, id: m.id)
        #expect(shown.folderID == nil)
        #expect(!s.isHiddenFromClaude(shown, folders: s.folders()))
    }

    @Test func aDamagedVoiceListIsNotOverwritten() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        try damaged.write(to: s.voicesURL)
        #expect(throws: StoreError.voicesUnreadable) { try s.learnVoice("Dana", sample: [1, 2]) }
        #expect(try Data(contentsOf: s.voicesURL) == damaged)
    }

    @Test func changesFromSeveralPlacesAllStay() async throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let m = try s.createMeeting()
        let root = s.root
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask { // each with a store of its own, like the app and the MCP server
                    _ = try? MeetingStore(root: root).updateMeeting(id: m.id) { $0.speakerNames["them-\(i)"] = "x" }
                }
            }
        }
        #expect(s.meeting(id: m.id)?.speakerNames.count == 40)
    }

    @Test func hugeNumbersFromAnAIAreHarmless() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        _ = try s.createMeeting(title: "Standup")
        for limit in [1e30, -1e30, .nan, .infinity] as [Double] {
            #expect(MCPServer(store: s).callTool("list_meetings", arguments: ["limit": limit]).text.contains("Standup"))
        }
    }
}

@Suite struct RecoveryTests {
    @Test func aRecordingThatWasCutOffIsFinished() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let m = try s.createMeeting(startedAt: Date(timeIntervalSince1970: 1_800_000_000), title: "Cut off")
        try s.updateMeeting(id: m.id) { $0.audioOffsets = ["me": 2]; $0.pausedFor = 60 }
        try s.saveTranscript([Segment(speaker: .me, start: 5, end: 100, text: "hello")], id: m.id)
        #expect(s.interrupted().map(\.id) == [m.id])
        let done = try #require(try s.closeInterrupted(id: m.id, audio: [.me: 300], warning: "Cut off."))
        #expect(done.duration == 302)
        #expect(done.warnings == ["Cut off."])
        #expect(s.interrupted().isEmpty)
    }

    @Test func audioLeftInItsRecordingFormatIsFound() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let m = try s.createMeeting()
        try s.updateMeeting(id: m.id) { $0.endedAt = Date() }
        #expect(s.interrupted().isEmpty)
        try Data([1]).write(to: s.liveAudioURL(for: m.id, speaker: .them))
        #expect(s.interrupted().map(\.id) == [m.id])
    }

    @Test func nothingRecordedIsNotKept() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let m = try s.createMeeting()
        #expect(try s.closeInterrupted(id: m.id, audio: [.me: 0], warning: "") == nil)
        let unreadable = try s.createMeeting()
        try Data("never closed".utf8).write(to: s.audioURL(for: unreadable.id, speaker: .me))
        #expect(try s.closeInterrupted(id: unreadable.id, audio: [:], warning: "Cut off.") != nil)
        try s.saveNotes("remember this", id: m.id)
        #expect(try s.closeInterrupted(id: m.id, audio: [:], warning: "Cut off.") != nil)
    }

    @Test func aMeetingBeingRecordedIsLeftToItsRecorder() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let m = try s.createMeeting()
        var recorder = s.recordingLock(for: m.id)
        #expect(recorder != nil)
        #expect(s.recordingLock(for: m.id) == nil)
        recorder = nil // it ended, or crashed
        #expect(s.recordingLock(for: m.id) != nil)
    }
}

@Suite struct DeadlineTests {
    @Test func somethingThatNeverReturnsIsNotWaitedFor() async {
        let began = ContinuousClock.now
        let answer = await withDeadline(.milliseconds(100)) { () -> Int in
            await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + 3) { c.resume(returning: 1) } }
        }
        #expect(answer == nil)
        #expect(ContinuousClock.now - began < .seconds(2))
    }

    @Test func anAnswerInTimeIsPassedOn() async {
        #expect(await withDeadline(.seconds(5)) { 7 } == 7)
    }
}

@Suite struct ChatHistoryTests {
    private func turn(_ q: String, _ a: String, sources: [String]?, local: Bool = false, at: Date = Date()) -> [ChatMessage] {
        [ChatMessage(role: .user, text: q, createdAt: at),
         ChatMessage(role: .assistant, text: a, engine: local ? "Local model · x" : "Claude Code", createdAt: at, sources: sources, stayedOnMac: local)]
    }

    @Test func answersAboutAMeetingThatIsHiddenNowAreLeftOut() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let a = try s.createMeeting(title: "A"), b = try s.createMeeting(title: "B")
        let all = turn("about a?", "a says", sources: [a.id]) + turn("about b?", "b says", sources: [b.id])
        var h = ChatHistory(all, toThisMac: false, store: s)
        #expect(h.messages == all && h.sources == [a.id, b.id] && h.note == nil)

        try s.setHidden(true, id: a.id)
        h = ChatHistory(all, toThisMac: true, store: s) // a local model isn't told either
        #expect(h.messages.map(\.text) == ["about b?", "b says"])
        #expect(h.sources == [b.id] && h.leftOutHidden && h.note != nil)

        try FileManager.default.removeItem(at: s.folder(for: b.id)) // deleted
        #expect(ChatHistory(all, toThisMac: false, store: s).messages.isEmpty)
    }

    @Test func hidingAFolderCountsToo() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        var f = try s.createFolder(named: "Private")
        let m = try s.createMeeting(folderID: f.id)
        let all = turn("q", "a", sources: [m.id])
        #expect(ChatHistory(all, toThisMac: false, store: s).messages.count == 2)
        #expect(ChatContext(kind: .folder, ref: "Private", label: "Private").unavailable(in: s) == nil)
        #expect(ChatContext(kind: .meeting, ref: m.id, label: "x").unavailable(in: s) == nil)
        f.hiddenFromClaude = true
        try s.updateFolder(f)
        #expect(ChatHistory(all, toThisMac: false, store: s).messages.isEmpty)
        #expect(ChatContext(kind: .folder, ref: "Private", label: "Private").unavailable(in: s) != nil)
        #expect(ChatContext(kind: .meeting, ref: m.id, label: "x").unavailable(in: s) != nil)
    }

    @Test func whenItIsNotKnownWhatAnAnswerReadAnyHiddenMeetingCounts() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let m = try s.createMeeting(startedAt: Date(timeIntervalSinceNow: -3600))
        let before = turn("old", "from before the meeting", sources: nil, at: Date(timeIntervalSinceNow: -7200))
        let after = turn("new", "maybe about it", sources: nil)
        #expect(ChatHistory(before + after, toThisMac: false, store: s).messages.count == 4)
        #expect(ChatHistory(before + after, toThisMac: false, store: s).sources == nil)
        try s.setHidden(true, id: m.id)
        #expect(ChatHistory(before + after, toThisMac: false, store: s).messages == before)
    }

    @Test func answersFromThisMacStayOnIt() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        var old = turn("older", "before it was noted", sources: [], local: true)
        old[1].stayedOnMac = nil
        let all = old + turn("private?", "private", sources: [], local: true) + turn("open?", "open", sources: [])
        let away = ChatHistory(all, toThisMac: false, store: s)
        #expect(away.messages.map(\.text) == ["open?", "open"])
        #expect(away.leftOutLocal && !away.leftOutHidden)
        #expect(ChatHistory(all, toThisMac: true, store: s).messages == all)
    }

    @Test func theServerNotesWhichMeetingsItHandsOut() throws {
        let s = try tempStore()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let f = try s.createFolder(named: "Sales")
        let a = try s.createMeeting(title: "Alpha", folderID: f.id), b = try s.createMeeting(title: "Beta")
        let server = MCPServer(store: s)
        let log = ReadLog(url: s.root.appendingPathComponent("read.txt"))
        #expect(log.take() == nil) // nobody kept track
        func read(_ tool: String, _ args: [String: Any]) -> [String]? {
            log.begin()
            server.onRead = log.add
            _ = server.callTool(tool, arguments: args)
            return log.take()
        }
        #expect(read("list_folders", [:]) == [])
        #expect(read("get_meeting", ["id": a.id]) == [a.id])
        #expect(read("read_folder", ["folder": "Sales"]) == [a.id])
        #expect(read("search_meetings", ["query": "beta"]) == [b.id])
        #expect(read("list_meetings", [:]) == [a.id, b.id].sorted())
        try s.setHidden(true, id: a.id)
        #expect(read("get_meeting", ["id": a.id]) == [])
    }
}
