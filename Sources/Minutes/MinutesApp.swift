import AppKit
import MinutesCore
import SwiftUI

@main
enum Main {
    static func main() {
        // `Minutes --selftest-record <seconds>` records headlessly, prints the transcript and quits.
        // Used to check the audio + transcription path from the command line.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest-chapters"), args.indices.contains(i + 1) {
            SelfTest.chapters(id: args[i + 1])
        } else if let i = args.firstIndex(of: "--selftest-transcribe"), args.indices.contains(i + 1) {
            SelfTest.transcribe(id: args[i + 1])
        } else if let i = args.firstIndex(of: "--selftest-record") {
            let seconds = args.indices.contains(i + 1) ? Double(args[i + 1]) ?? 10 : 10
            SelfTest.run(seconds: seconds)
        } else if let mode = ["--preview-upcoming", "--preview-call", "--preview-trouble", "--preview-ending", "--preview-login"].first(where: args.contains),
                  ProcessInfo.processInfo.environment["MINUTES_DATA_DIR"] == nil,
                  NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                      .contains(where: { $0.processIdentifier != getpid() }) {
            // Minutes is already open: show the preview there, so there's still only one menu bar item.
            // The open copy answers; one from before previews existed stays silent.
            var answered = false
            let center = DistributedNotificationCenter.default()
            let token = center.addObserver(forName: AppModel.previewAck, object: nil, queue: .main) { _ in answered = true }
            center.postNotificationName(AppModel.previewNote, object: mode, userInfo: nil, deliverImmediately: true)
            let deadline = Date().addingTimeInterval(2)
            while !answered && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            center.removeObserver(token)
            print(answered
                ? "Showing the preview in the Minutes that's already open."
                : "The Minutes that's open is an older version. Quit it from its menu bar item, open Minutes again, then run this again.")
        } else {
            MainActor.assumeIsolated { Log.launched() }
            MinutesApp.main()
        }
    }
}

struct MinutesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Minutes", id: "main") {
            ContentView()
                .environment(model)
                .tint(Palette.accent)
                .modifier(AppearanceModifier())
                .frame(minWidth: 960, minHeight: 560)
                .onAppear { delegate.model = model }
                // Citation links (minutes://meeting/<id>?t=…) from Ask, or from an answer in Claude Desktop.
                .onOpenURL { url in
                    if model.openCitation(url) { NSApp.activate() }
                }
        }
        .defaultSize(width: 1100, height: 720)
        // Opened at login, Minutes starts in the menu bar only.
        .defaultLaunchBehavior(LoginItem.isEnabled ? .suppressed : .automatic)
        .commands {
            CommandGroup(after: .newItem) {
                Button(model.isRecording ? "Stop Recording" : "Start Recording") { model.toggleRecording() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button(model.recording?.isPaused == true ? "Resume Recording" : "Pause Recording") {
                    Task { await model.recording?.togglePause() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.recording?.phase != .recording)
            }
            CommandGroup(after: .newItem) {
                AskCommand(model: model)
                Button("Go To") { model.showingQuickOpen = true }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(model.curtainDrawn || model.showingHelp)
            }
            // The app menu's Settings item, without the system's "…".
            CommandGroup(replacing: .appSettings) {
                SettingsLink { Text("Settings") }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                HelpCommand(model: model)
                Button("Show Log in Finder") { Log.show() }
            }
            CommandGroup(after: .sidebar) {
                Button(model.curtainDrawn ? "Open Curtain" : "Draw Curtain") {
                    withAnimation(.easeOut(duration: 0.22)) { model.curtainDrawn.toggle() }
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
            }
        }

        MenuBarExtra {
            MenuBarMenu().environment(model)
        } label: {
            MenuBarLabel().environment(model)
                .onAppear { delegate.model = model }
        }

        Settings {
            SettingsView().environment(model).tint(Palette.accent).modifier(AppearanceModifier())
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    /// With no window open Minutes lives in the menu bar alone: no Dock icon, no app menu.
    /// Opening a window (from the menu bar, Spotlight or Finder) brings both back.
    func applicationWillFinishLaunching(_ notification: Notification) {
        if LoginItem.isEnabled { NSApp.setActivationPolicy(.accessory) }
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let w = note.object as? NSWindow, Self.isAppWindow(w) else { return }
            MainActor.assumeIsolated { NSApp.setActivationPolicy(.regular) }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let closing = note.object as? NSWindow, Self.isAppWindow(closing) else { return }
            MainActor.assumeIsolated {
                let othersOpen = NSApp.windows.contains { $0 !== closing && $0.isVisible && Self.isAppWindow($0) }
                if !othersOpen { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    /// A real window (main or Settings), not the menu bar item, its menu or the call card.
    @MainActor private static func isAppWindow(_ w: NSWindow) -> Bool {
        w.styleMask.contains(.titled) && !(w is NSPanel)
    }

    func applicationWillTerminate(_ notification: Notification) { Log.quit() }

    /// Quitting mid-meeting finishes the transcript and saves before the app goes away.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if !model.notes.flush(), !quitWithoutNotes() { return .terminateCancel }
        guard model.isRecording else { return .terminateNow }
        Task { @MainActor in
            sender.reply(toApplicationShouldTerminate: await model.finishBeforeQuitting())
        }
        return .terminateLater
    }

    private func quitWithoutNotes() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Your latest notes couldn't be saved"
        alert.informativeText = "If the disk is full, make some room. Minutes keeps trying while it's open."
        alert.addButton(withTitle: "Keep Minutes Open")
        alert.addButton(withTitle: "Quit and Lose Them").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.recording {
            if session.phase != .recording {
                Image(systemName: "record.circle")
            } else if session.isPaused {
                Image(systemName: "pause.circle.fill")
                if !model.curtainDrawn { Text("Paused") }
            } else if let problem = SoundLevel.problem(session.sound) {
                Image(systemName: "exclamationmark.triangle.fill")
                if !model.curtainDrawn { Text(problem) }
            } else if model.curtainDrawn {
                // With the curtain drawn the menu bar stays quiet too: nothing moving on a shared screen.
                Image(systemName: "record.circle.fill")
            } else {
                Image(nsImage: SoundIcon.image(step: session.soundStep))
                    .accessibilityLabel(session.sound.values.contains(.hearing) ? "Recording, hearing sound" : "Recording, quiet")
                Text(TranscriptFormatter.timestamp(session.elapsed))
            }
        } else if let next = model.upcoming {
            // One item: the icon with the next meeting's name and when it starts, as a single line of text
            // (the menu bar sizes plain text and images; a stack of views can end up hidden).
            Text("\(Image(systemName: "waveform")) \(MenuBarLabel.short(next.title)) · \(next.shortWhen(from: model.clock))")
        } else {
            Image(systemName: "waveform")
        }
    }

    /// Kept short so it fits beside the notch: a crowded menu bar moves items that don't fit behind «.
    static func short(_ title: String) -> String {
        title.count > 16 ? String(title.prefix(15)).trimmingCharacters(in: .whitespaces) + "…" : title
    }
}

struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let next = model.upcoming, !model.isRecording {
            Section("Up next, \(next.when(from: model.clock))") {
                Button("Record “\(next.title)”") {
                    show()
                    Task { await model.startRecording(event: next) }
                }
                Text(next.detailLine)
            }
            Divider()
        }
        Button(model.isRecording ? "Stop Recording" : "Start Recording") {
            if !model.isRecording { show() }
            model.toggleRecording()
        }
        .keyboardShortcut("r", modifiers: GlobalKeys.isEnabled ? [.control, .option] : [.command, .shift])
        if let session = model.recording, session.phase == .recording {
            if !session.isPaused {
                ForEach(Speaker.allCases, id: \.self) { Text(Self.line($0, session.sound[$0] ?? .quiet)) }
            }
            Button(session.isPaused ? "Resume Recording" : "Pause Recording") { Task { await session.togglePause() } }
                .keyboardShortcut("p", modifiers: GlobalKeys.isEnabled ? [.control, .option] : [.command, .shift])
        }
        Button(model.curtainDrawn ? "Open Curtain" : "Draw Curtain") { model.curtainDrawn.toggle() }
        Divider()
        Button("Open Minutes") { show() }
        if model.claudeAccess {
            Button("Ask About Meetings") {
                model.showingAsk = true
                show()
            }
        }
        SettingsLink { Text("Settings") }
        Divider()
        Button("Quit Minutes") { NSApp.terminate(nil) }
    }

    /// "Microphone: hearing sound"
    private static func line(_ speaker: Speaker, _ state: SoundState) -> String {
        let what = switch state {
        case .hearing: "hearing sound"
        case .quiet: "recording, quiet now"
        case .missing: "not recording"
        }
        return (speaker == .me ? "Microphone: " : "Mac audio: ") + what
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// File ▸ Ask About Meetings… (⌘J): shows Ask in the main window.
struct AskCommand: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Ask About Meetings") {
            openWindow(id: "main")
            model.showingAsk = true
            NSApp.activate()
        }
        .keyboardShortcut("j", modifiers: .command)
        .disabled(!model.claudeAccess)
    }
}

/// Toolbar button: switches the window to Ask (or back to the meetings).
struct AskButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.showingAsk.toggle()
        } label: {
            Label("Ask", systemImage: model.showingAsk ? "bubble.left.and.text.bubble.right.fill" : "bubble.left.and.text.bubble.right")
        }
        .help(model.showingAsk ? "Back to meetings" : "Ask an AI about your meetings (⌘J)")
    }
}
