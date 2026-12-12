import AppKit
import MinutesCore
import SwiftUI

@main
enum Main {
    static func main() {
        // `Minutes --selftest-record <seconds>` records headlessly, prints the transcript and quits.
        // Used to check the audio + transcription path from the command line.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest-record") {
            let seconds = args.indices.contains(i + 1) ? Double(args[i + 1]) ?? 10 : 10
            SelfTest.run(seconds: seconds)
        } else {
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
        .commands {
            CommandGroup(after: .newItem) {
                Button(model.isRecording ? "Stop Recording" : "Start Recording") { model.toggleRecording() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.isStarting)
                Button(model.recording?.isPaused == true ? "Resume Recording" : "Pause Recording") {
                    Task { await model.recording?.togglePause() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.recording?.phase != .recording)
            }
            CommandGroup(after: .newItem) {
                AskCommand(model: model)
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
        }

        Settings {
            SettingsView().environment(model).tint(Palette.accent).modifier(AppearanceModifier())
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    /// Quitting mid-meeting finishes the transcript and saves before the app goes away.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isRecording else { return .terminateNow }
        Task { @MainActor in
            await model.stopRecording()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.recording {
            Image(systemName: session.isPaused ? "pause.circle.fill" : "record.circle.fill")
            // With the curtain drawn the menu bar stays quiet too: no running timer on a shared screen.
            if !model.curtainDrawn { Text(TranscriptFormatter.timestamp(session.elapsed)) }
        } else {
            Image(systemName: "waveform")
        }
    }
}

struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.isRecording ? "Stop Recording" : "Start Recording") {
            if !model.isRecording { show() }
            model.toggleRecording()
        }
        .disabled(model.isStarting)
        if let session = model.recording, session.phase == .recording {
            Button(session.isPaused ? "Resume Recording" : "Pause Recording") { Task { await session.togglePause() } }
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
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit Minutes") { NSApp.terminate(nil) }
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
