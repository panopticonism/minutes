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
                        Text(c.updatedAt.formatted(.relative(presentation: .named))
                             + (c.context.map { " · " + ($0.kind == .folder ? $0.label : String($0.label.split(separator: "·").first ?? "").trimmingCharacters(in: .whitespaces)) } ?? ""))
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkSecondary)
                            .lineLimit(1)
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
                    .environment(\.openURL, OpenURLAction { url in
                        // Citations jump to the moment in the meeting; web links open in the browser; nothing else opens.
                        if model.openCitation(url) { return .handled }
                        return url.scheme == "https" || url.scheme == "http" ? .systemAction : .discarded
                    })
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
                .contextMenu {
                    Button("Save as Prompt") { model.prompts.add(title: "", text: message.text) }
                        .help("Pick it later by typing / in the question box")
                    Button("Ask Again") { model.chat.draft = message.text }
                }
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

    private var context: ChatContext? { model.chat.current?.context }

    private var heading: String {
        switch context?.kind {
        case .meeting?: "Ask about this meeting"
        case .folder?: "Ask about “\(context!.label)”"
        case nil: "Ask about your meetings"
        }
    }

    private var blurb: String {
        switch context?.kind {
        case .meeting?: "The assistant reads this meeting's transcript, notes and summary to answer."
        case .folder?: "The assistant reads the meetings in this folder to answer. Hidden meetings are never read."
        case nil: "The assistant searches and reads your meetings to answer. Name a folder to ask across it. Meetings and folders you hide from AI are never read."
        }
    }

    private var examples: [String] {
        switch context?.kind {
        case .meeting?:
            return ["What was decided?",
                    "List the action items, with who owns each.",
                    "What questions were left open?"]
        case .folder?:
            return ["What topics keep coming up?",
                    "Summarize the most recent meetings.",
                    "What open questions run across these meetings?"]
        case nil: break
        }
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
                Text(heading)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(blurb)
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
    @State private var highlighted = 0

    @AppStorage(ChatPrefs.localModel) private var localModel = ""
    @AppStorage(ChatPrefs.knownCloudModel) private var knownCloudModel = ""

    private var kind: EngineKind { EngineKind(rawValue: engine) ?? .claudeCode }
    private var cloud: Bool { ChatPrefs.isCloud(localModel, known: knownCloudModel) }

    /// What's typed after a leading "/", while picking a saved prompt.
    private var slashQuery: String? {
        let d = model.chat.draft
        guard d.hasPrefix("/"), !d.contains("\n") else { return nil }
        return String(d.dropFirst())
    }

    private var matches: [SavedPrompt] {
        slashQuery.map { SavedPrompt.matching($0, in: model.prompts.prompts) } ?? []
    }

    private func pick(_ p: SavedPrompt) {
        model.chat.draft = p.text
        highlighted = 0
        focused = true
    }

    private func submit() {
        if slashQuery != nil {
            if matches.indices.contains(highlighted) { pick(matches[highlighted]) }
            return
        }
        model.chat.send()
    }

    var body: some View {
        @Bindable var chat = model.chat
        let context = chat.current?.context
        VStack(alignment: .leading, spacing: 8) {
            if let context { ContextChip(context: context, removable: chat.current?.messages.isEmpty ?? false) }
            if slashQuery != nil {
                PromptPicker(prompts: matches, highlighted: highlighted, pick: pick)
            }
            // One box: the question, with a round send button in its corner (stop while answering).
            HStack(alignment: .bottom, spacing: 8) {
                TextField((context?.kind == .meeting ? "Ask about this meeting"
                           : context?.kind == .folder ? "Ask about this folder" : "Ask about your meetings")
                          + " — or type / for a saved prompt",
                          text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { submit() }
                    .onKeyPress(.downArrow) {
                        guard slashQuery != nil, !matches.isEmpty else { return .ignored }
                        highlighted = min(highlighted + 1, matches.count - 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard slashQuery != nil, !matches.isEmpty else { return .ignored }
                        highlighted = max(highlighted - 1, 0)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        guard slashQuery != nil, matches.indices.contains(highlighted) else { return .ignored }
                        pick(matches[highlighted])
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        guard slashQuery != nil else { return .ignored }
                        chat.draft = ""
                        return .handled
                    }
                    .onChange(of: slashQuery) { highlighted = 0 }
                    .padding(.vertical, 6)
                SendButton(running: chat.isRunning,
                           canSend: slashQuery == nil && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           send: { submit() }, stop: { chat.stop() })
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(focused ? Palette.accent.opacity(0.7) : Palette.rule, lineWidth: focused ? 1.5 : 1))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            HStack(spacing: 6) {
                Picker("Engine", selection: $engine) {
                    ForEach(EngineKind.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("Which AI answers. Set models and commands in Settings → AI.")
                Image(systemName: kind.symbol(cloud: cloud))
                    .foregroundStyle(kind.staysOnThisMac(cloud: cloud) ? Palette.them : Palette.inkTertiary)
                Text(kind.destination(cloud: cloud))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Menu {
                    ForEach(model.prompts.prompts) { p in Button(p.title) { pick(p) } }
                    Divider()
                    SettingsLink { Text("Edit Prompts") }
                } label: {
                    Label("Prompts", systemImage: "text.badge.star")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Saved prompts. Type / in the question box to pick one.")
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

/// Shows what a chat is about, above the question box. Before the first question it can be removed.
private struct ContextChip: View {
    @Environment(AppModel.self) private var model
    let context: ChatContext
    let removable: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: context.kind == .meeting ? "waveform" : "folder")
                .foregroundStyle(Palette.accent)
            Text("About")
                .foregroundStyle(Palette.inkTertiary)
            Text(context.label)
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            if removable {
                Button { model.chat.clearContext() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.inkTertiary)
                }
                .buttonStyle(.plain)
                .help("Ask about all meetings instead")
                .accessibilityLabel("Ask about all meetings instead")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Palette.paperRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.rule))
        .accessibilityElement(children: .combine)
    }
}

/// Round send button in the question box: an accent arrow when there's a question, a quiet outline
/// when the box is empty, and a stop square while an answer is being written.
private struct SendButton: View {
    let running: Bool
    let canSend: Bool
    let send: () -> Void
    let stop: () -> Void

    var body: some View {
        Button(action: running ? stop : send) {
            Image(systemName: running ? "stop.fill" : "arrow.up")
                .font(.system(size: running ? 10 : 13, weight: .bold))
                .foregroundStyle(running ? Palette.paper : canSend ? Color.white : Palette.inkTertiary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(running ? Palette.ink : canSend ? Palette.accent : Palette.paper))
                .overlay(Circle().strokeBorder(running || canSend ? Color.clear : Palette.rule))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!running && !canSend)
        .keyboardShortcut(running ? KeyboardShortcut(".", modifiers: .command) : KeyboardShortcut(.return, modifiers: .command))
        .help(running ? "Stop (⌘.)" : "Ask (Return)")
        .accessibilityLabel(running ? "Stop" : "Ask")
        .animation(.easeOut(duration: 0.12), value: canSend)
        .animation(.easeOut(duration: 0.12), value: running)
    }
}

/// The saved prompts that match what's typed after "/", above the question box.
private struct PromptPicker: View {
    let prompts: [SavedPrompt]
    let highlighted: Int
    let pick: (SavedPrompt) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if prompts.isEmpty {
                Text("No saved prompt matches. Add prompts in Settings → AI, or right-click a question you asked.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(10)
            }
            ForEach(Array(prompts.prefix(7).enumerated()), id: \.element.id) { i, p in
                Button { pick(p) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(i == highlighted ? Color.white : Palette.ink)
                        Text(p.text)
                            .font(.system(size: 11.5))
                            .foregroundStyle(i == highlighted ? Color.white.opacity(0.8) : Palette.inkSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(i == highlighted ? Palette.accent : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("↑↓ to choose · Return or Tab to use · Esc to cancel")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)
                .padding(.horizontal, 10)
                .padding(.top, 4)
        }
        .padding(6)
        .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.rule))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Saved prompts")
    }
}
