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
                .frame(minWidth: 860, minHeight: 540)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(after: .newItem) {
                Button(model.isRecording ? "Stop Recording" : "Start Recording") { model.toggleRecording() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.isStarting)
            }
        }

        MenuBarExtra {
            MenuBarMenu().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }

        Settings {
            SettingsView().environment(model)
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
            Image(systemName: "record.circle.fill")
            Text(TranscriptFormatter.timestamp(session.elapsed))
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
        Divider()
        Button("Open Minutes") { show() }
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit Minutes") { NSApp.terminate(nil) }
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
