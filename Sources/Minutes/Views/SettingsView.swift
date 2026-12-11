import AppKit
import MinutesCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            RecordingSettings().tabItem { Label("Recording", systemImage: "waveform") }
            ClaudeSettings().tabItem { Label("Claude", systemImage: "sparkles") }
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
        }
        .formStyle(.grouped)
    }
}

struct RecordingSettings: View {
    @AppStorage(Prefs.localeID) private var localeID = ""
    @AppStorage(Prefs.echoCancellation) private var echoCancellation = false
    @AppStorage(Prefs.keepAudio) private var keepAudio = false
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
            Text("Off: audio is only used for live transcription and never written to disk. On: saved as me.m4a and them.m4a in the meeting's folder.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .task {
            locales = await LiveTranscriber.supportedLocales()
                .sorted { name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending }
        }
    }

    private func name(_ l: Locale) -> String {
        Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier
    }
}

struct ClaudeSettings: View {
    @Environment(AppModel.self) private var model
    @State private var status: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Allow Claude to read meetings", isOn: $model.claudeAccess)
                Text(model.claudeAccess
                     ? "Claude can list, search and read meetings that aren't hidden, and save a summary or title when you ask. It can't change transcripts or notes, or delete anything."
                     : "Claude can't see any meetings. Every request from Claude is refused.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Connect Claude Desktop") {
                HStack {
                    Button("Add to Claude Desktop") {
                        do { status = try model.addToClaudeDesktop() }
                        catch { status = error.localizedDescription }
                    }
                    Button("Copy Config") { copy(model.claudeDesktopSnippet); status = "Copied. Paste it under \"mcpServers\" in claude_desktop_config.json." }
                }
                Text("Adds a “minutes” entry to Claude Desktop's config file. A backup of the old file is saved next to it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Connect Claude Code") {
                Text(model.claudeCodeCommand)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                Button("Copy Command") { copy(model.claudeCodeCommand); status = "Copied. Run it in Terminal." }
            }

            if let status {
                Text(status).font(.callout)
            }
        }
        .formStyle(.grouped)
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

struct PrivacySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("What stays on this Mac") {
                bullet("Audio is captured and transcribed on-device by macOS's speech model. Minutes has no network code.")
                bullet("Meetings are plain files in a folder only your user account can open.")
                bullet("Audio is discarded after transcription unless you turn on “Keep audio recordings”.")
            }
            Section("What can leave it") {
                bullet("When you ask Claude about a meeting, Claude reads it through the local Minutes connector, and that text is sent to Anthropic as part of your conversation.")
                bullet("Hide a meeting (eye button) to keep it from Claude entirely, or turn Claude access off under Claude.")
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
