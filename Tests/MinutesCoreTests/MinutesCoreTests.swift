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

private func call(_ server: MCPServer, _ tool: String, _ args: [String: Any]) -> (text: String, isError: Bool, rpcError: String?) {
    let reply = server.handle(message: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                        "params": ["name": tool, "arguments": args]])!
    if let e = reply["error"] as? [String: Any] { return ("", true, e["message"] as? String) }
    let r = reply["result"] as! [String: Any]
    let text = ((r["content"] as! [[String: Any]])[0]["text"] as! String)
    return (text, r["isError"] as? Bool ?? false, nil)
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
        #expect((result["tools"] as! [Any]).count == 5)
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
        #expect(call(server, "get_meeting", ["id": secret.id]).rpcError?.contains("No meeting") == true)
        #expect(!call(server, "search_meetings", ["query": "budget"]).text.contains(secret.id))
        #expect(call(server, "save_summary", ["id": secret.id, "summary": "x"]).rpcError != nil)
        #expect(store.summary(id: secret.id) == nil)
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
        #expect(call(server, "get_meeting", ["id": "../../etc"]).rpcError != nil)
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
        #expect(call(server, "list_meetings", ["from": "March"]).rpcError != nil)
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
        #expect(EchoFilter.clean([them, echo, reply]).map(\.text) == [them.text, reply.text])
        let later = Segment(speaker: .me, start: 60, end: 64, text: "Let's move the product launch to March.")
        #expect(!EchoFilter.isEcho(later, of: [them]))
    }
}
