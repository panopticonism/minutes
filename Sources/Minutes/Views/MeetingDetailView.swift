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

    private var meeting: Meeting? { model.meeting(id: meetingID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Palette.rule).frame(height: 1)
            switch tab {
            case .summary: SummaryTab(summary: summary)
            case .notes:
                TextEditor(text: $notes)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(Palette.ink)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: notes) { saveNotesSoon() }
            case .transcript: TranscriptList(segments: segments, live: [:])
            }
        }
        .toolbar { toolbarItems }
        .task { load() }
        .onChange(of: model.revision) { reloadExternal() }
        .onDisappear { flushNotes() }
        .confirmationDialog("Move “\(title)” to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { model.trash(meetingID) }
        } message: {
            Text("The transcript, notes and summary go to the Trash. You can put them back from there.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .onSubmit(saveTitle)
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
                    Label("Hidden from Claude", systemImage: "eye.slash").labelStyle(.titleAndIcon)
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(1)
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup {
            let hiddenFolder = meeting.flatMap { model.folder(of: $0) }.flatMap { $0.hiddenFromClaude ? $0 : nil }
            let hidden = (meeting?.hiddenFromClaude ?? false) || hiddenFolder != nil
            Toggle(isOn: Binding(get: { hidden }, set: setHidden)) {
                Label("Hide from Claude", systemImage: hidden ? "eye.slash.fill" : "eye")
            }
            .disabled(hiddenFolder != nil)
            .help(hiddenFolder.map { "Hidden from Claude because the folder “\($0.name)” is hidden" }
                  ?? (hidden ? "Hidden from Claude: it can't list, search or read this meeting"
                             : "Claude can read this meeting when you ask it to. Click to hide it."))
            Button {
                copyAll()
            } label: {
                Label("Copy as Markdown", systemImage: "doc.on.doc")
            }
            .help("Copy the meeting as Markdown")
            Menu {
                Button("Show in Finder") { model.revealInFinder(meetingID) }
                Divider()
                Button("Move to Trash…", role: .destructive) { confirmTrash = true }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .help("More")
            .accessibilityLabel("More")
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

    private func saveNotesSoon() {
        notesSave?.cancel()
        notesSave = Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            flushNotes()
        }
    }

    private func flushNotes() {
        notesSave?.cancel()
        guard loaded, notes != model.store.notes(id: meetingID) else { return }
        try? model.store.saveNotes(notes, id: meetingID)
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
                Text("Summaries are written by Claude, from Claude Desktop or Claude Code with Minutes connected. Try asking:")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSecondary)
                Text("“Summarize my latest meeting and save it to Minutes.”")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(turns) { TurnView(speaker: $0.speaker, time: $0.start, text: $0.text, isLive: false) }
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

struct TurnView: View {
    let speaker: Speaker
    let time: TimeInterval?
    let text: String
    let isLive: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .trailing, spacing: 5) {
                Text(time.map(TranscriptFormatter.timestamp) ?? "now")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Palette.inkTertiary)
                SpeakerLabel(speaker: speaker)
            }
            .frame(width: 52, alignment: .trailing)
            Text(text)
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundStyle(isLive ? Palette.inkTertiary : Palette.ink)
                .frame(maxWidth: 620, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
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
