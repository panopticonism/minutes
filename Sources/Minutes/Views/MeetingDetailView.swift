import AppKit
import MinutesCore
import SwiftUI

struct MeetingDetailView: View {
    @Environment(AppModel.self) private var model
    let meetingID: String

    enum Tab: String, CaseIterable, Identifiable {
        case summary = "Summary", notes = "Notes", transcript = "Transcript"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .transcript
    @State private var title = ""
    @State private var storedTitle = ""
    @State private var notes = ""
    @State private var segments: [Segment] = []
    @State private var summary: String?
    @State private var loaded = false
    @State private var confirmTrash = false
    @State private var notesSave: Task<Void, Never>?
    @State private var notesSaved = true
    @State private var player: MeetingPlayer?

    private var meeting: Meeting? { model.meeting(id: meetingID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Palette.rule).frame(height: 1)
            switch tab {
            case .summary:
                SummaryTab(summary: summary, hidden: meeting.map { model.isHiddenFromClaude($0) } ?? false,
                           aiOff: !model.claudeAccess) {
                    if let m = meeting {
                        model.ask(about: model.askContext(for: m))
                        model.chat.draft = "Summarize this meeting: decisions, action items with owners, and open questions. Save the summary to Minutes."
                        model.chat.send()
                    }
                }
            case .notes:
                NotesEditor(text: $notes, status: notesStatus)
                    .frame(maxWidth: 700, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .onChange(of: notes) { saveNotesSoon() }
            case .transcript:
                TranscriptList(segments: segments, live: [:], onSeek: player.map { p in { t in p.seek(to: t); p.play() } })
            }
        }
        .task { load() }
        .onChange(of: model.revision) { reloadExternal() }
        .onDisappear { flushNotes(); player?.stop() }
        .confirmationDialog("Move “\(title)” to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { model.trash(meetingID) }
        } message: {
            Text("Its transcript, notes, summary and audio go to the Trash. You can put them back from there.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                TextField("Title", text: $title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .onSubmit(saveTitle)
                headerActions
            }
            HStack(spacing: 10) {
                if let meeting {
                    Menu {
                        FolderMenuItems(meetingIDs: [meeting.id])
                    } label: {
                        Label(model.folder(of: meeting)?.name ?? "Unfiled", systemImage: "folder")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Move to another folder")
                    Text("·")
                    Text(TranscriptFormatter.dateLine(meeting)).truncationMode(.middle)
                }
                Text("·")
                Text("\(TranscriptFormatter.wordCount(segments)) words").monospacedDigit()
                if let meeting, model.isHiddenFromClaude(meeting) {
                    Text("·")
                    Label("Hidden from AI", systemImage: "eye.slash").labelStyle(.titleAndIcon)
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(1)
            HStack(spacing: 18) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if let player { AudioPlayerBar(player: player) }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    /// This meeting's own actions, in its header rather than the window toolbar (which stays the same everywhere).
    private var headerActions: some View {
        let hiddenFolder = meeting.flatMap { model.folder(of: $0) }.flatMap { $0.hiddenFromClaude ? $0 : nil }
        let hidden = (meeting?.hiddenFromClaude ?? false) || hiddenFolder != nil
        return HStack(spacing: 6) {
            if model.claudeAccess {
                Button {
                    if let m = meeting { model.ask(about: model.askContext(for: m)) }
                } label: {
                    Label("Ask", systemImage: "bubble.left.and.text.bubble.right")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(HeaderButtonStyle(prominent: true))
                .disabled(hidden)
                .help(hidden ? "Hidden from AI, so there's nothing to ask about" : "Ask an AI about this meeting")
            }
            Button {
                setHidden(!hidden)
            } label: {
                Image(systemName: hidden ? "eye.slash.fill" : "eye")
            }
            .buttonStyle(HeaderButtonStyle(active: hidden))
            .disabled(hiddenFolder != nil)
            .accessibilityLabel(hidden ? "Hidden from AI" : "Hide from AI")
            .help(hiddenFolder.map { "Hidden from AI because the folder “\($0.name)” is hidden" }
                  ?? (hidden ? "Hidden from AI. Click to let AI read it again."
                             : "AI can read this meeting when you ask. Click to hide it from every AI."))
            Button {
                copyAll()
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(HeaderButtonStyle())
            .accessibilityLabel("Copy as Markdown")
            .help("Copy the meeting as Markdown")
            Menu {
                Menu("Move to Folder") { FolderMenuItems(meetingIDs: [meetingID]) }
                Button("Show in Finder") { model.revealInFinder(meetingID) }
                Divider()
                Button("Move to Trash", role: .destructive) { confirmTrash = true }
                    .disabled(model.recording?.meeting.id == meetingID)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(HeaderButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
            .help("More")
        }
    }

    // MARK: Data

    private func load() {
        guard !loaded else { return }
        loaded = true
        title = meeting?.title ?? ""
        storedTitle = title
        notes = model.store.notes(id: meetingID)
        segments = model.store.transcript(id: meetingID)
        summary = model.store.summary(id: meetingID)
        player = MeetingPlayer(store: model.store, meetingID: meetingID)
        tab = summary != nil ? .summary : (segments.isEmpty && !notes.isEmpty ? .notes : .transcript)
    }

    /// Something changed on disk (usually Claude via MCP): refresh what Claude may write, keep local edits.
    private func reloadExternal() {
        let newSummary = model.store.summary(id: meetingID)
        if newSummary != summary {
            summary = newSummary
            if newSummary != nil { tab = .summary }
        }
        if let t = meeting?.title, t != storedTitle {
            title = t
            storedTitle = t
        }
        segments = model.store.transcript(id: meetingID)
    }

    private func saveTitle() {
        guard var m = meeting else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != m.title else { title = m.title; return }
        m.title = t
        storedTitle = t
        model.update(m)
    }

    private func setHidden(_ hidden: Bool) {
        guard var m = meeting else { return }
        m.hiddenFromClaude = hidden
        model.update(m)
    }

    private var notesStatus: String {
        notes.isEmpty ? "Saved as you type" : (notesSaved ? "Saved" : "Saving…")
    }

    private func saveNotesSoon() {
        notesSaved = false
        notesSave?.cancel()
        notesSave = Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            flushNotes()
        }
    }

    private func flushNotes() {
        notesSave?.cancel()
        guard loaded, notes != model.store.notes(id: meetingID) else { notesSaved = true; return }
        try? model.store.saveNotes(notes, id: meetingID)
        notesSaved = true
    }

    private func copyAll() {
        guard let m = meeting else { return }
        saveTitle()
        let md = TranscriptFormatter.markdown(meeting: m, segments: segments, notes: notes, summary: summary)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
    }
}

struct SummaryTab: View {
    let summary: String?
    var hidden = false
    var aiOff = false
    var summarize: () -> Void = {}

    var body: some View {
        if let summary {
            ScrollView {
                MarkdownView(markdown: summary)
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("No summary yet")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(aiOff
                     ? "AI access is off (Settings → AI), so no assistant can summarize it."
                     : hidden
                     ? "This meeting is hidden from AI, so no assistant can summarize it."
                     : "An AI writes the summary from the transcript and your notes, using the engine chosen under Ask. It shows here once saved.")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSecondary)
                Button(action: summarize) {
                    Label("Summarize with AI", systemImage: "text.badge.star")
                }
                .controlSize(.large)
                .disabled(hidden || aiOff)
                .padding(.top, 4)
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Live and finished transcripts: a gutter with time and speaker, then the words at reading measure.
struct TranscriptList: View {
    let segments: [Segment]
    let live: [Speaker: String]
    var emptyMessage = "Words appear here as they're recognized."
    /// When the meeting has audio: clicking a turn's time plays from there.
    var onSeek: ((TimeInterval) -> Void)?

    var body: some View {
        let turns = TranscriptFormatter.turns(segments)
        let liveLines = Speaker.allCases.compactMap { s in live[s].flatMap { $0.isEmpty ? nil : (s, $0) } }
        if turns.isEmpty && liveLines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No speech yet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(emptyMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(turns) { TurnView(speaker: $0.speaker, time: $0.start, text: $0.text, isLive: false, onSeek: onSeek) }
                        ForEach(liveLines, id: \.0) { TurnView(speaker: $0.0, time: nil, text: $0.1, isLive: true) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: segments.count) { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: liveLines.map(\.1)) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }
}

/// One speaker turn: speaker and time on a line of their own, the words below, everything on one left edge
/// with the meeting title. Clicking the time plays from there when the meeting has audio.
struct TurnView: View {
    let speaker: Speaker
    let time: TimeInterval?
    let text: String
    let isLive: Bool
    var onSeek: ((TimeInterval) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SpeakerLabel(speaker: speaker)
                if let time, let onSeek {
                    Button { onSeek(time) } label: {
                        Label(TranscriptFormatter.timestamp(time), systemImage: "play.fill")
                            .labelStyle(TimeLabelStyle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.accent)
                    .help("Play from \(TranscriptFormatter.timestamp(time))")
                } else {
                    Text(time.map(TranscriptFormatter.timestamp) ?? "now")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            Text(text)
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundStyle(isLive ? Palette.inkTertiary : Palette.ink)
                .frame(maxWidth: 680, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// "▶ 01:23" in small monospaced digits, the play glyph only as a hint.
private struct TimeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 7))
            configuration.title.font(.system(size: 11).monospacedDigit())
        }
    }
}

/// Small markdown renderer for summaries: headings, bullet lists, inline styling.
struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .foregroundStyle(Palette.ink)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func line(_ raw: String) -> some View {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 4)
        } else if let h = heading(trimmed) {
            inline(h.text)
                .font(.system(size: h.level == 1 ? 20 : h.level == 2 ? 16 : 14, weight: .semibold))
                .padding(.top, h.level <= 2 ? 10 : 4)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            let indent = CGFloat(raw.prefix { $0 == " " }.count / 2) * 16
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Palette.accent).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                inline(String(trimmed.dropFirst(2))).font(.system(size: 14))
            }
            .padding(.leading, indent)
        } else {
            inline(trimmed).font(.system(size: 14)).lineSpacing(3)
        }
    }

    private func heading(_ s: String) -> (level: Int, text: String)? {
        let hashes = s.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), s.dropFirst(hashes).first == " " else { return nil }
        return (hashes, String(s.dropFirst(hashes + 1)))
    }

    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: s, options: opts) { return Text(a) }
        return Text(s)
    }
}

/// The meeting header's buttons: outlined so they hold up on the dark workspace, with a clear pressed
/// and "on" state. `prominent` is the Ask button; `active` marks a switch that's on (hidden from AI).
struct HeaderButtonStyle: ButtonStyle {
    var prominent = false
    var active = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: prominent ? .medium : .regular))
            .foregroundStyle(prominent || active ? Palette.accent : Palette.ink)
            .padding(.horizontal, prominent ? 10 : 7)
            .frame(minWidth: 30, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? Palette.rule : (active ? Palette.accent.opacity(0.14) : Palette.paperRaised))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(prominent || active ? Palette.accent.opacity(0.55) : Palette.rule)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}
