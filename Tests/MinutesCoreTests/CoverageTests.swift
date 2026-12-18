import Foundation
import Testing
@testable import MinutesCore

private func store() throws -> MeetingStore {
    let s = MeetingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("minutes-cov-\(UUID().uuidString)"))
    try s.ensureDirectories()
    return s
}

private func tool(_ server: MCPServer, _ name: String, _ args: [String: Any] = [:]) -> [String: Any] {
    server.handle(message: ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": name, "arguments": args]])!
}

private func text(_ reply: [String: Any]) -> String {
    (((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
}

private func isError(_ reply: [String: Any]) -> Bool { (reply["result"] as? [String: Any])?["isError"] as? Bool ?? false }

// MARK: - Saving a meeting without losing edits made elsewhere

@Suite struct MeetingUpdateTests {
    @Test func updatesKeepChangesMadeElsewhere() throws {
        let s = try store()
        let m = try s.createMeeting(title: "Recording")
        // The AI renames it over MCP while the recording session still holds the old copy…
        _ = MCPServer(store: s).callTool("set_meeting_title", arguments: ["id": m.id, "title": "Pricing call"])
        // …and the session then saves only its own field.
        let after = try s.updateMeeting(id: m.id) { $0.endedAt = Date() }
        #expect(after.title == "Pricing call")
        #expect(s.meeting(id: m.id)?.endedAt != nil)
    }

    @Test func missingMeetingsSayNotFound() throws {
        let s = try store()
        #expect(throws: StoreError.notFound("2020-01-01-000000")) {
            try s.updateMeeting(id: "2020-01-01-000000") { $0.title = "x" }
        }
        #expect(throws: StoreError.notFound("2020-01-01-000000")) {
            try s.move(meetingID: "2020-01-01-000000", toFolder: nil)
        }
        #expect(throws: StoreError.invalidID("../x")) { try s.updateMeeting(id: "../x") { _ in } }
    }

    @Test func idsAreSinglePlainNames() {
        #expect(MeetingStore.isValidID("2026-12-11-143005-2"))
        for bad in ["", ".hidden", "a/b", "a..b", "møde", String(repeating: "a", count: 129)] {
            #expect(!MeetingStore.isValidID(bad), "\(bad)")
        }
    }
}

// MARK: - Audio files start after the meeting does

@Suite struct AudioTimingTests {
    @Test func offsetsMapBetweenFileAndMeetingTime() {
        let m = Meeting(id: "x", title: "t", startedAt: Date(), audioOffsets: ["them": 2.5])
        #expect(m.audioTime(10, speaker: .them) == 7.5)
        #expect(m.meetingTime(7.5, speaker: .them) == 10)
        #expect(m.audioTime(10, speaker: .me) == 10) // no offset recorded: 0
    }

    @Test func offsetsSurviveSavingAndOldFilesLoad() throws {
        let s = try store()
        var m = try s.createMeeting(title: "t")
        m.audioOffsets = ["me": 1.25, "them": 3]
        try s.save(m)
        #expect(s.meeting(id: m.id)?.audioOffsets == ["me": 1.25, "them": 3])
        let old = #"{"id":"a","title":"t","startedAt":"2026-01-01T10:00:00Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(Meeting.self, from: Data(old.utf8)).audioOffsets.isEmpty)
    }

    @Test func speakerTurnsAreShiftedOntoTheMeetingClock() {
        // The other side's file started 3 s into the meeting. Dana speaks at 0–4 s of the file (3–7 s of the
        // meeting), Lars at 5–9 s of the file (8–12 s of the meeting).
        let turns = [SpeakerTurn(start: 0, end: 4, speaker: "dana"), SpeakerTurn(start: 5, end: 9, speaker: "lars")]
        let lines = [Segment(speaker: .them, start: 3.2, end: 6.8, text: "Dana here"),
                     Segment(speaker: .them, start: 8.2, end: 11.5, text: "Lars here")]
        let unshifted = Voices.assign(turns, to: lines)
        let shifted = Voices.assign(turns.map { $0.shifted(by: 3) }, to: lines)
        #expect(shifted.map(\.voice) == [nil, "them-2"])
        // Without the shift the first line overlaps Lars more than Dana: the bug this fixes.
        #expect(unshifted.map(\.voice) != shifted.map(\.voice))
        #expect(turns[0].shifted(by: 3) == SpeakerTurn(start: 3, end: 7, speaker: "dana"))
    }
}

// MARK: - MCP server behaviour

@Suite struct MCPBehaviourTests {
    @Test func failedToolsAnswerInTheResultSoTheAICanCorrectItself() throws {
        let server = MCPServer(store: try store())
        let missing = tool(server, "get_meeting", ["id": "2020-01-01-000000"])
        #expect(missing["error"] == nil)
        #expect(isError(missing))
        #expect(text(missing).contains("No meeting"))
        let unknown = tool(server, "delete_everything")
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32602)
    }

    @Test func instructionsDescribeSeveralSpeakers() {
        #expect(MCPServer.instructions.contains("Speaker 2"))
        #expect(!MCPServer.instructions.contains("not told apart"))
        #expect(!MCPServer.version.isEmpty)
    }

    @Test func readFolderStopsAtItsBudgetAndSaysSo() throws {
        let s = try store()
        let folder = try s.createFolder(named: "Long")
        let line = String(repeating: "word ", count: 2_000)
        for i in 0..<60 {
            var m = try s.createMeeting(startedAt: Date().addingTimeInterval(Double(-i) * 3600), title: "M\(i)", folderID: folder.id)
            m.endedAt = m.startedAt.addingTimeInterval(60)
            try s.save(m)
            try s.saveTranscript((0..<4).map { Segment(speaker: .them, start: Double($0 * 10), end: Double($0 * 10 + 5), text: line) }, id: m.id)
        }
        let out = text(tool(MCPServer(store: s), "read_folder", ["folder": "long", "sections": ["transcript"], "limit": 100]))
        #expect(out.utf8.count <= MCPServer.readFolderBudget + 50_000)
        #expect(out.contains("left out"))
        #expect(out.contains("# M0")) // newest first
        let few = text(tool(MCPServer(store: s), "read_folder", ["folder": "Long", "limit": 3]))
        #expect(few.contains("57 older meetings were left out"))
    }

    @Test func searchCanBeLimitedToAFolder() throws {
        let s = try store()
        let sales = try s.createFolder(named: "Sales")
        let a = try s.createMeeting(title: "Pricing with Acme", folderID: sales.id)
        _ = try s.createMeeting(title: "Pricing retro")
        let inSales = s.search("pricing", includeHidden: false, in: .folder(sales.id))
        #expect(inSales.map(\.meeting.id) == [a.id])
        #expect(s.search("pricing", includeHidden: false).count == 2)
        #expect(s.search("   ", includeHidden: false).isEmpty)
    }

    @Test func badArgumentsAreExplained() throws {
        let s = try store()
        _ = try s.createMeeting(title: "x")
        let server = MCPServer(store: s)
        #expect(text(tool(server, "get_meeting", ["id": "latest", "sections": ["nonsense"]])).contains("sections may contain"))
        #expect(text(tool(server, "search_meetings", ["query": " "])).contains("Missing query"))
        #expect(text(tool(server, "set_meeting_title", ["id": "latest", "title": "  "])).contains("1–200"))
        #expect(text(tool(server, "read_folder")).contains("Missing folder"))
    }
}

// MARK: - Reading what agents print

@Suite struct AgentOutputTests {
    @Test func claudeCodeStreamsTextStepsAndTheResult() {
        let delta = #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#
        #expect(ClaudeCodeOutput.parse(delta) == .events([.text("Hel")]))
        let step = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__minutes__read_folder","input":{"folder":"Sales"}}]}}"#
        #expect(ClaudeCodeOutput.parse(step) == .events([.step("Read folder “Sales”")]))
        #expect(ClaudeCodeOutput.parse(#"{"type":"result","result":"Done."}"#) == .result(.success("Done.")))
        #expect(ClaudeCodeOutput.parse(#"{"type":"result","is_error":true,"result":"Not logged in"}"#)
                == .result(.failure(AgentError("Not logged in"))))
        #expect(ClaudeCodeOutput.parse("not json") == .events([]))
        #expect(ClaudeCodeOutput.parse(#"{"type":"system"}"#) == .events([]))
    }

    @Test func opencodeTextStepsAndErrors() throws {
        #expect(try OpencodeOutput.parse(#"{"type":"text","part":{"text":"Answer"}}"#) == [.answer("Answer")])
        let calls = #"{"type":"tool_use","part":{"tool":"execute","state":{"metadata":{"metadata":{"toolCalls":[{"tool":"minutes_list_folders"}]}}}}}"#
        #expect(try OpencodeOutput.parse(calls) == [.step("Listed folders")])
        let single = #"{"type":"tool_use","part":{"tool":"minutes_search_meetings","state":{"input":{"query":"budget"}}}}"#
        #expect(try OpencodeOutput.parse(single) == [.step("Searched for “budget”")])
        #expect(throws: AgentError("Model not found")) {
            try OpencodeOutput.parse(#"{"type":"error","error":{"data":{"message":"Model not found"}}}"#)
        }
        #expect(try OpencodeOutput.parse("garbage").isEmpty)
    }

    @Test func commandLinesSplitOnQuotes() {
        #expect(CommandLineWords.split(#"codex exec --skip-git-repo-check {prompt}"#) == ["codex", "exec", "--skip-git-repo-check", "{prompt}"])
        #expect(CommandLineWords.split(#"my\ tool "two words" 'it"s'  "#) == [#"my\"#, "tool", "two words", #"it"s"#])
        #expect(CommandLineWords.split(#"a "" b"#) == ["a", "", "b"])
        #expect(CommandLineWords.split("   ").isEmpty)
    }

    @Test func ollamasCloudModelsAreRecognized() {
        for cloud in ["gpt-oss:120b-cloud", "kimi-k2:cloud", "me/Model:CLOUD", " x:1b-Cloud "] { #expect(CloudModel.isNamed(cloud), "\(cloud)") }
        for here in ["llama3.1", "llama3.1:8b", "cloud", "cloud-chat:7b", "host:5000/my-cloud", "x:local", ""] { #expect(!CloudModel.isNamed(here), "\(here)") }
        let tags = #"{"models":[{"name":"llama3.1:8b","model":"llama3.1:8b"},{"name":"mine:latest","model":"mine:latest","remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443"},{"name":"b","remote_host":""}]}"#
        #expect(CloudModel.names(inTags: Data(tags.utf8)) == ["mine:latest"])
        #expect(CloudModel.names(inTags: Data("Not found".utf8)).isEmpty)
    }

    @Test func onlyThisMacIsAllowedForTheLocalModel() throws {
        for ok in ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "http://[::1]:8080", "https://ollama.localhost/v1"] {
            #expect(throws: Never.self, "\(ok)") { try LocalAddress.validated(ok) }
        }
        for bad in ["http://example.com/v1", "http://localhost.evil.com", "http://evil.com@localhost:1", "ftp://localhost",
                    "localhost:11434", "http://192.168.1.5:11434", ""] {
            #expect(throws: AgentError.self, "\(bad)") { try LocalAddress.validated(bad) }
        }
    }
}

// MARK: - Claude Desktop's config

@Suite struct ClaudeDesktopConfigTests {
    private func object(_ d: Data) throws -> [String: Any] { try JSONSerialization.jsonObject(with: d) as! [String: Any] }

    @Test func addsMinutesAndKeepsEverythingElse() throws {
        let before = #"{"theme":"dark","mcpServers":{"burrow":{"command":"/x"},"minutes":{"command":"/old"}}}"#
        let after = try object(ClaudeDesktopConfig.adding(command: "/Apps/Minutes.app/Contents/MacOS/minutes-mcp", to: Data(before.utf8)))
        #expect(after["theme"] as? String == "dark")
        let servers = after["mcpServers"] as! [String: Any]
        #expect((servers["burrow"] as? [String: Any])?["command"] as? String == "/x")
        #expect((servers["minutes"] as? [String: Any])?["command"] as? String == "/Apps/Minutes.app/Contents/MacOS/minutes-mcp")
    }

    @Test func startsFreshButNeverOverwritesAnUnreadableFile() throws {
        for empty in [nil, Data()] as [Data?] {
            let new = try object(ClaudeDesktopConfig.adding(command: "/m", to: empty))
            #expect(((new["mcpServers"] as? [String: Any])?["minutes"] as? [String: Any])?["command"] as? String == "/m")
        }
        for bad in ["{not json", "[1,2]"] {
            #expect(throws: AgentError.self) { try ClaudeDesktopConfig.adding(command: "/m", to: Data(bad.utf8)) }
        }
    }
}

// MARK: - Noticing calls

@Suite struct CallTrackerTests {
    @Test func aBriefMicCheckIsNotACall() {
        var t = CallTracker<String>()
        #expect(t.observe("zoom") == nil)
        #expect(t.observe(nil) == nil)
        #expect(t.observe("zoom") == nil)
        #expect(t.current == nil)
    }

    @Test func twoSightingsStartFourMissesEnd() {
        var t = CallTracker<String>()
        #expect(t.observe("zoom") == nil)
        #expect(t.observe("zoom") == .started("zoom"))
        #expect(t.observe("zoom") == nil)
        // Muting for a few seconds doesn't end it.
        #expect(t.observe(nil) == nil)
        #expect(t.observe(nil) == nil)
        #expect(t.observe("zoom") == nil)
        for _ in 0..<3 { #expect(t.observe(nil) == nil) }
        #expect(t.observe(nil) == .ended("zoom"))
        #expect(t.current == nil)
    }

    @Test func switchingAppsStartsCountingAgain() {
        var t = CallTracker<String>()
        _ = t.observe("zoom")
        #expect(t.observe("teams") == nil)
        #expect(t.observe("teams") == .started("teams"))
    }

    @Test func mutingInAnAppThatReleasesTheMicIsStillACall() {
        var t = CallTracker<String>()
        _ = t.observe(["zoom"]); _ = t.observe(["zoom"])
        for _ in 0..<30 { #expect(t.observe([], playing: ["zoom"]) == nil) }
        for _ in 0..<3 { #expect(t.observe([], playing: []) == nil) }
        #expect(t.observe([], playing: []) == .ended("zoom"))
    }

    @Test func anotherAppOnTheMicDoesNotKeepACallGoing() {
        var t = CallTracker<String>()
        _ = t.observe(["zoom", "chrome"]); #expect(t.observe(["zoom", "chrome"]) == .started("zoom"))
        for _ in 0..<3 { #expect(t.observe(["chrome"]) == nil) }
        #expect(t.observe(["chrome"]) == .ended("zoom"))
        // Sound alone never starts one.
        #expect(t.observe([], playing: ["teams"]) == nil && t.observe([], playing: ["teams"]) == nil)
    }

    @Test func switchingDetectionOffForgetsTheCall() {
        var t = CallTracker<String>()
        _ = t.observe("zoom"); _ = t.observe("zoom")
        t.reset()
        #expect(t.current == nil)
        for _ in 0..<10 { #expect(t.observe(nil) == nil) } // so it's never reported as ended
    }
}

// MARK: - Formatting, citations, voices, chats, settings

@Suite struct SmallPartsTests {
    @Test func timestampsAndDurations() {
        #expect(TranscriptFormatter.timestamp(0) == "00:00")
        #expect(TranscriptFormatter.timestamp(59.9) == "00:59")
        #expect(TranscriptFormatter.timestamp(3725) == "1:02:05")
        #expect(TranscriptFormatter.timestamp(-3) == "00:00")
        #expect(TranscriptFormatter.duration(20) == "<1 min")
        #expect(TranscriptFormatter.duration(45 * 60) == "45 min")
        #expect(TranscriptFormatter.duration(95 * 60) == "1 h 35 min")
    }

    @Test func markdownHasOnlyTheSectionsAskedFor() {
        let m = Meeting(id: "a", title: "Sync", startedAt: Date(), speakerNames: ["them-2": "Lars"], attendees: ["Dana Holm"])
        let segs = [Segment(speaker: .them, start: 1, end: 2, text: "Hi", voice: "them-2")]
        let md = TranscriptFormatter.markdown(meeting: m, segments: segs, notes: "my note", summary: nil, sections: [.notes])
        #expect(md.contains("my note"))
        #expect(!md.contains("## Transcript"))
        #expect(!md.contains("## Summary"))
        #expect(md.contains("\"Lars\" is a voice on the other side"))
        #expect(md.contains("still recording"))
        #expect(md.contains("invited: Dana Holm"))
    }

    @Test func citationTimesParseOrFallBack() throws {
        #expect(Citation.time("1:02:03") == 3723)
        #expect(Citation.time("724") == 724)
        #expect(Citation.time("a:b") == nil)
        #expect(Citation.time("-5") == nil)
        #expect(Citation.time("1:2:3:4") == nil)
        #expect(Citation.parse(URL(string: "https://meeting/x?t=1")!) == nil)
        #expect(Citation.parse(URL(string: "minutes://meeting/../etc?t=1")!) == nil)
        #expect(Citation.parse(URL(string: "minutes://meeting/2026-01-01-100000")!)?.time == 0)
    }

    @Test func voicesHaveNamesAndANaturalOrder() {
        #expect(Voices.sorted(["them-10", "them-2", "them", "me", "them-2"]) == ["me", "them", "them-2", "them-10"])
        #expect(Voices.defaultName("them-3") == "Speaker 3")
        #expect(Voices.defaultName("odd") == "odd")
        #expect(Voices.speaker(of: "them-2") == .them)
        let m = Meeting(id: "a", title: "t", startedAt: Date(), speakerNames: ["them": "  "])
        #expect(m.speakerName("them") == "Them") // a blank name falls back
    }

    @Test func chatIDsCannotEscapeTheChatsFolder() throws {
        let s = try store()
        let chats = ChatStore(root: s.root)
        var bad = Chat()
        bad.id = "../../meeting"
        #expect(throws: (any Error).self) { try chats.save(bad) }
        try chats.delete(id: "../x") // ignored, not an error
        #expect(chats.chats().isEmpty)
    }

    @Test func aiAccessIsOnUntilTurnedOff() throws {
        let s = try store()
        #expect(s.loadSettings().claudeAccess)
        try s.saveSettings(SharedSettings(claudeAccess: false))
        #expect(!s.loadSettings().claudeAccess)
    }

    @Test func foldersCanBeRenamedButNotOntoAnother() throws {
        let s = try store()
        var a = try s.createFolder(named: "Sales")
        _ = try s.createFolder(named: "1:1s")
        a.name = "1:1S"
        #expect(throws: FolderError.duplicate("1:1S")) { try s.updateFolder(a) }
        a.name = "  Sales calls\n"
        try s.updateFolder(a)
        #expect(s.meetingFolder(id: a.id)?.name == "Sales calls")
        #expect(throws: FolderError.reserved("All")) { try s.createFolder(named: "All") }
        #expect(throws: FolderError.notFound) { try s.deleteFolder(id: "nope") }
    }

    @Test func vocabularySkipsCommentsAndReadsBothArrows() {
        let v = Vocabulary(parsing: "# names\nKubernetes\n\ncooper netties → Kubernetes\nfoo -> \n")
        #expect(v.terms == ["Kubernetes"])
        #expect(v.rules.map(\.heard) == ["cooper netties"])
        #expect(v.adding(["Kubernetes", "Dana"]).terms == ["Kubernetes", "Dana"])
    }

    @Test func singleWordsAreNeverEchoes() {
        let them = Segment(speaker: .them, start: 0, end: 1, text: "Okay")
        #expect(!EchoFilter.isEcho(Segment(speaker: .me, start: 1, end: 2, text: "Okay"), of: [them]))
        let far = Segment(speaker: .them, start: 100, end: 102, text: "move the launch to March")
        #expect(!EchoFilter.isEcho(Segment(speaker: .me, start: 1, end: 3, text: "move the launch to March"), of: [far]))
    }
}

@Suite struct SeveralVoicesTests {
    @Test func theFirstOtherVoiceIsSpeaker1OnlyWhenThereAreSeveral() {
        #expect(Voices.defaultName("them") == "Them")
        #expect(Voices.defaultName("them", among: ["me", "them"]) == "Them")
        #expect(Voices.defaultName("them", among: ["me", "them", "them-2"]) == "Speaker 1")
        #expect(Voices.defaultName("me", among: ["them-2"]) == "Me")
        let m = Meeting(id: "a", title: "t", startedAt: Date(), speakerNames: ["them-2": "Lars"])
        let segs = [Segment(speaker: .them, start: 0, end: 1, text: "Hi"),
                    Segment(speaker: .them, start: 2, end: 3, text: "Hello", voice: "them-2")]
        let name = m.speakerNamer(for: segs)
        #expect(name("them") == "Speaker 1")
        #expect(name("them-2") == "Lars")
        #expect(m.speakerNamer(for: [segs[0]])("them") == "Them")
        let md = TranscriptFormatter.markdown(meeting: m, segments: segs, notes: "", summary: nil)
        #expect(md.contains("\"Speaker 1\" is a voice on the other side"))
        #expect(md.contains("**Speaker 1**") || md.contains("Speaker 1:") || md.contains("Speaker 1 "))
        #expect(!md.contains("Them"))
        #expect(TranscriptFormatter.transcriptText(segs).contains("Speaker 1"))
    }

    @Test func searchShowsSpeaker1() throws {
        let s = MeetingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("minutes-sv-\(UUID().uuidString)"))
        try s.ensureDirectories()
        let m = try s.createMeeting(title: "Sync")
        try s.saveTranscript([Segment(speaker: .them, start: 0, end: 1, text: "budget is fine"),
                              Segment(speaker: .them, start: 2, end: 3, text: "agreed", voice: "them-2")], id: m.id)
        #expect(s.search("budget", includeHidden: false).first?.hits.first?.who == "Speaker 1")
    }
}

@Suite struct PausedLengthTests {
    @Test func pausedTimeIsNotPartOfTheLength() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var m = Meeting(id: "a", title: "t", startedAt: start, endedAt: start.addingTimeInterval(3600), pausedFor: 3540)
        #expect(m.duration == 60)
        #expect(TranscriptFormatter.duration(m.duration!) == "1 min")
        m.pausedFor = 0
        #expect(m.duration == 3600)
        let old = #"{"id":"a","title":"t","startedAt":"2026-01-01T10:00:00Z","endedAt":"2026-01-01T10:30:00Z"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        #expect(try d.decode(Meeting.self, from: Data(old.utf8)).duration == 1800)
        #expect(TranscriptFormatter.dateLine(m, short: true).count < TranscriptFormatter.dateLine(m).count)
    }
}
