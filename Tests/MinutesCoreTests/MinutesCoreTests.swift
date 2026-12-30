import Foundation
import Testing
@testable import MinutesCore

private func tempStore() throws -> MeetingStore {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-tests-\(UUID().uuidString)")
    let store = MeetingStore(root: dir)
    try store.ensureDirectories()
    return store
}

private func sample(_ store: MeetingStore, title: String, hidden: Bool = false, at date: Date = Date()) throws -> Meeting {
    var m = try store.createMeeting(startedAt: date, title: title)
    m.endedAt = date.addingTimeInterval(1800)
    m.hiddenFromClaude = hidden
    try store.save(m)
    try store.saveTranscript([
        Segment(speaker: .them, start: 1, end: 4, text: "Can we move the launch to March?"),
        Segment(speaker: .me, start: 5, end: 8, text: "Yes, if the budget is approved."),
        Segment(speaker: .me, start: 9, end: 10, text: "I'll ask finance."),
    ], id: m.id)
    try store.saveNotes("- launch → March\n- ask finance", id: m.id)
    return m
}

/// A tool call over MCP. `rpcError` is a protocol error (unknown tool); `toolError` is a failed tool,
/// reported in the result so the AI can read it.
private func call(_ server: MCPServer, _ tool: String, _ args: [String: Any])
    -> (text: String, isError: Bool, rpcError: String?, toolError: String?) {
    let reply = server.handle(message: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                        "params": ["name": tool, "arguments": args]])!
    if let e = reply["error"] as? [String: Any] { return ("", true, e["message"] as? String, nil) }
    let r = reply["result"] as! [String: Any]
    let text = ((r["content"] as! [[String: Any]])[0]["text"] as! String)
    let isError = r["isError"] as? Bool ?? false
    return (text, isError, nil, isError ? text : nil)
}

@Suite struct StoreTests {
    @Test func idsCannotEscapeTheFolder() {
        #expect(MeetingStore.isValidID("2026-12-11-143005"))
        #expect(MeetingStore.isValidID("2026-12-11-143005-2"))
        for bad in ["", "..", "../x", "a/b", ".hidden", "a\\b", "~", "a b", "æøå"] {
            #expect(!MeetingStore.isValidID(bad), "\(bad)")
        }
    }

    // Note: `trash(id:)` isn't exercised here because it would move test folders into the user's real Trash.
    @Test func roundTrip() throws {
        let store = try tempStore()
        let m = try sample(store, title: "Planning")
        #expect(store.meetings().map(\.id) == [m.id])
        #expect(store.transcript(id: m.id).count == 3)
        #expect(store.notes(id: m.id).contains("finance"))
        #expect(store.summary(id: m.id) == nil)
        let perms = try FileManager.default.attributesOfItem(atPath: store.folder(for: m.id).path)[.posixPermissions] as? Int
        #expect(perms == 0o700)
    }

    @Test func sameSecondGetsUniqueIDs() throws {
        let store = try tempStore()
        let d = Date()
        let a = try store.createMeeting(startedAt: d)
        let b = try store.createMeeting(startedAt: d)
        #expect(a.id != b.id)
    }

    @Test func searchIsCaseAndAccentInsensitive() throws {
        let store = try tempStore()
        let m = try sample(store, title: "Café sync")
        #expect(store.search("cafe", includeHidden: false).first?.meeting.id == m.id)
        #expect(store.search("BUDGET approved", includeHidden: false).first?.hits.first?.speaker == .me)
        #expect(store.search("budget giraffe", includeHidden: false).isEmpty)
    }

    @Test func turnsMergeSameSpeaker() {
        let segs = [
            Segment(speaker: .me, start: 0, end: 2, text: "Hello"),
            Segment(speaker: .me, start: 2.5, end: 4, text: "there."),
            Segment(speaker: .them, start: 5, end: 6, text: "Hi!"),
        ]
        let text = TranscriptFormatter.transcriptText(segs)
        #expect(text == "[00:00] Me: Hello there.\n[00:05] Them: Hi!")
        #expect(TranscriptFormatter.timestamp(3725) == "1:02:05")
    }
}

@Suite struct MCPTests {
    @Test func initializeNegotiatesVersion() {
        let server = MCPServer(store: try! tempStore())
        let r = server.handle(message: ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                        "params": ["protocolVersion": "2025-06-18"]])!
        #expect((r["result"] as! [String: Any])["protocolVersion"] as? String == "2025-06-18")
        let unknown = server.handle(message: ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                              "params": ["protocolVersion": "1999-01-01"]])!
        #expect((unknown["result"] as! [String: Any])["protocolVersion"] as? String == MCPServer.legacyVersions[0])
        #expect(server.handle(message: ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    }

    @Test func modernRequestsGetMeta() {
        let server = MCPServer(store: try! tempStore())
        let r = server.handle(message: ["jsonrpc": "2.0", "id": "a", "method": "tools/list",
                                        "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": MCPServer.modernVersion]]])!
        let result = r["result"] as! [String: Any]
        #expect(result["resultType"] as? String == "complete")
        #expect((result["tools"] as! [Any]).count == MCPServer.tools.count)
        let bad = server.handle(message: ["jsonrpc": "2.0", "id": "b", "method": "tools/list",
                                          "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2099-01-01"]]])!
        #expect((bad["error"] as! [String: Any])["code"] as? Int == -32022)
    }

    @Test func lineTransportRoundTrip() throws {
        let server = MCPServer(store: try tempStore())
        let out = server.handle(line: #"{"jsonrpc":"2.0","id":7,"method":"ping"}"#)!
        #expect(!out.contains("\n"))
        let obj = try JSONSerialization.jsonObject(with: Data(out.utf8)) as! [String: Any]
        #expect(obj["id"] as? Int == 7)
        #expect(server.handle(line: "not json")!.contains("-32700"))
    }

    @Test func hiddenMeetingsAreInvisible() throws {
        let store = try tempStore()
        let visible = try sample(store, title: "Roadmap", at: Date().addingTimeInterval(-3600))
        let secret = try sample(store, title: "Salary talk", hidden: true)
        let server = MCPServer(store: store)

        let list = call(server, "list_meetings", [:]).text
        #expect(list.contains(visible.id) && !list.contains(secret.id) && !list.contains("Salary"))

        // "latest" skips the newer, hidden meeting
        #expect(call(server, "get_meeting", ["id": "latest"]).text.contains("Roadmap"))
        #expect(call(server, "get_meeting", ["id": secret.id]).toolError?.contains("No meeting") == true)
        #expect(!call(server, "search_meetings", ["query": "budget"]).text.contains(secret.id))
        #expect(call(server, "save_summary", ["id": secret.id, "summary": "x"]).toolError != nil)
        #expect(store.summary(id: secret.id) == nil)
    }

    @Test func searchLinksToEachMeeting() throws {
        let store = try tempStore()
        let m = try store.createMeeting(title: "Weekly"), secret = try store.createMeeting(title: "Secret pricing")
        try store.updateMeeting(id: secret.id) { $0.hiddenFromClaude = true }
        try store.saveSummary((1...6).map { "- pricing \($0)" }.joined(separator: "\n"), id: m.id)
        try store.saveTranscript([Segment(speaker: .them, start: 65, end: 70, text: "Pricing comes later.")], id: m.id)
        func links(_ version: String) -> [[String: Any]] {
            let server = MCPServer(store: store)
            _ = server.handle(message: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": version]])
            let r = server.handle(message: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "search_meetings", "arguments": ["query": "pricing"]]])
            return ((r?["result"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "resource_link" }
        }
        let found = links("2025-06-18")
        #expect(found.map { $0["name"] as? String } == [m.id])
        #expect(found.first?["uri"] as? String == "minutes://meeting/\(m.id)?t=01:05" && found.first?["description"] as? String == "Pricing comes later.")
        #expect(links("2024-11-05").isEmpty)
    }

    @Test func accessSwitchRefusesEverything() throws {
        let store = try tempStore()
        let m = try sample(store, title: "Roadmap")
        try store.saveSettings(SharedSettings(claudeAccess: false))
        let server = MCPServer(store: store)
        for (tool, args) in [("list_meetings", [:]), ("get_meeting", ["id": m.id]), ("search_meetings", ["query": "x"])] as [(String, [String: Any])] {
            let r = call(server, tool, args)
            #expect(r.isError && r.text.contains("turned off"))
        }
    }

    @Test func writesTouchOnlySummaryAndTitle() throws {
        let store = try tempStore()
        let m = try sample(store, title: "Roadmap")
        let server = MCPServer(store: store)
        #expect(!call(server, "save_summary", ["id": m.id, "summary": "## Decisions\n- March launch"]).isError)
        #expect(store.summary(id: m.id)?.contains("March launch") == true)
        #expect(!call(server, "set_meeting_title", ["id": m.id, "title": "Launch timing"]).isError)
        #expect(store.meeting(id: m.id)?.title == "Launch timing")
        #expect(store.transcript(id: m.id).count == 3)
        #expect(store.notes(id: m.id).contains("finance"))
        #expect(call(server, "get_meeting", ["id": "../../etc"]).toolError != nil)
        #expect(call(server, "delete_meeting", ["id": m.id]).rpcError?.contains("Unknown tool") == true)
    }

    @Test func listFiltersByDate() throws {
        let store = try tempStore()
        let cal = Calendar.current
        let old = cal.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 10))!
        let new = cal.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 10))!
        let a = try sample(store, title: "Old", at: old)
        let b = try sample(store, title: "New", at: new)
        let server = MCPServer(store: store)
        let r = call(server, "list_meetings", ["from": "2026-03-01", "to": "2026-03-09"]).text
        #expect(r.contains(b.id) && !r.contains(a.id))
        #expect(call(server, "list_meetings", ["from": "March"]).toolError != nil)
    }
}

@Suite struct EchoTests {
    @Test func micCopyOfTheirSpeechIsAnEcho() {
        let them = Segment(speaker: .them, start: 10, end: 14, text: "Let's move the product launch to March.")
        let echo = Segment(speaker: .me, start: 10.4, end: 14.5, text: "let's move the product lunch to March")
        let reply = Segment(speaker: .me, start: 15, end: 17, text: "Sounds good, I'll tell finance.")
        let short = Segment(speaker: .me, start: 11, end: 11.5, text: "March")
        #expect(EchoFilter.isEcho(echo, of: [them]))
        #expect(!EchoFilter.isEcho(reply, of: [them]))
        #expect(!EchoFilter.isEcho(short, of: [them]))
        let later = Segment(speaker: .me, start: 60, end: 64, text: "Let's move the product launch to March.")
        #expect(!EchoFilter.isEcho(later, of: [them]))
    }

    /// Words a quarter of a second apart, as the speech model reports them.
    private func line(_ speaker: Speaker, at start: Double, _ text: String) -> Segment {
        let words = text.split(separator: " ").enumerated().map { TimedWord(String($1), at: start + Double($0) * 0.25) }
        return Segment(speaker: speaker, start: start, end: words.last!.start + 0.25, text: text, words: words)
    }

    @Test func answersThatReuseTheQuestionAreKept() {
        let question = line(.them, at: 2, "Do you think we can ship the new billing page by Friday, or do you want to move it to next week?")
        for answer in ["I think we can do it by Friday", "Yes we can", "No, we want to move it to next week", "Can you move it?", "Next week"] {
            // Right after the question, with and without the time of each word.
            let exact = line(.me, at: question.end + 0.3, answer)
            #expect(!EchoFilter.isEcho(exact, of: [question]), "\(answer)")
            var rough = exact, roughQuestion = question
            rough.words = []
            roughQuestion.words = []
            if answer.split(separator: " ").count > 2 { #expect(!EchoFilter.isEcho(rough, of: [roughQuestion]), "\(answer)") }
        }
    }

    @Test func theUsersOwnQuestionIsKeptWhenTheOtherSideRepeatsIt() {
        var s: [Segment] = [], echoes: [Segment] = []
        TranscriptMerge.insert(line(.me, at: 10, "Can we move the launch to March?"), into: &s, echoes: &echoes)
        TranscriptMerge.insert(line(.them, at: 12.5, "Can we move the launch to March? I think so."), into: &s, echoes: &echoes)
        #expect(s.map(\.speaker) == [.me, .them])
        #expect(echoes.isEmpty)
    }

    @Test func aGarbledCopyHeardAMomentLaterIsAnEcho() {
        let said = line(.them, at: 2, "we should move the launch to the first week of March")
        #expect(EchoFilter.isEcho(line(.me, at: 2.2, "we should move the lunch to the first weak of March"), of: [said]))
        // Split into two lines by the speech model, the second one still lines up.
        #expect(EchoFilter.isEcho(line(.me, at: 2 + 5 * 0.25 + 0.25, "to the first week of March"), of: [said]))
    }

    @Test func echoesCanBePutBack() throws {
        let store = MeetingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.root) }
        let m = try store.createMeeting()
        var s: [Segment] = [], echoes: [Segment] = []
        for l in [line(.them, at: 5, "shall we start with the budget"), line(.me, at: 5.2, "shall we start with the budget"), line(.me, at: 9, "go ahead")] {
            TranscriptMerge.insert(l, into: &s, echoes: &echoes)
        }
        try store.saveTranscript(s, id: m.id)
        try store.saveEchoes(echoes, id: m.id)
        #expect(store.transcript(id: m.id).map(\.text) == ["shall we start with the budget", "go ahead"])
        #expect(store.echoes(id: m.id).count == 1)
        try store.restoreEchoes(id: m.id)
        #expect(store.transcript(id: m.id).map(\.speaker) == [.them, .me, .me])
        #expect(store.echoes(id: m.id).isEmpty)
    }
}

@Suite struct FolderTests {
    @Test func namesAreCheckedAndUnique() throws {
        let store = try tempStore()
        let sales = try store.createFolder(named: "  Sales calls ")
        #expect(sales.name == "Sales calls")
        #expect(throws: FolderError.duplicate("sales CALLS")) { try store.createFolder(named: "sales CALLS") }
        #expect(throws: FolderError.reserved("Unfiled")) { try store.createFolder(named: "Unfiled") }
        #expect(throws: FolderError.badName) { try store.createFolder(named: "   ") }
        var renamed = sales
        renamed.name = "Sales"
        try store.updateFolder(renamed)
        #expect(store.folders().map(\.name) == ["Sales"])
    }

    @Test func scopesFilterMeetings() throws {
        let store = try tempStore()
        let f = try store.createFolder(named: "1:1s")
        let a = try sample(store, title: "Filed")
        _ = try sample(store, title: "Loose")
        try store.move(meetingID: a.id, toFolder: f.id)
        #expect(store.meetings(in: .folder(f.id), includeHidden: true).map(\.title) == ["Filed"])
        #expect(store.meetings(in: .unfiled, includeHidden: true).map(\.title) == ["Loose"])
        #expect(store.search("budget", includeHidden: true, in: .folder(f.id)).map(\.meeting.title) == ["Filed"])
    }

    @Test func deletingAHiddenFolderKeepsItsMeetingsHidden() throws {
        let store = try tempStore()
        var f = try store.createFolder(named: "Personal")
        f.hiddenFromClaude = true
        try store.updateFolder(f)
        let m = try sample(store, title: "Doctor")
        try store.move(meetingID: m.id, toFolder: f.id)
        try store.deleteFolder(id: f.id)
        let after = try #require(store.meeting(id: m.id))
        #expect(after.folderID == nil)
        #expect(after.hiddenFromClaude)
        #expect(store.meetings().count == 1) // the meeting itself is never deleted
    }

    @Test func hiddenFoldersAreInvisibleToClaude() throws {
        let store = try tempStore()
        var personal = try store.createFolder(named: "Personal")
        personal.hiddenFromClaude = true
        try store.updateFolder(personal)
        let secret = try sample(store, title: "Doctor")
        try store.move(meetingID: secret.id, toFolder: personal.id)
        let server = MCPServer(store: store)

        #expect(!call(server, "list_folders", [:]).text.contains("Personal"))
        #expect(!call(server, "list_meetings", [:]).text.contains("Doctor"))
        #expect(call(server, "search_meetings", ["query": "budget"]).text.contains("No meetings"))
        #expect(call(server, "get_meeting", ["id": secret.id]).toolError?.contains("No meeting") == true)
        #expect(call(server, "read_folder", ["folder": "Personal"]).toolError?.contains("No folder named") == true)
        #expect(call(server, "save_summary", ["id": secret.id, "summary": "x"]).toolError != nil)
    }

    @Test func claudeCanWorkPerFolder() throws {
        let store = try tempStore()
        let sales = try store.createFolder(named: "Sales calls")
        let a = try sample(store, title: "Acme intro")
        let b = try sample(store, title: "Standup")
        try store.move(meetingID: a.id, toFolder: sales.id)
        try store.saveSummary("Acme wants a pilot in Q1.", id: a.id)
        let server = MCPServer(store: store)

        let folders = call(server, "list_folders", [:]).text
        #expect(folders.contains("Sales calls: 1 meeting"))
        #expect(folders.contains("Unfiled: 1 meeting"))

        let listed = call(server, "list_meetings", ["folder": "sales calls"]).text
        #expect(listed.contains(a.id) && !listed.contains(b.id))
        #expect(call(server, "list_meetings", ["folder": "Unfiled"]).text.contains(b.id))
        #expect(call(server, "list_meetings", ["folder": "Nope"]).toolError?.contains("No folder named") == true)

        let read = call(server, "read_folder", ["folder": "Sales calls"]).text
        #expect(read.contains("Acme wants a pilot"))
        #expect(read.contains("ask finance"))          // notes are in by default
        #expect(!read.contains("Can we move the launch")) // transcripts only on request
        #expect(!read.contains("Standup"))
        let withTranscript = call(server, "read_folder", ["folder": "Sales calls", "sections": ["transcript"]]).text
        #expect(withTranscript.contains("Can we move the launch"))

        let found = call(server, "search_meetings", ["query": "budget", "folder": "Sales calls"]).text
        #expect(found.contains("Acme intro") && !found.contains("Standup"))
        #expect(call(server, "get_meeting", ["id": a.id]).text.contains("folder: Sales calls"))
    }

    @Test func claudeCannotChangeFolders() {
        let names = MCPServer.tools.compactMap { $0["name"] as? String }
        #expect(names.allSatisfy { !$0.contains("move") && !$0.contains("delete") && !$0.contains("create") })
    }
}

@Suite struct ChatTests {
    @Test func chatsRoundTripOwnerOnly() throws {
        let store = try tempStore()
        let chats = ChatStore(root: store.root)
        var c = Chat()
        c.title = Chat.title(from: "What did we decide about the launch?\nAnd who owns it?")
        c.messages = [ChatMessage(role: .user, text: "What did we decide?"),
                      ChatMessage(role: .assistant, text: "March.", steps: ["Read the latest meeting"], engine: "Claude Code")]
        try chats.save(c)
        let loaded = chats.chats()
        #expect(loaded.count == 1)
        #expect(loaded[0].title == "What did we decide about the launch?")
        #expect(loaded[0].messages.map(\.text) == ["What did we decide?", "March."])
        #expect(loaded[0].messages[1].steps == ["Read the latest meeting"])
        let attrs = try FileManager.default.attributesOfItem(atPath: chats.dir.appendingPathComponent("\(c.id).json").path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: chats.dir.path)
        #expect((dirAttrs[.posixPermissions] as? Int) == 0o700)
        try chats.delete(id: c.id)
        #expect(chats.chats().isEmpty)
        try chats.delete(id: "../../etc") // ignored, never escapes the folder
    }

    @Test func longTitlesAreShortened() {
        let t = Chat.title(from: String(repeating: "word ", count: 30))
        #expect(t.count <= 60)
        #expect(t.hasSuffix("…"))
        #expect(Chat.title(from: "   ") == "New Chat")
    }

    @Test func promptCarriesEarlierTurnsButNotErrors() {
        var failed = ChatMessage(role: .assistant, text: "")
        failed.error = "Couldn't reach the server"
        let history = [ChatMessage(role: .user, text: "Who owns the launch?"),
                       ChatMessage(role: .assistant, text: "Sam does."),
                       ChatMessage(role: .user, text: "And the budget?"),
                       failed]
        let p = ChatPrompt.prompt(history: history, question: "When is it due?")
        #expect(p.contains("User: Who owns the launch?"))
        #expect(p.contains("Assistant: Sam does."))
        #expect(!p.contains("Couldn't reach"))
        #expect(p.hasSuffix("When is it due?"))
        #expect(ChatPrompt.prompt(history: [], question: "Hi") == "Hi")
        // Old turns drop off first when the history is too long.
        let long = (0..<50).map { ChatMessage(role: .user, text: "question \($0) " + String(repeating: "x", count: 1000)) }
        let trimmed = ChatPrompt.prompt(history: long, question: "Now?", maxHistoryCharacters: 5000)
        #expect(trimmed.contains("question 49"))
        #expect(!trimmed.contains("question 0 "))
    }

    @Test func scopedChatsTellTheAgentWhatTheyAreAbout() throws {
        let meeting = ChatContext(kind: .meeting, ref: "2026-12-11-100000", label: "Launch sync · 11 Dec")
        let p = ChatPrompt.prompt(history: [], question: "What was decided?", context: meeting)
        #expect(p.contains("id 2026-12-11-100000"))
        #expect(p.hasSuffix("What was decided?"))
        let folder = ChatPrompt.prompt(history: [], question: "Themes?", context: ChatContext(kind: .folder, ref: "Sales", label: "Sales"))
        #expect(folder.contains("folder “Sales”"))
        // The context is saved with the chat.
        let store = try tempStore()
        let chats = ChatStore(root: store.root)
        try chats.save(Chat(context: meeting))
        #expect(chats.chats().first?.context == meeting)
    }

    @Test func stepsDescribeToolsFromAnyAgent() {
        #expect(ChatPrompt.describe(tool: "mcp__minutes__read_folder", arguments: ["folder": "Sales"]) == "Read folder “Sales”")
        #expect(ChatPrompt.describe(tool: "minutes.search_meetings", arguments: ["query": "launch", "folder": "Team"]) == "Searched for “launch” in “Team”")
        #expect(ChatPrompt.describe(tool: "get_meeting", arguments: ["id": "latest"]) == "Read the latest meeting")
    }

    @Test func inProcessToolsKeepTheSameRules() throws {
        let store = try tempStore()
        _ = try sample(store, title: "Launch sync")
        _ = try sample(store, title: "Secret 1:1", hidden: true)
        let server = MCPServer(store: store)
        let listed = server.callTool("list_meetings", arguments: [:])
        #expect(!listed.isError)
        #expect(listed.text.contains("Launch sync"))
        #expect(!listed.text.contains("Secret"))
        #expect(server.callTool("delete_meeting", arguments: [:]).isError)
        try store.saveSettings(SharedSettings(claudeAccess: false))
        let off = server.callTool("list_meetings", arguments: [:])
        #expect(off.isError)
        #expect(off.text.contains("AI access is turned off"))
    }
}

@Suite struct VoiceTests {
    @Test func turnsSplitByVoiceAndUseNames() {
        let segs = [
            Segment(speaker: .them, start: 0, end: 2, text: "Hi."),
            Segment(speaker: .them, start: 2, end: 4, text: "Hello there.", voice: "them-2"),
            Segment(speaker: .them, start: 4, end: 6, text: "Shall we start?", voice: "them-2"),
            Segment(speaker: .me, start: 6, end: 8, text: "Yes."),
        ]
        let turns = TranscriptFormatter.turns(segs)
        #expect(turns.map(\.voice) == ["them", "them-2", "me"])
        #expect(turns[1].segmentIDs.count == 2)
        var m = Meeting(id: "2026-12-12-100000", title: "Sync", startedAt: Date())
        m.speakerNames = ["them": "Dana"]
        let text = TranscriptFormatter.transcriptText(segs, names: m.speakerNamer(for: segs))
        #expect(text.contains("Dana: Hi."))
        #expect(text.contains("Speaker 2: Hello there. Shall we start?"))
        #expect(text.contains("Me: Yes."))
        #expect(TranscriptFormatter.markdown(meeting: m, segments: segs, notes: "", summary: nil).contains("\"Dana\" is a voice on the other side"))
    }

    @Test func oldFilesStillLoad() throws {
        let json = #"{"id":"2026-12-12-100000","title":"Old","startedAt":"2026-12-12T09:00:00Z","hiddenFromClaude":false}"#
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let m = try d.decode(Meeting.self, from: Data(json.utf8))
        #expect(m.speakerNames.isEmpty && m.attendees.isEmpty && m.calendarEventID == nil)
        let seg = try JSONDecoder().decode(Segment.self, from: Data(#"{"id":"\#(UUID().uuidString)","speaker":"them","start":1,"end":2,"text":"x"}"#.utf8))
        #expect(seg.voice == nil && seg.voiceKey == "them")
    }

    @Test func searchNamesWhoSaidIt() throws {
        let store = try tempStore()
        var m = try store.createMeeting(title: "Pricing")
        m.speakerNames = ["them-2": "Lars"]
        try store.save(m)
        try store.saveTranscript([Segment(speaker: .them, start: 5, end: 6, text: "The pilot costs less.", voice: "them-2")], id: m.id)
        let hit = try #require(store.search("pilot", includeHidden: false).first?.hits.first)
        #expect(hit.who == "Lars")
    }
}

@Suite struct VocabularyTests {
    // A tiny stand-in dictionary: these count as real words.
    let realWords: Set<String> = ["tomorrow", "and", "will", "review", "the", "rollout", "with", "group", "team", "at",
                                  "cooper", "netties", "post", "cuban", "needs", "is", "a", "database", "doing"]
    func isWord(_ w: String) -> Bool { realWords.contains(w.lowercased()) }

    @Test func fixesCloseMishearingsButNotRealWords() {
        let v = Vocabulary(parsing: "Kubernetes\nNovozymes\nOisín\nQdrant\n# a comment\n")
        let heard = "Tomorrow, Siobhan and Doisin will review the Kubernet's rollout with the group team at Novizzymes."
        #expect(v.correct(heard, isWord: isWord)
                == "Tomorrow, Siobhan and Oisín will review the Kubernetes rollout with the group team at Novozymes.")
    }

    @Test func rulesReplaceExactPhrases() {
        let v = Vocabulary(parsing: "cooper netties -> Kubernetes\ngroup team → Qdrant team")
        #expect(v.rules.count == 2)
        #expect(v.correct("Cooper  netties is doing the group team review", isWord: isWord) == "Kubernetes is doing the Qdrant team review")
    }

    @Test func joinsSplitWordsAndFixesCase() {
        let v = Vocabulary(terms: ["PostgreSQL"])
        #expect(v.correct("postgre sql is a database", isWord: isWord) == "PostgreSQL is a database")
    }

    @Test func leavesShortWordsAndEmptyListsAlone() {
        #expect(Vocabulary(terms: ["Bo"]).correct("go to bo", isWord: isWord) == "go to bo")
        #expect(Vocabulary().correct("unchanged", isWord: isWord) == "unchanged")
        #expect(Vocabulary(terms: ["Dana"]).adding(["Lars", "Dana"]).terms == ["Dana", "Lars"])
    }
}

@Suite struct AskExtrasTests {
    @Test func citationsRoundTrip() throws {
        let url = try #require(Citation.url(meetingID: "2026-12-11-0930-acme", time: 724))
        #expect(url.absoluteString == "minutes://meeting/2026-12-11-0930-acme?t=12:04")
        let c = try #require(Citation.parse(url))
        #expect(c.meetingID == "2026-12-11-0930-acme" && c.time == 724)
        #expect(Citation.parse(URL(string: "minutes://meeting/abc?t=1:02:03")!)?.time == 3723)
        #expect(Citation.parse(URL(string: "minutes://meeting/abc?t=90")!)?.time == 90)
        #expect(Citation.parse(URL(string: "https://example.com/meeting/abc")!) == nil)
        #expect(Citation.parse(URL(string: "minutes://meeting/..%2Fetc?t=1")!) == nil)
    }

    @Test func promptsMatchTitleFirst() {
        let found = SavedPrompt.matching("act", in: SavedPrompt.builtIn)
        #expect(found.first?.title == "Action items")
        #expect(SavedPrompt.matching("", in: SavedPrompt.builtIn).count == SavedPrompt.builtIn.count)
        #expect(SavedPrompt.matching("email", in: SavedPrompt.builtIn).map(\.title) == ["Follow-up email"])
    }
}

@Suite struct SpeakerAssignTests {
    func seg(_ s: Speaker, _ start: TimeInterval, _ end: TimeInterval, voice: String? = nil) -> Segment {
        var x = Segment(speaker: s, start: start, end: end, text: "x")
        x.voice = voice
        return x
    }

    @Test func labelsByOverlapInOrderOfFirstSpeaking() {
        let segments = [seg(.them, 0, 4), seg(.me, 4, 6), seg(.them, 6, 9), seg(.them, 10, 12), seg(.them, 14.5, 14.9)]
        let turns = [SpeakerTurn(start: 0, end: 4.2, speaker: "S7"),
                     SpeakerTurn(start: 5.8, end: 9.5, speaker: "S2"),
                     SpeakerTurn(start: 9.6, end: 12, speaker: "S7"),
                     SpeakerTurn(start: 15, end: 16, speaker: "S9")]
        let out = Voices.assign(turns, to: segments)
        #expect(out.map(\.voiceKey) == ["them", "me", "them-2", "them", "them-3"])
    }

    @Test func oneVoiceMeansPlainThem() {
        let segments = [seg(.them, 0, 4, voice: "them-2"), seg(.them, 5, 8)]
        let out = Voices.assign([SpeakerTurn(start: 0, end: 9, speaker: "A")], to: segments)
        #expect(out.map(\.voiceKey) == ["them", "them"])
    }

    @Test func linesFarFromAnyTurnStayThem() {
        let segments = [seg(.them, 0, 2), seg(.them, 3, 5), seg(.them, 30, 31)]
        let turns = [SpeakerTurn(start: 0, end: 2, speaker: "A"), SpeakerTurn(start: 3, end: 5, speaker: "B")]
        #expect(Voices.assign(turns, to: segments).map(\.voiceKey) == ["them", "them-2", "them"])
    }
}

@Suite struct VoiceRecognitionTests {
    /// A unit vector mostly along axis `i`, with a little of axis `j`.
    func v(_ i: Int, _ j: Int = 0, _ mix: Float = 0) -> [Float] {
        var x = [Float](repeating: 0, count: 8)
        x[i] = 1
        x[j] += mix
        return x
    }

    @Test func assignmentReportsEachSpeakersKey() {
        var a = Segment(speaker: .them, start: 0, end: 2, text: "x")
        var b = Segment(speaker: .them, start: 3, end: 5, text: "y")
        a.voice = nil; b.voice = nil
        let turns = [SpeakerTurn(start: 0, end: 2, speaker: "S4"), SpeakerTurn(start: 3, end: 5, speaker: "S1")]
        #expect(Voices.assignment(turns, to: [a, b]).keys == ["S4": "them", "S1": "them-2"])
        #expect(Voices.assignment([turns[0]], to: [a]).keys == ["S4": "them"])
    }

    @Test func namesKnownVoicesOnceEach() {
        let prints = [Voiceprint(name: "Dana", samples: [v(1)]), Voiceprint(name: "Lars", samples: [v(2)])]
        let voices = ["them": v(2, 3, 0.2), "them-2": v(1), "them-3": v(5)]
        #expect(VoiceMatch.names(for: voices, from: prints) == ["them": "Lars", "them-2": "Dana"])
        // Two voices close to Dana: only the closer one gets the name.
        let twins = ["them": v(1), "them-2": v(1, 4, 0.3)]
        #expect(VoiceMatch.names(for: twins, from: prints) == ["them": "Dana"])
    }

    @Test func unclearVoicesStayUnnamed() {
        // Equally like two people: no name rather than a guess.
        let prints = [Voiceprint(name: "Dana", samples: [v(1)]), Voiceprint(name: "Lars", samples: [v(2)])]
        var between = [Float](repeating: 0, count: 8)
        between[1] = 1; between[2] = 1
        #expect(VoiceMatch.names(for: ["them": between], from: prints).isEmpty)
        #expect(VoiceMatch.names(for: ["them": v(6)], from: prints).isEmpty)
    }

    @Test func learningMergesByNameAndKeepsFewSamples() throws {
        let store = try tempStore()
        try store.learnVoice("Dana", sample: v(1))
        try store.learnVoice("dana ", sample: v(1))          // same sample, any case: nothing new
        try store.learnVoice("Dana", sample: v(1, 2, 0.1))
        #expect(store.voiceprints().count == 1)
        #expect(store.voiceprints()[0].samples.count == 2)
        for k in 0..<20 { try store.learnVoice("Dana", sample: v(1, 3, Float(k) / 100)) }
        #expect(store.voiceprints()[0].samples.count == Voiceprint.maxSamples)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.voicesURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
        try store.forgetVoice(id: store.voiceprints()[0].id)
        #expect(store.voiceprints().isEmpty)
    }
}
