import MinutesCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            FoldersColumn()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } content: {
            Group {
                if model.showingAsk { ChatsColumn() } else { MeetingsColumn(query: $query) }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 420)
        } detail: {
            Group {
                if model.showingAsk {
                    ConversationView()
                } else if let session = model.recording, model.selection == session.meeting.id {
                    RecordingView(session: session)
                } else if let id = model.selection, model.meeting(id: id) != nil {
                    MeetingDetailView(meetingID: id).id(id)
                } else {
                    EmptyStateView()
                }
            }
            // The zero minimum matters: the split view also measures this at its narrowest, where wrapped text
            // is very tall, and would otherwise grow past the window and leave every column looking empty.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity)
            .background(Palette.paper)
            .toolbarBackground(Palette.paper, for: .windowToolbar)
        }
        // Under the curtain nothing is readable by assistive tech or reachable with the keyboard either.
        .accessibilityHidden(model.curtainDrawn)
        .disabled(model.curtainDrawn)
        .overlay {
            if model.curtainDrawn {
                PrivacyCurtain(isRecording: model.isRecording) {
                    withAnimation(.easeOut(duration: 0.22)) { model.curtainDrawn = false }
                }
                .ignoresSafeArea()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.claudeAccess { AskButton() }
                CurtainButton()
                RecordButton()
            }
        }
        .sheet(isPresented: $model.showingQuickOpen) { QuickOpenView() }
        .sheet(isPresented: $model.showingHelp) { HelpSheet() }
        .alert("Minutes", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

struct CurtainButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.22)) { model.curtainDrawn.toggle() }
        } label: {
            Label(model.curtainDrawn ? "Open Curtain" : "Curtain",
                  systemImage: model.curtainDrawn ? "envelope.open" : "envelope")
        }
        .help(model.curtainDrawn ? "Show meetings again (⌥⌘P)" : "Cover meetings before you share your screen (⌥⌘P)")
    }
}

struct RecordButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.toggleRecording()
        } label: {
            if model.isRecording || model.isStarting {
                Label("Stop", systemImage: "stop.fill")
            } else {
                Label("Record", systemImage: "record.circle")
            }
        }
        .labelStyle(.titleAndIcon)
        .tint(model.isRecording ? Palette.vermilion : Palette.accent)
        .disabled(model.recording?.phase == .finishing)
        .help(model.isRecording ? "Stop recording (⇧⌘R)" : "Record a meeting (⇧⌘R)")
    }
}

/// First run and "nothing selected": says what the app does and how to use its two signature habits.
struct EmptyStateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.meetings.isEmpty ? "Nothing recorded yet" : "Pick a meeting")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("Minutes records your microphone and your Mac's audio, and writes the transcript on this Mac as people talk.")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.inkSecondary)
            }
            Button {
                model.toggleRecording()
            } label: {
                Label("Record a Meeting", systemImage: "record.circle")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isRecording || model.isStarting)

            VStack(alignment: .leading, spacing: 12) {
                Fact(symbol: "lock", text: "Recorded and transcribed on this Mac. Audio never leaves it.")
                Fact(symbol: "envelope", text: "Sharing your screen? Draw the curtain with ⌥⌘P. Recording carries on underneath.")
                Fact(symbol: "text.bubble", text: "Ask about your meetings with ⌘J, using Claude, another agent or a local model. Hidden meetings stay hidden.")
                Fact(symbol: "magnifyingglass", text: "Jump to any meeting, folder or chat with ⌘K.")
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(40)
    }

    private struct Fact: View {
        let symbol: String
        let text: String
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(Palette.accent)
                    .frame(width: 18)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
    }
}
