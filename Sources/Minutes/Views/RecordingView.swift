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
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(session.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill") }
                }
                .font(.callout)
                .foregroundStyle(.orange)
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }
            Divider()
            HSplitView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your notes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextEditor(text: $session.notes)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                }
                .padding(12)
                .frame(minWidth: 260, idealWidth: 360)

                VStack(alignment: .leading, spacing: 0) {
                    Text("Live transcript").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding([.top, .horizontal], 12)
                    TranscriptList(segments: session.segments, live: session.volatile)
                }
                .frame(minWidth: 320)
            }
        }
        .onAppear { title = session.meeting.title }
        .onDisappear { if title != session.meeting.title { session.rename(title) } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .onSubmit { session.rename(title) }
            HStack(spacing: 16) {
                switch session.phase {
                case .preparing(let message):
                    ProgressView().controlSize(.small)
                    Text(message).foregroundStyle(.secondary)
                case .recording:
                    Label(TranscriptFormatter.timestamp(session.elapsed), systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                        .monospacedDigit()
                        .symbolEffect(.pulse)
                    LevelMeter(label: "Me", level: session.levels[.me] ?? 0, active: session.activeSources.contains(.me))
                    LevelMeter(label: "Them", level: session.levels[.them] ?? 0, active: session.activeSources.contains(.them))
                case .finishing:
                    ProgressView().controlSize(.small)
                    Text("Finishing the transcript…").foregroundStyle(.secondary)
                case .done:
                    Text("Saved").foregroundStyle(.secondary)
                }
                Spacer()
                Label("On this Mac only", systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Audio is transcribed on-device. Nothing is uploaded.")
            }
            .font(.callout)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

struct LevelMeter: View {
    let label: String
    let level: Float
    let active: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.caption).foregroundStyle(active ? .primary : .tertiary)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(active ? Color.green : Color.gray)
                    .frame(width: 70 * CGFloat(active ? level : 0))
                    .animation(.linear(duration: 0.08), value: level)
            }
            .frame(width: 70, height: 6)
        }
        .help(active ? "\(label): receiving audio" : "\(label): not recording")
    }
}
