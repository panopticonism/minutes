import MinutesCore
import SwiftUI

struct RecordingView: View {
    @Environment(AppModel.self) private var model
    let session: RecordingSession
    @State private var title = ""

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 0) {
            header
            if !session.warnings.isEmpty {
                RecordingWarnings(warnings: session.warnings)
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
            }
            Rectangle().fill(Palette.rule).frame(height: 1)
            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    PaneTitle("Your notes")
                    NotesEditor(text: $session.notes, placeholder: "Type notes while you talk",
                                focusOnAppear: false, compact: true, status: session.savingFails ? "Not saved" : session.notesSaved ? "Saved" : "Saving…")
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 14)
                .frame(minWidth: 240, idealWidth: 340)
                .background(Palette.paperRaised)

                VStack(alignment: .leading, spacing: 0) {
                    PaneTitle("Live transcript")
                        .padding(.horizontal, 22)
                        .padding(.top, 14)
                    TranscriptList(segments: session.segments, live: session.volatile,
                                   emptyMessage: "Start talking. Lines appear here a moment after they're spoken.")
                }
                .frame(minWidth: 300)
                .background(Palette.paper)
            }
        }
        .onAppear { title = session.meeting.title }
        .onDisappear { if title != session.meeting.title { session.rename(title) } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .onSubmit { session.rename(title) }
            HStack(spacing: 14) {
                switch session.phase {
                case .preparing(let message):
                    ProgressView().controlSize(.small)
                    Text(message)
                case .recording:
                    RecordingStamp(elapsed: session.elapsed, paused: session.isPaused)
                    Button {
                        Task { await session.togglePause() }
                    } label: {
                        Label(session.isPaused ? "Resume" : "Pause", systemImage: session.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(HeaderButtonStyle(prominent: session.isPaused))
                    .help(session.isPaused ? "Resume recording (⇧⌘P)" : "Pause: turns the microphone and computer audio off (⇧⌘P)")
                    if session.isPaused {
                        Text("Nothing is being recorded.")
                    } else {
                        LevelMeter(speaker: .me, level: session.levels[.me] ?? 0, active: session.sound[.me] != .missing)
                        LevelMeter(speaker: .them, level: session.levels[.them] ?? 0, active: session.sound[.them] != .missing)
                    }
                case .finishing:
                    ProgressView().controlSize(.small)
                    Text("Finishing the transcript…")
                case .done:
                    Text(session.isUnsaved ? "Not saved yet" : "Saved")
                }
                Spacer(minLength: 12)
                Label("Transcribed on this Mac", systemImage: "lock")
                    .help("Audio is transcribed on-device. Nothing is uploaded.")
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.inkSecondary)
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }
}

/// What went wrong in a recording, while it runs and on the saved meeting.
struct RecordingWarnings: View {
    let warnings: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(warnings, id: \.self) {
                Label($0, systemImage: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Palette.vermilion)
    }
}

private struct PaneTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.inkSecondary)
    }
}

/// Input level per source: a row of short bars in the speaker's colour, labelled the same way as the transcript.
struct LevelMeter: View {
    let speaker: Speaker
    let level: Float
    let active: Bool
    private let bars = 8

    var body: some View {
        HStack(spacing: 7) {
            SpeakerLabel(speaker: speaker).opacity(active ? 1 : 0.45)
            HStack(spacing: 2) {
                ForEach(0..<bars, id: \.self) { i in
                    let lit = active && Float(i) < level * Float(bars)
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(lit ? Palette.speaker(speaker) : Palette.rule)
                        .frame(width: 4, height: 10)
                }
            }
            .animation(.linear(duration: 0.08), value: level)
        }
        .help(active ? "\(speaker.label): receiving audio" : "\(speaker.label): not recording")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(active ? "\(speaker.label) input active" : "\(speaker.label) not recording")
    }
}
