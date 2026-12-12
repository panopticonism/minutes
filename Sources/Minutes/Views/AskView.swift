import MinutesCore
import SwiftUI

/// Ask, middle column: saved chats, newest first, on the same raised ground as the meeting list.
struct ChatsColumn: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    /// Chats whose title or any message mentions the search words.
    private var shown: [Chat] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return model.chat.chats }
        return model.chat.chats.filter { c in
            let text = ([c.title] + c.messages.map(\.text)).joined(separator: "\n")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    var body: some View {
        @Bindable var chat = model.chat
        List(selection: $chat.selection) {
            if !query.isEmpty && shown.isEmpty {
                Text("No chats mention “\(query)”.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSecondary)
                    .selectionDisabled()
            }
            if chat.chats.isEmpty {
                Text("Chats you start are kept here, on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(3)
                    .selectionDisabled()
            }
            ForEach(shown) { c in
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if chat.runningChatID == c.id { ProgressView().controlSize(.mini) }
                        Text(c.updatedAt.formatted(.relative(presentation: .named)))
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                .padding(.vertical, 3)
                .tag(c.id)
                .contextMenu {
                    Button("Delete Chat", role: .destructive) { chat.delete(c.id) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.paperRaised)
        .navigationTitle("Ask")
        // Same search field, same place, as the meeting list: the toolbar doesn't shift when you switch.
        .searchable(text: $query, placement: .sidebar, prompt: "Search chats")
        .onDeleteCommand { if let id = chat.selection { chat.delete(id) } }
        .safeAreaInset(edge: .top, spacing: 0) {
            Button { chat.newChat() } label: {
                Label("New Chat", systemImage: "square.and.pencil")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.accent)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Palette.paperRaised)
            .keyboardShortcut("n", modifiers: [.command, .option])
            .help("Start a new chat (⌥⌘N)")
        }
    }
}

/// Ask, right side: the open conversation and the question box.
struct ConversationView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let chat = model.chat
        VStack(spacing: 0) {
            if let c = chat.current, !c.messages.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(c.messages) { m in
                                MessageView(message: m, chatID: c.id).id(m.id)
                            }
                        }
                        .frame(maxWidth: 720, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 22)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: c.messages.last?.text) { proxy.scrollTo(c.messages.last?.id, anchor: .bottom) }
                    .onChange(of: c.messages.count) { proxy.scrollTo(c.messages.last?.id, anchor: .bottom) }
                    .onAppear { proxy.scrollTo(c.messages.last?.id, anchor: .bottom) }
                }
            } else {
                AskEmptyState()
            }
            Composer()
        }
    }
}

private struct MessageView: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let chatID: String

    private var running: Bool {
        model.chat.runningChatID == chatID && model.chat.current?.messages.last?.id == message.id
    }

    var body: some View {
        switch message.role {
        case .user:
            Text(message.text)
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.rule))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !message.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(message.steps.enumerated()), id: \.offset) { _, s in
                            Label(s, systemImage: "doc.text.magnifyingglass")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Palette.inkTertiary)
                        }
                    }
                }
                if !message.text.isEmpty {
                    MarkdownView(markdown: message.text)
                }
                if running && message.text.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(message.steps.isEmpty ? "Thinking…" : "Reading…")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                if let error = message.error {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.vermilion)
                            .textSelection(.enabled)
                        if !model.chat.isRunning {
                            Button("Try Again") { model.chat.retry(chatID) }
                                .controlSize(.small)
                        }
                    }
                }
                if let engine = message.engine, !running {
                    Text(engine)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AskEmptyState: View {
    @Environment(AppModel.self) private var model

    private var examples: [String] {
        var e = ["What did we decide in my latest meeting?",
                 "Summarize this week's meetings and list my action items."]
        if let f = model.folders.first(where: { !$0.hiddenFromClaude }) {
            e.append("Across “\(f.name)”, what topics keep coming up?")
        } else {
            e.append("What open questions came up in my meetings this month?")
        }
        return e
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ask about your meetings")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("The assistant searches and reads your meetings to answer. Name a folder to ask across it. Meetings and folders you hide from AI are never read.")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.inkSecondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(examples, id: \.self) { q in
                    Button {
                        model.chat.draft = q
                    } label: {
                        Label(q, systemImage: "arrow.up.left")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.inkSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.rule))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Composer: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ChatPrefs.engine) private var engine = EngineKind.claudeCode.rawValue
    @FocusState private var focused: Bool

    private var kind: EngineKind { EngineKind(rawValue: engine) ?? .claudeCode }

    var body: some View {
        @Bindable var chat = model.chat
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Ask about your meetings…", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { chat.send() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(focused ? Palette.accent.opacity(0.7) : Palette.rule, lineWidth: focused ? 1.5 : 1))
                if chat.isRunning {
                    Button { chat.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .controlSize(.large)
                        .keyboardShortcut(".", modifiers: .command)
                        .help("Stop (⌘.)")
                } else {
                    Button { chat.send() } label: { Label("Ask", systemImage: "arrow.up") }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack(spacing: 6) {
                Picker("Engine", selection: $engine) {
                    ForEach(EngineKind.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("Which AI answers. Set models and commands in Settings → AI.")
                Image(systemName: kind.symbol)
                    .foregroundStyle(kind == .localServer ? Palette.them : Palette.inkTertiary)
                Text(kind.destination)
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11.5))
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(Palette.paper)
        .overlay(alignment: .top) { Rectangle().fill(Palette.rule).frame(height: 1) }
        .onAppear { focused = true }
        .onChange(of: model.chat.selection) { focused = true }
    }
}
