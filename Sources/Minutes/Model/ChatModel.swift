import Foundation
import MinutesCore
import Observation

/// Ask's state: saved chats, the open one, and the question being answered.
@MainActor
@Observable
final class ChatModel {
    let store: MeetingStore
    let chatStore: ChatStore

    private(set) var chats: [Chat] = []
    var selection: String?
    var draft = ""
    /// The chat whose question is being answered right now (one at a time).
    private(set) var runningChatID: String?
    private var task: Task<Void, Never>?

    init(store: MeetingStore) {
        self.store = store
        self.chatStore = ChatStore(root: store.root)
        chats = chatStore.chats()
        selection = chats.first?.id
    }

    var current: Chat? { chats.first { $0.id == selection } }
    var isRunning: Bool { runningChatID != nil }

    /// Opens a fresh chat, about a meeting or folder if given. An empty chat that's already open is reused.
    func newChat(context: ChatContext? = nil) {
        draft = ""
        if let c = current, c.messages.isEmpty, let i = chats.firstIndex(where: { $0.id == c.id }) {
            chats[i].context = context
            return
        }
        let chat = Chat(context: context)
        chats.insert(chat, at: 0)
        selection = chat.id
    }

    /// Drops a chat's meeting or folder before its first question, making it a general chat.
    func clearContext() {
        guard let c = current, c.messages.isEmpty, let i = chats.firstIndex(where: { $0.id == c.id }) else { return }
        chats[i].context = nil
    }

    func delete(_ id: String) {
        if runningChatID == id { stop() }
        try? chatStore.delete(id: id)
        chats.removeAll { $0.id == id }
        if selection == id { selection = chats.first?.id }
    }

    func send() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isRunning else { return }
        if current == nil { newChat() }
        guard var chat = current else { return }

        let earlier = chat.messages
        if chat.messages.isEmpty { chat.title = Chat.title(from: question) }
        chat.messages.append(ChatMessage(role: .user, text: question))
        let kind = ChatPrefs.selectedEngine
        let cloud = ChatPrefs.isCloud(ChatPrefs.string(ChatPrefs.localModel), known: ChatPrefs.string(ChatPrefs.knownCloudModel))
        let staysHere = kind.staysOnThisMac(cloud: cloud)
        var answer = ChatMessage(role: .assistant, text: "", engine: kind.title, stayedOnMac: staysHere)
        chat.messages.append(answer)
        chat.updatedAt = Date()
        put(chat)
        draft = ""

        guard store.loadSettings().claudeAccess else {
            answer.error = "AI access is off, so the assistant can't read any meetings. Turn it on under Settings → AI."
            update(chat.id, answer)
            return
        }

        if let why = chat.context?.unavailable(in: store) {
            answer.error = why
            update(chat.id, answer)
            return
        }

        let engine: ChatEngine
        do { engine = try ChatEngines.make(kind, store: store) }
        catch {
            Log.problem(.ask, "starting \(kind.rawValue)", error)
            answer.error = error.localizedDescription
            update(chat.id, answer)
            return
        }
        answer.engine = kind == .localServer ? "\(cloud ? "Ollama cloud model" : "Local model") · \(engine.name)" : kind.title
        let history = ChatHistory(earlier, toThisMac: staysHere, store: store)
        if let note = history.note { answer.steps.append(note) }
        update(chat.id, answer)

        let chatID = chat.id
        runningChatID = chatID
        let prompt = ChatPrompt.prompt(history: history.messages, question: question, context: chat.context)
        task = Task { [weak self] in
            var live = answer
            let began = Date()
            var outcome = "answered"
            do {
                for try await event in engine.run(prompt: prompt) {
                    switch event {
                    case .text(let t): live.text += t
                    case .answer(let t): live.text = t
                    case .step(let s): if live.steps.last != s { live.steps.append(s) }
                    case .read(let ids): live.sources = history.sources.map { Array($0.union(ids)).sorted() }
                    }
                    self?.update(chatID, live, save: false)
                }
            } catch is CancellationError {
                live.error = live.text.isEmpty ? "Stopped." : nil
                outcome = "stopped"
            } catch {
                live.error = error.localizedDescription
                // Only the kind of error: an AI tool's own message may quote the question or a meeting.
                let e = error as NSError
                outcome = "PROBLEM \(e.domain) \(e.code)"
            }
            Log.write(.ask, "\(kind.rawValue): \(outcome) after \(Int(Date().timeIntervalSince(began))) s")
            if Task.isCancelled, live.text.isEmpty { live.error = "Stopped." }
            self?.update(chatID, live)
            self?.runningChatID = nil
            self?.task = nil
        }
    }

    func stop() {
        task?.cancel()
    }

    /// Ask the same question again (after an error, or with another engine).
    func retry(_ chatID: String) {
        guard !isRunning, var chat = chats.first(where: { $0.id == chatID }),
              let lastUser = chat.messages.lastIndex(where: { $0.role == .user }) else { return }
        let question = chat.messages[lastUser].text
        chat.messages.removeSubrange(lastUser...)
        put(chat)
        selection = chatID
        draft = question
        send()
    }

    private func put(_ chat: Chat) {
        if let i = chats.firstIndex(where: { $0.id == chat.id }) { chats[i] = chat } else { chats.insert(chat, at: 0) }
        try? chatStore.save(chat)
    }

    private func update(_ chatID: String, _ message: ChatMessage, save: Bool = true) {
        guard let i = chats.firstIndex(where: { $0.id == chatID }),
              let j = chats[i].messages.firstIndex(where: { $0.id == message.id }) else { return }
        chats[i].messages[j] = message
        if save {
            chats[i].updatedAt = Date()
            try? chatStore.save(chats[i])
        }
    }
}
