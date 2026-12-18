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
    @FocusState private var titleFocused: Bool
    @State private var storedTitle = ""
    @State private var notes = ""
    @State private var segments: [Segment] = []
    @State private var summary: String?
    @State private var chapters: [Chapter] = []
    @State private var echoes: [Segment] = []
    @State private var loaded = false
    @State private var confirmTrash = false
    @State private var confirmTranscribe = false
    @State private var notesSave: Task<Void, Never>?
    @State private var notesSaved = true
    @State private var player: MeetingPlayer?
    @State private var jump: TranscriptJump?

    private var meeting: Meeting? { model.meeting(id: meetingID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let warnings = meeting?.warnings, !warnings.isEmpty {
                RecordingWarnings(warnings: warnings)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 12)
            }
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
                TranscriptList(segments: segments, live: [:],
                               emptyMessage: canTranscribe ? "There's saved audio for this meeting. Make a transcript from it, on this Mac."
                                   : "No words were recognized in this meeting.",
                               emptyAction: canTranscribe && model.transcribing[meetingID] == nil
                                   ? ("Transcribe from Audio", { model.transcribeFromAudio(meetingID) }) : nil,
                               onSeek: player.map { p in { t in p.seek(to: t); p.play() } },
                               editing: transcriptEditing, jump: jump, chapters: chapters, top: AnyView(aboveTranscript))
            }
        }
        .task { load(); takeCitation() }
        .onChange(of: model.pendingCitation?.time) { takeCitation() }
        .onChange(of: model.revision) { reloadExternal() }
        .onChange(of: model.transcribing[meetingID] == nil) { _, finished in
            // The audio may have been repaired, so load it again.
            guard finished else { return }
            player?.stop()
            player = meeting.flatMap { MeetingPlayer(store: model.store, meeting: $0) }
        }
        .confirmationDialog("Replace this transcript?", isPresented: $confirmTranscribe) {
            Button("Replace Transcript") { model.transcribeFromAudio(meetingID) }
        } message: {
            Text("A new transcript is made from the saved audio. Changes you made to this one, such as fixed words and speakers, are lost.")
        }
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
                    .focused($titleFocused)
                    .onAppear { DispatchQueue.main.async { titleFocused = false } }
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
                    ViewThatFits(in: .horizontal) {
                        Text(TranscriptFormatter.dateLine(meeting))
                        Text(TranscriptFormatter.dateLine(meeting, short: true))
                        Text(TranscriptFormatter.dateLine(meeting, short: true)).truncationMode(.tail)
                    }
                }
                if model.findingSpeakers.contains(meetingID) {
                    Text("·")
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Finding speakers…")
                    }
                }
                if let done = model.transcribing[meetingID] {
                    Text("·")
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Transcribing… \(Int(done * 100))%").monospacedDigit()
                    }
                }
                if let meeting, !meeting.attendees.isEmpty {
                    Text("·")
                    Text(Self.withLine(meeting.attendees))
                        .help("Invited: " + meeting.attendees.joined(separator: ", "))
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
        let hidden = meeting.map { model.isHiddenFromClaude($0) } ?? false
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
                model.setHidden(!hidden, meetingID)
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
                Button("Find Speakers") { model.findSpeakers(meetingID) }
                    .disabled(!SpeakerSeparation.isAvailable || model.findingSpeakers.contains(meetingID) || !hasTheirAudio)
                    .help("Tell apart the people on the other side, on this Mac, from the saved audio")
                Button("Transcribe from Audio") {
                    tab = .transcript
                    if segments.isEmpty { model.transcribeFromAudio(meetingID) } else { confirmTranscribe = true }
                }
                .disabled(!canTranscribe || model.transcribing[meetingID] != nil)
                .help("Make the transcript again from the saved audio, on this Mac")
                Button("Fix Words in Transcript") { fixWords() }
                    .help("Apply the Words and names list in Settings → Recording to this transcript")
                if let m = meeting, model.claudeAccess, !model.isHiddenFromClaude(m) {
                    Button(chapters.isEmpty ? "Generate Chapters" : "Redo Chapters") { tab = .transcript; model.makeChapters(meetingID) }
                        .disabled(model.chaptersUnavailable(for: m) != nil || model.makingChapters[meetingID] != nil)
                        .help(model.chaptersUnavailable(for: m) ?? "Split the meeting by subject, with Apple's model on this Mac")
                }
                if !chapters.isEmpty {
                    Button("Remove Chapters") { model.removeChapters(meetingID) }
                }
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

    private var aboveTranscript: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !echoes.isEmpty {
                EchoNote(lines: echoes) { model.restoreEchoes(meetingID) }
            }
            chaptersPanel
        }
    }

    private var chaptersPanel: some View {
        let reason = meeting.flatMap { model.chaptersUnavailable(for: $0) }
        // Not worth a button on a short or live meeting, or when AI is kept away from it.
        let hide = segments.isEmpty || meeting.map { m in
            m.endedAt == nil || (m.duration ?? 0) < ChapterPlanner.minimumLength || !model.claudeAccess || model.isHiddenFromClaude(m)
        } ?? true
        return ChaptersPanel(chapters: chapters, progress: model.makingChapters[meetingID], unavailable: reason,
                             hideButton: hide, onMake: { model.makeChapters(meetingID) },
                             onJump: { jump = TranscriptJump(time: $0.start) })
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
        chapters = model.store.chapters(id: meetingID)
        echoes = model.store.echoes(id: meetingID)
        player = meeting.flatMap { MeetingPlayer(store: model.store, meeting: $0) }
        tab = summary != nil ? .summary : (segments.isEmpty && !notes.isEmpty ? .notes : .transcript)
    }

    /// A citation in Ask pointed here: show that moment in the transcript and play it.
    private func takeCitation() {
        guard loaded, let c = model.pendingCitation, c.meetingID == meetingID else { return }
        model.pendingCitation = nil
        tab = .transcript
        jump = TranscriptJump(time: c.time)
        if let player { player.seek(to: c.time); player.play() }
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
        chapters = model.store.chapters(id: meetingID)
        echoes = model.store.echoes(id: meetingID)
    }

    private func saveTitle() {
        guard let m = meeting else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != m.title else { title = m.title; return }
        storedTitle = t
        model.update(m.id) { $0.title = t }
    }

    private var notesStatus: String {
        notes.isEmpty ? "Saved as you type" : (notesSaved ? "Saved" : "Saving…")
    }

    private var canTranscribe: Bool {
        meeting?.endedAt != nil && model.recording?.meeting.id != meetingID && !model.store.audioFiles(for: meetingID).isEmpty
    }

    private var hasTheirAudio: Bool {
        (try? model.store.audioURL(for: meetingID, speaker: .them)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// "With Dana, Lars +2"
    static func withLine(_ people: [String]) -> String {
        let shown = people.prefix(2).map { $0.split(separator: " ").first.map(String.init) ?? $0 }
        return "With " + shown.joined(separator: ", ") + (people.count > 2 ? " +\(people.count - 2)" : "")
    }

    private var transcriptEditing: TranscriptEditing {
        TranscriptEditing(
            names: { [meeting, keys = segments.map(\.voiceKey)] key in
                meeting?.speakerName(key, among: keys) ?? Voices.defaultName(key, among: keys)
            },
            voices: Voices.sorted(segments.map(\.voiceKey) + ["me", "them"]),
            setText: { turn, text, split in editTurn(turn, text, split) },
            setVoice: { turn, key in setVoice(turn, key) },
            rename: { key, name in renameVoice(key, name) })
    }

    private func editTurn(_ turn: Turn, _ text: String, _ split: (word: Int, voice: String)?) {
        segments = TranscriptEdit.apply(text, to: turn.segmentIDs, in: segments, split: split)
        saveTranscript()
    }

    private func setVoice(_ turn: Turn, _ key: String) {
        let ids = Set(turn.segmentIDs)
        for i in segments.indices where ids.contains(segments[i].id) { segments[i] = segments[i].said(by: key) }
        saveTranscript()
    }

    private func renameVoice(_ key: String, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        model.update(meetingID) { $0.speakerNames[key] = n.isEmpty ? nil : n }
        model.learnVoice(key, name: n, meetingID: meetingID)
    }

    /// Runs the vocabulary over the saved transcript (for lists made after the meeting).
    private func fixWords() {
        let vocabulary = RecordingPrefs.current().vocabulary.adding(meeting?.attendees ?? [])
        guard !vocabulary.isEmpty else {
            model.errorMessage = "Add words and names in Settings → Recording first."
            return
        }
        var changed = 0
        for i in segments.indices {
            let fixed = vocabulary.correct(segments[i].text, isWord: SpellCheck.isWord)
            if fixed != segments[i].text { segments[i].text = fixed; changed += 1 }
        }
        if changed > 0 { saveTranscript() }
        model.errorMessage = changed == 0 ? "No words needed fixing." : "Fixed words in \(changed) \(changed == 1 ? "line" : "lines")."
    }

    private func saveTranscript() {
        do { try model.store.saveTranscript(segments, id: meetingID) } catch { model.fail(nil, error, logged: "Couldn't save the transcript") }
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
        let md = TranscriptFormatter.markdown(meeting: m, segments: segments, notes: notes, summary: summary, chapters: chapters)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
    }
}

/// Says which microphone lines were left out as echoes of the speakers, and puts them back.
private struct EchoNote: View {
    let lines: [Segment]
    let onRestore: () -> Void
    @State private var showing = false

    var body: some View {
        HStack(spacing: 10) {
            Text(lines.count == 1 ? "1 line from your microphone repeated your speakers and was left out."
                                  : "\(lines.count) lines from your microphone repeated your speakers and were left out.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.inkSecondary)
            Button("Show") { showing = true }
                .buttonStyle(HeaderButtonStyle())
                .popover(isPresented: $showing, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(lines) { line in
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(TranscriptFormatter.timestamp(line.start))
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(Palette.inkTertiary)
                                        Text(line.text)
                                            .font(.system(size: 13))
                                            .foregroundStyle(Palette.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 260)
                        .fixedSize(horizontal: false, vertical: true)
                        Button(lines.count == 1 ? "Put It Back" : "Put Them Back") {
                            showing = false
                            onRestore()
                        }
                    }
                    .padding(16)
                    .frame(width: 380)
                }
        }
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
/// What a saved transcript lets you change: a turn's words and speaker, and a speaker's name.
struct TranscriptEditing {
    var names: (String) -> String
    /// Voice keys to offer, in order: me, them, them-2…
    var voices: [String]
    /// New words for a turn and, when split, the word from which the rest was said by another voice.
    var setText: (Turn, String, (word: Int, voice: String)?) -> Void
    var setVoice: (Turn, String) -> Void
    var rename: (String, String) -> Void

    var newVoiceKey: String {
        let n = voices.compactMap { $0.hasPrefix("them-") ? Int($0.dropFirst(5)) : nil }.max() ?? 1
        return "them-\(n + 1)"
    }
}

/// Asks the transcript to scroll to and mark the turn at a time (from a citation in Ask).
struct TranscriptJump: Equatable {
    var time: TimeInterval
    var token = UUID()
}

struct TranscriptList: View {
    let segments: [Segment]
    let live: [Speaker: String]
    var emptyMessage = "Words appear here as they're recognized."
    /// A button under the empty message.
    var emptyAction: (title: String, run: () -> Void)?
    /// When the meeting has audio: clicking a turn's time plays from there.
    var onSeek: ((TimeInterval) -> Void)?
    var editing: TranscriptEditing?
    var jump: TranscriptJump?
    var chapters: [Chapter] = []
    /// Shown above the first line (the chapters list or the button that makes them).
    var top: AnyView?
    @State private var marked: UUID?

    var body: some View {
        let turns = TranscriptFormatter.turns(segments)
        let liveLines = Speaker.allCases.compactMap { s in live[s].flatMap { $0.isEmpty ? nil : (s, $0) } }
        let keys = segments.map(\.voiceKey)
        let name = editing?.names ?? { Voices.defaultName($0, among: keys) }
        if turns.isEmpty && liveLines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No speech yet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(emptyMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSecondary)
                if let emptyAction {
                    Button(emptyAction.title, action: emptyAction.run)
                        .controlSize(.large)
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if let top { top }
                        let headings = Self.headings(chapters, turns)
                        ForEach(turns) { t in
                            if let h = headings[t.id] { ChapterHeading(title: h) }
                            TurnView(voice: t.voice, name: name(t.voice), time: t.start, text: t.paragraphs.joined(separator: "\n\n"), isLive: false,
                                     marked: marked == t.id, onSeek: onSeek, editing: editing, turn: t)
                                .id(t.id)
                        }
                        ForEach(liveLines, id: \.0) { TurnView(voice: $0.0.rawValue, name: $0.0.label, time: nil, text: $0.1, isLive: true) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: segments.count) {
                    guard editing == nil else { return } // only follow along while recording
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: liveLines.map(\.1)) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: jump) { go(to: jump, in: turns, proxy) }
                .onAppear { go(to: jump, in: turns, proxy) }
            }
        }
    }

    /// Which turn each chapter's title goes above: the first turn at or after the chapter's start.
    static func headings(_ chapters: [Chapter], _ turns: [Turn]) -> [UUID: String] {
        var out: [UUID: String] = [:]
        for c in chapters {
            if let t = turns.first(where: { $0.start >= c.start - 0.01 }), out[t.id] == nil { out[t.id] = c.title }
        }
        return out
    }

    private func go(to jump: TranscriptJump?, in turns: [Turn], _ proxy: ScrollViewProxy) {
        guard let jump, let t = turns.last(where: { $0.start <= jump.time + 0.5 }) ?? turns.first else { return }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(t.id, anchor: .center) }
            marked = t.id
        }
    }
}

/// One speaker turn: speaker and time on a line of their own, the words below, everything on one left edge
/// with the meeting title. Clicking the time plays from there when the meeting has audio. In a saved
/// meeting the speaker label is a menu (move the turn to another voice, rename a voice) and the words
/// can be edited.
struct TurnView: View {
    let voice: String
    let name: String
    let time: TimeInterval?
    let text: String
    let isLive: Bool
    var marked = false
    var onSeek: ((TimeInterval) -> Void)?
    var editing: TranscriptEditing?
    var turn: Turn?

    @State private var draft: String?
    /// Where the cursor is in `draft`, in UTF-16 units, as the text editor itself reports it.
    @State private var cursor: Int?
    @State private var hovering = false
    @State private var renaming: String?
    @State private var newName = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let editing, let turn {
                    Menu { speakerMenu(editing, turn) } label: { SpeakerLabel(voice: voice, name: name) }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Change who said this, or rename “\(name)”")
                } else {
                    SpeakerLabel(voice: voice, name: name)
                }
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
                if editing != nil, draft == nil {
                    Button { startEditing() } label: { Image(systemName: "pencil") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.inkTertiary)
                        .opacity(hovering ? 1 : 0)
                        .help("Correct these words, or split them between two people")
                        .accessibilityLabel("Edit")
                }
            }
            if draft != nil {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("", text: Binding(get: { draft ?? "" }, set: { draft = $0 }), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .focused($fieldFocused)
                        .onSubmit { save() }
                        .onExitCommand { draft = nil }
                        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
                            guard fieldFocused, let editor = note.object as? NSTextView,
                                  editor.isFieldEditor, editor.string == draft else { return }
                            cursor = editor.selectedRange().location
                        }
                        .padding(8)
                        .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.accent.opacity(0.7), lineWidth: 1.5))
                    HStack(spacing: 8) {
                        Button("Save") { save() }.buttonStyle(HeaderButtonStyle(prominent: true))
                        Button("Cancel") { draft = nil }.buttonStyle(HeaderButtonStyle())
                        if let editing {
                            Menu("Split at Cursor") {
                                Section("The rest was said by") {
                                    ForEach(editing.voices.filter { $0 != voice }, id: \.self) { key in
                                        Button(editing.names(key)) { save(splitFor: key) }
                                    }
                                    Button("New Speaker") { save(splitFor: editing.newVoiceKey) }
                                }
                            }
                            .menuStyle(.button)
                            .buttonStyle(HeaderButtonStyle())
                            .fixedSize()
                            .disabled(splitWord == nil)
                            .help("Two people in one line? Click where the second one starts, then pick who it is.")
                        }
                        Text("Return saves · Esc cancels · empty removes the line")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkTertiary)
                    }
                    // The transcript's text is selectable; here that would let a button's own label take the cursor.
                    .textSelection(.disabled)
                }
                .frame(maxWidth: 680, alignment: .leading)
            } else {
                Text(text)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(isLive ? Palette.inkTertiary : Palette.ink)
                    .frame(maxWidth: 680, alignment: .leading)
                    // The pencil only exists for a pointer; this is how VoiceOver gets to editing.
                    .accessibilityActions {
                        if editing != nil { Button("Edit") { startEditing() } }
                    }
            }
        }
        .padding(.vertical, marked ? 6 : 0)
        .padding(.horizontal, marked ? 8 : 0)
        .background(marked ? Palette.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, marked ? -8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering = $0 }
        .contextMenu {
            if let editing, let turn {
                Button("Edit Words") { startEditing() }
                Menu("Speaker") { speakerMenu(editing, turn) }
            }
        }
        // Each control on its own, so VoiceOver can reach the speaker, the time and the text field.
        .accessibilityElement(children: .contain)
        .alert("Rename speaker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let key = renaming { editing?.rename(key, newName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Changes the name everywhere in this meeting. Leave it empty to go back to “\(renaming.map { Voices.defaultName($0, among: editing?.voices ?? []) } ?? "")”.")
        }
    }

    @ViewBuilder
    private func speakerMenu(_ editing: TranscriptEditing, _ turn: Turn) -> some View {
        Section("Said by") {
            ForEach(editing.voices, id: \.self) { key in
                Button {
                    editing.setVoice(turn, key)
                } label: {
                    if key == voice { Label(editing.names(key), systemImage: "checkmark") } else { Text(editing.names(key)) }
                }
            }
            Button("New Speaker") { editing.setVoice(turn, editing.newVoiceKey) }
        }
        Divider()
        Button("Rename “\(name)”") {
            newName = editing.names(voice) == Voices.defaultName(voice, among: editing.voices) ? "" : editing.names(voice)
            renaming = voice
        }
    }

    private func startEditing() {
        cursor = nil
        draft = text
        DispatchQueue.main.async {
            fieldFocused = true
            // Focusing selects everything, and the next key would wipe the line: put the cursor at the end.
            DispatchQueue.main.async {
                guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
        }
    }

    private func save() {
        if let turn, let draft, draft != text { editing?.setText(turn, draft, nil) }
        draft = nil
    }

    private func save(splitFor key: String) {
        if let turn, let draft, let word = splitWord { editing?.setText(turn, draft, (word, key)) }
        draft = nil
    }

    /// The word the cursor is before, when there are words on both sides of it.
    private var splitWord: Int? {
        guard let draft, let cursor else { return nil }
        return TranscriptEdit.splitWord(at: cursor, in: draft)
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
