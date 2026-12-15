import MinutesCore
import SwiftUI

/// The top of a meeting's transcript: its chapters as a contents list (click one to go there), or a
/// button that makes them on this Mac.
struct ChaptersPanel: View {
    let chapters: [Chapter]
    /// How far along making chapters is, while it runs.
    let progress: Double?
    /// Why chapters can't be made, or nil when they can. Some reasons hide the panel altogether.
    let unavailable: String?
    let hideButton: Bool
    let onMake: () -> Void
    let onJump: (Chapter) -> Void

    var body: some View {
        if let progress {
            HStack(spacing: 10) {
                ProgressView(value: progress).frame(width: 120)
                Text("Generating chapters on this Mac…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(.bottom, 4)
        } else if !chapters.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Chapters")
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.inkSecondary)
                ForEach(chapters, id: \.start) { c in
                    Button { onJump(c) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(TranscriptFormatter.timestamp(c.start))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Palette.inkTertiary)
                                .frame(minWidth: 38, alignment: .leading)
                            Text(c.title)
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.ink)
                                .multilineTextAlignment(.leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Go to “\(c.title)” in the transcript")
                }
            }
            // The first chapter's heading, right below, draws the line under the list.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 4)
        } else if !hideButton {
            HStack(spacing: 10) {
                Button(action: onMake) {
                    Label("Generate Chapters", systemImage: "list.bullet.indent").labelStyle(.titleAndIcon)
                }
                .buttonStyle(HeaderButtonStyle())
                .disabled(unavailable != nil)
                Text(unavailable ?? "Splits the meeting by subject, on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(2)
            }
            .padding(.bottom, 4)
        }
    }
}

/// A chapter's title in the transcript, above the turn it starts with.
struct ChapterHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Palette.rule).frame(height: 1) }
            .accessibilityAddTraits(.isHeader)
    }
}
