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
            Divider()
            switch tab {
            case .summary: SummaryTab(summary: summary)
            case .notes:
                TextEditor(text: $notes)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(12)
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
                .font(.title2.weight(.semibold))
                .onSubmit(saveTitle)
            HStack(spacing: 12) {
                if let meeting { Text(TranscriptFormatter.dateLine(meeting)).foregroundStyle(.secondary) }
                Text("\(TranscriptFormatter.wordCount(segments)) words").foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .font(.callout)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup {
            Toggle(isOn: Binding(get: { meeting?.hiddenFromClaude ?? false }, set: setHidden)) {
                Label("Hide from Claude", systemImage: (meeting?.hiddenFromClaude ?? false) ? "eye.slash.fill" : "eye")
            }
            .help((meeting?.hiddenFromClaude ?? false)
                  ? "Hidden from Claude: it can't list, search or read this meeting"
                  : "Claude can read this meeting when you ask it to. Click to hide it.")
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
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView {
                Label("No summary yet", systemImage: "sparkles")
            } description: {
                Text("Summaries come from Claude. In Claude Desktop or Claude Code, with Minutes connected, ask:\n“Summarize my latest meeting and save it to Minutes.”")
            }
        }
    }
}

/// Live and finished transcripts: one paragraph per speaker turn.
struct TranscriptList: View {
    let segments: [Segment]
    let live: [Speaker: String]

    var body: some View {
        let turns = TranscriptFormatter.turns(segments)
        let liveLines = Speaker.allCases.compactMap { s in live[s].flatMap { $0.isEmpty ? nil : (s, $0) } }
        if turns.isEmpty && liveLines.isEmpty {
            ContentUnavailableView("No speech yet", systemImage: "text.bubble",
                                   description: Text("Words appear here as they're recognized."))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(turns) { TurnView(speaker: $0.speaker, time: $0.start, text: $0.text, isLive: false) }
                        ForEach(liveLines, id: \.0) { TurnView(speaker: $0.0, time: nil, text: $0.1, isLive: true) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .textSelection(.enabled)
                    .padding(20)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: segments.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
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
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(speaker.label).fontWeight(.semibold).foregroundStyle(speaker == .me ? Color.accentColor : Color.orange)
                if let time { Text(TranscriptFormatter.timestamp(time)).monospacedDigit().foregroundStyle(.tertiary) }
            }
            .font(.caption)
            Text(text)
                .foregroundStyle(isLive ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Small markdown renderer for summaries: headings, bullet and numbered lists, inline styling.
struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func line(_ raw: String) -> some View {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 4)
        } else if let h = heading(trimmed) {
            inline(h.text).font(h.level == 1 ? .title2.bold() : h.level == 2 ? .title3.bold() : .headline)
                .padding(.top, 6)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            let indent = CGFloat(raw.prefix { $0 == " " }.count / 2) * 16
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                inline(String(trimmed.dropFirst(2)))
            }
            .padding(.leading, indent)
        } else {
            inline(trimmed)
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
