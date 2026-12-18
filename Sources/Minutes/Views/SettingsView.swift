import AppKit
import MinutesCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            RecordingSettings().tabItem { Label("Recording", systemImage: "waveform") }
            AISettings().tabItem { Label("AI", systemImage: "bubble.left.and.text.bubble.right") }
            PrivacySettings().tabItem { Label("Privacy", systemImage: "lock") }
        }
        .frame(width: 560)
        .scenePadding()
    }
}

struct GeneralSettings: View {
    @AppStorage(Prefs.appearance) private var appearance = AppearanceChoice.dark.rawValue

    var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) {
                ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text("Minutes is designed dark first. The sidebar stays cobalt in every appearance.")
                .font(.caption).foregroundStyle(.secondary)
            GlobalKeysSettings()
            Section {
                Toggle("Open Minutes at login", isOn: Binding(
                    get: { loginItem },
                    set: { on in
                        loginError = LoginItem.set(on)
                        loginItem = LoginItem.isEnabled
                    }))
                Text(loginError ?? "Minutes starts in the menu bar, ready for your next meeting. Closing the window always leaves it there; choose Quit Minutes from its menu to stop it.")
                    .font(.caption).foregroundStyle(loginError == nil ? .secondary : Color.red)
            }
            Section("Log") {
                Button("Show Log in Finder") { Log.show() }
                Text("What Minutes did and what went wrong, for tracking down problems. It never holds what was said, meeting titles or people's names, and it stays on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { loginItem = LoginItem.isEnabled }
    }

    @State private var loginItem = false
    @State private var loginError: String?
}

struct RecordingSettings: View {
    @AppStorage(Prefs.localeID) private var localeID = ""
    @AppStorage(Prefs.echoCancellation) private var echoCancellation = false
    @AppStorage(Prefs.keepAudio) private var keepAudio = true
    @AppStorage(Prefs.vocabulary) private var vocabulary = ""
    @AppStorage(Prefs.separateSpeakers) private var separateSpeakers = true
    @State private var locales: [Locale] = []

    var body: some View {
        Form {
            Picker("Transcription language", selection: $localeID) {
                Text("Automatic (\(name(Prefs.defaultLocale)))").tag("")
                ForEach(locales, id: \.identifier) { Text(name($0)).tag($0.identifier) }
            }
            Toggle("macOS echo cancellation (experimental)", isOn: $echoCancellation)
            Text("Minutes already drops lines the mic picked up from your speakers. This also asks macOS to filter them out of the audio, but on some setups it stops the microphone working. Not needed with headphones.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Keep audio recordings", isOn: $keepAudio)
            Text("On (default): saved as me.m4a and them.m4a in the meeting's folder, owner-only, and playable from the meeting. Off: audio is only used for live transcription and never written to disk.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Tell apart people on the other side", isOn: $separateSpeakers)
                .disabled(!keepAudio || !SpeakerSeparation.isAvailable)
            Text(!SpeakerSeparation.isAvailable
                 ? "This copy of Minutes was built without the speaker models."
                 : "After a meeting, Minutes listens to the saved audio of the other side on this Mac and labels who said what: Them, Speaker 2, Speaker 3… Rename them from the transcript. Needs Keep audio recordings.")
                .font(.caption).foregroundStyle(.secondary)
            KnownVoicesSettings(available: keepAudio && separateSpeakers && SpeakerSeparation.isAvailable)
            CallSettings()
            CalendarSettings()
            Section("Words and names") {
                TextEditor(text: $vocabulary)
                    .font(.system(size: 12.5, design: .monospaced))
                    .frame(minHeight: 90)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("Words and names")
                Text("One per line. Minutes fixes close mishearings that aren't real words, like “Kubernet's” → “Kubernetes”. For ones it can't catch, write what it hears and what you mean: `cooper netties -> Kubernetes`. Names of people invited to the meeting in your calendar are added automatically.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            locales = await LiveTranscriber.supportedLocales()
                .sorted { name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending }
        }
    }

    private func name(_ l: Locale) -> String {
        // Drop "@rg=…" and other keywords (a region override in System Settings) before naming it.
        let id = String(l.identifier.split(separator: "@").first ?? Substring(l.identifier))
        return Locale.current.localizedString(forIdentifier: id) ?? id
    }
}

struct AISettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Toggle("Allow AI to read meetings", isOn: Binding(get: { model.claudeAccess }, set: { model.setClaudeAccess($0) }))
                Text(model.claudeAccess
                     ? "Ask and any app you connect can list, search and read meetings you haven't hidden, and save a summary or title when you ask. They can't change transcripts or notes, move anything, or delete anything."
                     : "No AI can see any meetings: Ask and every connected app are refused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            EngineSettings()
            PromptSettings()
            ConnectSettings()
        }
        .formStyle(.grouped)
    }
}

/// Which AI answers under Ask, and its options.
private struct EngineSettings: View {
    @AppStorage(ChatPrefs.engine) private var engine = EngineKind.claudeCode.rawValue
    @AppStorage(ChatPrefs.claudeModel) private var claudeModel = ""
    @AppStorage(ChatPrefs.opencodeModel) private var opencodeModel = ""
    @AppStorage(ChatPrefs.localURL) private var localURL = ChatPrefs.defaultLocalURL
    @AppStorage(ChatPrefs.localModel) private var localModel = ""
    @AppStorage(ChatPrefs.customCommand) private var customCommand = ""
    @AppStorage(ChatPrefs.allowsCloudModels) private var allowsCloud = false
    @AppStorage(ChatPrefs.knownCloudModel) private var knownCloudModel = ""
    @State private var localModels: [String] = []
    @State private var cloudModels: [String] = []
    @State private var localStatus: String?

    private var kind: EngineKind { EngineKind(rawValue: engine) ?? .claudeCode }
    private var cloud: Bool { isCloud(localModel) }
    private func isCloud(_ model: String) -> Bool { cloudModels.contains(model) || ChatPrefs.isCloud(model, known: knownCloudModel) }

    private var pickable: [String] {
        Set(localModels + (allowsCloud ? cloudModels : []) + (localModel.isEmpty ? [] : [localModel])).sorted()
    }

    var body: some View {
        Section {
            Picker("Engine", selection: $engine) {
                ForEach(EngineKind.allCases) { Text($0.title).tag($0.rawValue) }
            }
            switch kind {
            case .claudeCode:
                installed("claude", name: "Claude Code")
                TextField("Model", text: $claudeModel, prompt: Text("Default (e.g. sonnet, opus)"))
                note("Runs Claude Code in the background with your Claude login, given only the Minutes tools: no shell, files or web. Chats aren't saved in Claude Code's history.")
            case .opencode:
                installed("opencode", name: "opencode")
                TextField("Model", text: $opencodeModel, prompt: Text("Default (provider/model, e.g. ollama/llama3.1)"))
                note("Runs opencode with the models you set up there, given only the Minutes tools: no shell, files or web.")
            case .localServer:
                TextField("Server", text: $localURL, prompt: Text(ChatPrefs.defaultLocalURL))
                HStack {
                    Picker("Model", selection: $localModel) {
                        if localModel.isEmpty { Text("Choose a model").tag("") }
                        ForEach(pickable, id: \.self) { Text(isCloud($0) ? "\($0) (cloud)" : $0).tag($0) }
                    }
                    Button("Refresh") { Task { await refreshModels() } }
                }
                if let localStatus { note(localStatus) }
                Toggle("Allow Ollama's cloud models", isOn: $allowsCloud)
                note("They run on Ollama's servers, so meeting text they read leaves this Mac.")
                note("An OpenAI-compatible server on this Mac: Ollama (localhost:11434/v1) or LM Studio (localhost:1234/v1). Minutes refuses any address that isn't this Mac. Pick a model that supports tool calling.")
            case .custom:
                TextField("Command", text: $customCommand, prompt: Text("codex exec --skip-git-repo-check {prompt}"))
                    .font(.system(.body, design: .monospaced))
                note("Any agent that answers on the command line. {prompt} is replaced by the question; without it the question is sent on stdin. Connect Minutes to that agent below so it can read your meetings. Examples: codex exec --skip-git-repo-check {prompt} · gemini -p {prompt}")
            }
        } header: {
            Text("Ask")
        } footer: {
            Label(kind.destination(cloud: cloud), systemImage: kind.symbol(cloud: cloud)).font(.caption).foregroundStyle(.secondary)
        }
        .task(id: kind) { if kind == .localServer { await refreshModels() } }
        .onChange(of: localModel) { remember() }
        .onChange(of: allowsCloud) { dropCloudModel() }
    }

    private func installed(_ cmd: String, name: String) -> some View {
        let path = CLILocator.find(cmd)?.path
        return LabeledContent("Status") {
            Text(path.map { "Found at \($0)" } ?? "\(name) isn't installed")
                .foregroundStyle(path == nil ? Palette.vermilion : .secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary)
    }

    private func refreshModels() async {
        do {
            let found = try await LocalServerEngine.models(baseURL: localURL)
            localModels = found.here
            cloudModels = found.cloud
            localStatus = localModels.isEmpty && cloudModels.isEmpty ? "The server is running but has no models." : nil
            if localModel == knownCloudModel, localModels.contains(localModel) { knownCloudModel = "" }
            remember()
            dropCloudModel()
            if localModel.isEmpty, let first = localModels.first { localModel = first } // never a cloud model by itself
        } catch let e as AgentError {
            localStatus = e.message
        } catch {
            localStatus = "No model server answered at \(localURL)."
        }
    }

    /// Keeps what the server said about the picked model, for the label under the question box.
    private func remember() {
        if cloudModels.contains(localModel) { knownCloudModel = localModel }
    }

    private func dropCloudModel() {
        if !allowsCloud, cloud { localModel = localModels.first ?? "" }
    }
}

/// Copyable setup for other MCP apps. Minutes is a plain stdio MCP server, so any client works.
private struct ConnectSettings: View {
    @Environment(AppModel.self) private var model
    @State private var client = Client.claudeDesktop
    @State private var status: String?

    enum Client: String, CaseIterable, Identifiable {
        case claudeDesktop = "Claude Desktop", claudeCode = "Claude Code", codex = "Codex", gemini = "Gemini CLI",
             opencode = "opencode", cursor = "Cursor", vscode = "VS Code", lmstudio = "LM Studio", other = "Other"
        var id: String { rawValue }
    }

    private var path: String { model.mcpExecutablePath }
    private var jsonEntry: String {
        "{\n  \"mcpServers\": {\n    \"minutes\": { \"command\": \"\(path)\" }\n  }\n}"
    }

    private var snippet: (text: String, where: String) {
        switch client {
        case .claudeDesktop: (model.claudeDesktopSnippet, "Use Add to Claude Desktop, or paste under \"mcpServers\" in claude_desktop_config.json.")
        case .claudeCode: (model.claudeCodeCommand, "Run in Terminal.")
        case .codex: ("codex mcp add minutes -- \"\(path)\"", "Run in Terminal. Or add [mcp_servers.minutes] with command = \"\(path)\" to ~/.codex/config.toml.")
        case .gemini: (jsonEntry, "Merge into ~/.gemini/settings.json.")
        case .opencode: ("opencode mcp add minutes --global -- \"\(path)\"", "Run in Terminal.")
        case .cursor: (jsonEntry, "Merge into ~/.cursor/mcp.json.")
        case .vscode: ("code --add-mcp '{\"name\":\"minutes\",\"command\":\"\(path)\"}'", "Run in Terminal.")
        case .lmstudio: (jsonEntry, "In LM Studio: Program → Install → Edit mcp.json, and merge this in.")
        case .other: (path, "Any MCP client: a stdio server with this command and no arguments.")
        }
    }

    var body: some View {
        Section {
            Picker("App", selection: $client) {
                ForEach(Client.allCases) { Text($0.rawValue).tag($0) }
            }
            Text(snippet.text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            Text(snippet.where).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet.text, forType: .string)
                    status = "Copied."
                }
                if client == .claudeDesktop {
                    Button("Add to Claude Desktop") {
                        do { status = try model.addToClaudeDesktop() }
                        catch { status = error.localizedDescription }
                    }
                }
            }
            if let status { Text(status).font(.callout) }
        } header: {
            Text("Connect other apps")
        } footer: {
            Text("Minutes is a standard MCP server, so it works with any AI app that supports MCP. Every app gets the same rules: hidden meetings and folders stay hidden, and nothing can be deleted.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: client) { status = nil }
    }
}

struct PrivacySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("What stays on this Mac") {
                bullet("Audio is captured and transcribed on-device by macOS's speech model.")
                bullet("Meetings, audio and chats are plain files in a folder only your user account can open.")
                bullet("Audio is kept with each meeting so you can play it back. Turn off “Keep audio recordings” to discard it after transcription.")
                bullet("Minutes' only network code talks to a model server on this Mac, for the Ollama or LM Studio engine, and refuses any other address.")
            }
            Section("What can leave it") {
                bullet("When an AI reads a meeting (under Ask or in a connected app), that text goes to the AI's provider: Anthropic for Claude, OpenAI for Codex, and so on. With a model that runs on this Mac it stays here.")
                bullet("Hide a meeting (eye button) or a whole folder to keep it from every AI, or turn AI access off under AI.")
                bullet("macOS downloads the speech model from Apple once per language.")
            }
            Section("Storage") {
                Text(model.store.root.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Button("Show in Finder") { model.revealInFinder() }
            }
        }
        .formStyle(.grouped)
    }

    private func bullet(_ s: String) -> some View {
        Label(s, systemImage: "circle.fill").labelStyle(BulletLabelStyle())
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 4)).foregroundStyle(.secondary)
            configuration.title
        }
    }
}

/// Opt-in calendar naming: turning it on is what asks macOS for calendar access.
private struct CalendarSettings: View {
    @AppStorage(Prefs.useCalendar) private var useCalendar = false
    @State private var denied = false

    var body: some View {
        Section("Calendar") {
            Toggle("Name meetings from my calendar", isOn: Binding(get: { useCalendar }, set: { on in
                guard on else { useCalendar = false; return }
                Task { @MainActor in
                    let ok = await CalendarLink.shared.requestAccess()
                    useCalendar = ok
                    denied = !ok
                }
            }))
            Text(denied
                 ? "Calendar access is off for Minutes. Turn it on in System Settings → Privacy & Security → Calendars, then try again."
                 : "When you record during a calendar event, the meeting takes its title, and the invited people are noted and added to Words and names. Read on this Mac; your calendars are never changed.")
                .font(.caption).foregroundStyle(denied ? Palette.vermilion : .secondary)
        }
        .onAppear {
            if useCalendar && !CalendarLink.shared.hasAccess { useCalendar = false }
        }
    }
}

private struct CallSettings: View {
    @AppStorage(CallPrefs.modeKey) private var mode = CallPrefs.Mode.ask.rawValue
    @AppStorage(CallPrefs.stopKey) private var stopWhenCallEnds = true

    var body: some View {
        Section("Calls") {
            Picker("When a call starts", selection: $mode) {
                ForEach(CallPrefs.Mode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Stop recording when the call ends", isOn: $stopWhenCallEnds)
                .disabled(mode == CallPrefs.Mode.off.rawValue)
            Text("Minutes notices a call when Zoom, Teams, Webex, FaceTime, Slack, Discord, Skype or a browser (for Google Meet and others) starts using the microphone. It checks on this Mac only, and records nothing until you or this setting say so. It has to be open for this, if only in the menu bar: turn on Open Minutes at login in the General tab.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Saved prompts for Ask: rename, rewrite, remove, add.
private struct PromptSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.prompts
        Section {
            ForEach(library.prompts) { p in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        TextField("", text: Binding(get: { p.title }, set: { var q = p; q.title = $0; library.update(q) }),
                                  prompt: Text("Name"))
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .font(.system(size: 13, weight: .medium))
                            .textFieldStyle(.plain)
                            .accessibilityLabel("Prompt name")
                        Button(role: .destructive) { library.delete(p.id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove this prompt")
                            .accessibilityLabel("Remove \(p.title)")
                    }
                    TextField("", text: Binding(get: { p.text }, set: { var q = p; q.text = $0; library.update(q) }),
                              prompt: Text("What to ask"), axis: .vertical)
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .accessibilityLabel("Prompt text")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                }
                .padding(.vertical, 2)
            }
            HStack {
                Button("Add Prompt") { library.add(title: "New prompt", text: "Write the question here.") }
                Spacer()
                Button("Restore Built-in Prompts") { library.restoreBuiltIns() }
                    .disabled(SavedPrompt.builtIn.allSatisfy { b in library.prompts.contains { $0.id == b.id } })
            }
        } header: {
            Text("Saved prompts")
        } footer: {
            Text("Type / in Ask's question box to use one, or right-click a question you asked to save it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Voices Minutes recognises: learned when you name a speaker, used to label them in later meetings.
private struct KnownVoicesSettings: View {
    let available: Bool
    @Environment(AppModel.self) private var model
    @AppStorage(Prefs.recognizeVoices) private var recognizeVoices = true
    @State private var prints: [Voiceprint] = []

    var body: some View {
        Section("Known voices") {
            Toggle("Recognise voices you've named", isOn: $recognizeVoices)
                .disabled(!available)
            Text("When you name a speaker in a transcript, Minutes remembers that voice and names it in later meetings. Voiceprints stay on this Mac and no AI can read them.")
                .font(.caption).foregroundStyle(.secondary)
            if prints.isEmpty {
                Text("No voices yet. Name a speaker in a meeting's transcript to add one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(prints) { print in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(print.name)
                        Text("Learned from \(print.samples.count) \(print.samples.count == 1 ? "meeting" : "meetings")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Forget") {
                        try? model.store.forgetVoice(id: print.id)
                        model.voiceprintsRevision += 1
                    }
                }
            }
        }
        .onAppear { prints = model.store.voiceprints() }
        .onChange(of: model.voiceprintsRevision) { prints = model.store.voiceprints() }
    }
}

/// The keys that work from any app.
private struct GlobalKeysSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(GlobalKeys.enabledKey) private var enabled = true
    @State private var taken: [String] = []

    var body: some View {
        Section("Keys that work in any app") {
            Toggle("Use these keys", isOn: $enabled)
                .onChange(of: enabled) {
                    GlobalKeys.update(model: model)
                    taken = GlobalKeys.taken
                }
            ForEach(GlobalKeys.keys, id: \.id) { key in
                LabeledContent(key.title) {
                    Text(key.label).monospaced().foregroundStyle(enabled ? .primary : .secondary)
                }
            }
            Text(taken.isEmpty
                 ? "Start, pause and stop from Zoom, Meet or any other app, without switching to Minutes. Minutes only ever sees these key presses."
                 : "Another app already uses \(ListFormatter.localizedString(byJoining: taken)), so Minutes can't. Quit that app or change its key, then switch this off and on.")
                .font(.caption).foregroundStyle(taken.isEmpty ? .secondary : Color.red)
        }
        .onAppear { taken = GlobalKeys.taken }
    }
}
