import Foundation
import Network
import Testing
@testable import Minutes
@testable import MinutesCore

/// A model server on this Mac that answers each path with what the test says.
private final class FakeServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var asked: [String] = []
    var paths: [String] { lock.withLock { asked } }
    var url: String { "http://127.0.0.1:\(listener.port!.rawValue)/v1" }

    init(_ answers: [String: String]) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: .global())
            self?.receive(c, Data(), answers)
        }
        await withCheckedContinuation { cont in
            listener.stateUpdateHandler = { if case .ready = $0 { cont.resume() } }
            listener.start(queue: .global())
        }
    }

    deinit { listener.cancel() }

    private func receive(_ c: NWConnection, _ before: Data, _ answers: [String: String]) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, _, _ in
            guard let self, let data else { return c.cancel() }
            let all = before + data
            // Requests here are small: the headers, then a body as long as they say.
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return self.receive(c, all, answers) }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
            let length = head.lowercased().components(separatedBy: "content-length: ").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            guard all.count - end.upperBound >= length else { return self.receive(c, all, answers) }
            let path = head.split(separator: " ")[1]
            self.lock.withLock { self.asked.append(String(path)) }
            let body = answers[String(path)]
            let reply = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \((body ?? "").utf8.count)\r\nConnection: close\r\n\r\n\(body ?? "")"
            c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

private let answer = #"{"choices":[{"message":{"role":"assistant","content":"Hello"}}]}"#

@Suite struct LocalServerTests {
    private func ask(_ model: String, at server: FakeServer) async throws -> String {
        var text = ""
        for try await event in try LocalServerEngine(store: try tempStore(), baseURL: server.url, model: model).run(prompt: "secret") {
            if case .answer(let t) = event { text = t }
        }
        return text
    }

    @Test func aModelOnThisMacAnswers() async throws {
        let ollama = try await FakeServer(["/api/show": #"{"details":{}}"#, "/v1/chat/completions": answer])
        #expect(try await ask("llama3.1", at: ollama) == "Hello")
        let other = try await FakeServer(["/v1/chat/completions": answer]) // LM Studio: no /api/show
        #expect(try await ask("llama3.1", at: other) == "Hello")
    }

    @Test func aCloudModelIsSentNothing() async throws {
        let server = try await FakeServer(["/api/show": #"{"remote_host":"https://ollama.com:443","remote_model":"gpt-oss:120b"}"#,
                                           "/v1/chat/completions": answer])
        await #expect(throws: AgentError.self) { try await ask("gpt-oss:120b-cloud", at: server) }
        #expect(server.paths.isEmpty)
        await #expect(throws: AgentError.self) { try await ask("renamed", at: server) }
        #expect(server.paths == ["/api/show"])
    }

    @Test func anAllowedCloudModelIsUsedOnceTheUserWasTold() async throws {
        let server = try await FakeServer(["/api/show": #"{"remote_host":"https://ollama.com:443"}"#, "/v1/chat/completions": answer])
        var engine = try LocalServerEngine(store: try tempStore(), baseURL: server.url, model: "renamed")
        nonisolated(unsafe) var found: [String] = []
        engine.onCloudFound = { found.append($0) }
        engine.allowsCloud = true
        // The window said it runs on this Mac: first that's put right.
        await #expect(throws: AgentError.self) { for try await _ in engine.run(prompt: "secret") {} }
        #expect(found == ["renamed"] && server.paths == ["/api/show"])
        engine.isShownAsCloud = true
        var text = ""
        for try await event in engine.run(prompt: "secret") { if case .answer(let t) = event { text = t } }
        #expect(text == "Hello")
    }

    @Test func labelsSayWhereMeetingTextGoes() {
        #expect(ChatPrefs.isCloud("gpt-oss:120b-cloud", known: "") && ChatPrefs.isCloud("mine", known: "mine"))
        #expect(!ChatPrefs.isCloud("llama3.1", known: "mine") && !ChatPrefs.isCloud("", known: ""))
        #expect(EngineKind.localServer.destination(cloud: false).contains("Nothing leaves it"))
        #expect(EngineKind.localServer.destination(cloud: true).contains("goes to Ollama's servers"))
        #expect(EngineKind.allCases.filter { $0.staysOnThisMac(cloud: false) } == [.localServer])
        #expect(!EngineKind.allCases.contains { $0.staysOnThisMac(cloud: true) })
    }

    @Test func cloudModelsAreListedApart() async throws {
        let server = try await FakeServer(["/v1/models": #"{"data":[{"id":"llama3.1:8b"},{"id":"renamed:latest"},{"id":"kimi-k2:cloud"}]}"#,
                                           "/api/tags": #"{"models":[{"name":"llama3.1:8b"},{"name":"renamed:latest","remote_host":"https://ollama.com:443"}]}"#])
        let models = try await LocalServerEngine.models(baseURL: server.url)
        #expect(models.here == ["llama3.1:8b"])
        #expect(models.cloud == ["kimi-k2:cloud", "renamed:latest"])
    }
}

@Suite struct OpencodeConfigTests {
    @Test func agentsAreToldTheyRunInTheirOwnFolder() throws {
        #expect(ChatEngines.environment()["PWD"] == (try ChatEngines.workDir().path))
    }

    @Test func onlyTheMinutesToolsAreAllowed() throws {
        let data = try JSONSerialization.data(withJSONObject: OpencodeEngine.config(server: "/x", environment: ["A": "b"]))
        let config = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let agent = (config["agents"] as! [String: [String: Any]])[OpencodeEngine.agent]!
        // The last rule that matches wins, so the order matters.
        #expect(agent["permissions"] as! [[String: String]] == [
            ["action": "*", "resource": "*", "effect": "deny"],
            ["action": "minutes_*", "resource": "*", "effect": "allow"],
        ])
        let server = ((config["mcp"] as! [String: Any])["servers"] as! [String: [String: Any]])["minutes"]!
        #expect(server["codemode"] as? Bool == false) // scripts could reach the web
    }
}
