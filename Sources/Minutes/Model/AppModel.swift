import AppKit
import MinutesAudio
import MinutesCore
import Observation

@MainActor @Observable
final class AppModel {
    let store: MeetingStore
    /// Chats shown under Ask in the sidebar.
    let chat: ChatModel
    let notes: NotesSaver
    private(set) var meetings: [Meeting] = []
    private(set) var folders: [MeetingFolder] = []
    /// The folders column: which meetings the middle column shows, and where new recordings are filed.
    var scope: FolderScope? = .all
    /// The Ask row in the sidebar is selected: the window shows chats instead of meetings.
    var showingAsk = false
    /// A pending "show this moment" from a citation in Ask: the meeting opens on its transcript there.
    var selection: String?
    private(set) var recording: RecordingSession?
    private(set) var isStarting = false
    /// Stop was asked for while the recording was still starting (loading the speech model): it stops
    /// as soon as it has started, instead of being left running with nothing to stop it.
    @ObservationIgnored private var stopRequested = false
    var errorMessage: String?
    /// Privacy Curtain: covers meeting content (for screen sharing). Recording continues underneath.
    var curtainDrawn = false
    /// The ⌘K box for jumping to a meeting, folder or chat.
    var showingQuickOpen = false
    var showingHelp = false
    /// Bumped when a meeting's files change underneath an open view (e.g. Claude saved a summary).
    private(set) var revision = 0

    /// Whether AI may read meetings, as it is in the settings file every AI path checks.
    private(set) var claudeAccess: Bool

    /// The switch only moves once the file has changed, so it never shows "off" while AI still has access.
    func setClaudeAccess(_ on: Bool) {
        if !on {
            // No AI may read meetings now, so Ask goes away entirely (and anything running stops).
            chat.stop()
            showingAsk = false
        }
        do { try store.saveSettings(SharedSettings(claudeAccess: on)) }
        catch {
            fail("AI access is still \(Log.on(!on)), because the setting couldn't be saved", error, logged: "Couldn't change AI access")
            return
        }
        claudeAccess = on
        Log.write(.app, "AI access \(Log.on(on))")
    }

    var isRecording: Bool { recording != nil }

    @ObservationIgnored private var watcher: DirectoryWatcher?
    /// Notices calls starting and ending (see CallDetector).
    let calls = CallDetector()
    /// The next calendar meeting, for the menu bar (nil without calendar naming).
    private(set) var upcoming: CalendarLink.Event?
    /// Ticks so "in 10 min" stays current.
    private(set) var clock = Date()
    @ObservationIgnored private var upcomingTimer: Timer?
    @ObservationIgnored private var previewEvent: CalendarLink.Event?
    let prompts = PromptLibrary()
    /// A citation was clicked: the meeting view opens its transcript at this time and plays from there.
    var pendingCitation: (meetingID: String, time: TimeInterval)?
    /// Meetings whose speakers are being told apart right now.
    private(set) var findingSpeakers: Set<String> = []
    /// Meetings whose chapters are being made, with how far along each is (0…1).
    private(set) var makingChapters: [String: Double] = [:]
    /// Meetings being transcribed from their saved audio, with how far along each is (0…1).
    private(set) var transcribing: [String: Double] = [:]

    init() {
        let store = MeetingStore()
        self.store = store
        self.chat = ChatModel(store: store)
        self.notes = NotesSaver(store: store)
        try? store.ensureDirectories()
        claudeAccess = store.loadSettings().claudeAccess
        store.backUpFolders()
        ChatEngines.removeOldWorkDir(store)
        reload()
        checkPrivacyFiles()
        recoverInterrupted()
        // Claude can rename meetings or save summaries through MCP while the app is open.
        watcher = DirectoryWatcher(url: store.meetingsDir) { [weak self] in
            Task { @MainActor in self?.externalChange() }
        }
        notes.onFailure = { [weak self] error in
            self?.fail("Your notes can't be saved right now. Minutes keeps trying, so leave it open", error, logged: "Couldn't save notes")
        }
        calls.onStart = { [weak self] call in
            Log.write(.calls, "\(call.appName) call started")
            self?.callStarted(call)
        }
        calls.onEnd = { [weak self] call in
            Log.write(.calls, "\(call.appName) call ended")
            self?.callEnded(call)
        }
        calls.onOff = { [weak self] in
            Log.write(.calls, "detection switched off during a call")
            self?.callWaiting = nil
            self?.cancelEnding()
            if self?.recording == nil { CallPrompt.hide() }
        }
        calls.start()
        GlobalKeys.update(model: self)

        refreshUpcoming()
        upcomingTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUpcoming() }
        }
        // `--preview-upcoming` fakes a meeting in 10 minutes; `--preview-call` also shows the call card.
        // A copy already running gets the request (a notification on this Mac only) so there's one menu bar item.
        DistributedNotificationCenter.default().addObserver(forName: Self.previewNote, object: nil, queue: .main) { [weak self] note in
            let mode = note.object as? String
            MainActor.assumeIsolated { self?.preview(mode) }
            DistributedNotificationCenter.default().postNotificationName(
                Self.previewAck, object: nil, userInfo: nil, deliverImmediately: true)
        }
        let args = CommandLine.arguments
        if let mode = ["--preview-upcoming", "--preview-call", "--preview-trouble", "--preview-ending", "--preview-login"].first(where: args.contains) {
            preview(mode)
        }
    }

    /// Tells the user about a failure and puts it in the log. `logged` replaces words the log shouldn't have.
    func fail(_ what: String?, _ error: Error, logged: String? = nil) {
        errorMessage = [what, error.localizedDescription].compactMap { $0 }.joined(separator: ": ")
        Log.problem(.app, logged ?? what ?? "error", error)
    }

    static let previewNote = Notification.Name("local.minutes.preview")
    static let previewAck = Notification.Name("local.minutes.preview.ack")


    /// Shows a made-up meeting (and, for `--preview-call`, the call card) to see how they look.
    func preview(_ mode: String?) {
        if mode == "--preview-trouble" {
            CallPrompt.showTrouble("Your microphone stopped recording at 14:05:12. Minutes keeps trying. Check the input in Sound settings.", preview: true)
            return
        }
        if mode == "--preview-ending" {
            CallPrompt.showEnding(appName: "Zoom", at: Date().addingTimeInterval(Self.endingCountdown), preview: true, stop: {}, keep: {})
            return
        }
        if mode == "--preview-login" {
            CallPrompt.showLoginOffer(preview: true) {}
            return
        }
        let call = mode == "--preview-call"
        previewEvent = .sample(startingIn: call ? 0.5 : 10)
        refreshUpcoming()
        guard call else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.callStarted(CallDetector.Call(bundleID: "com.apple.FaceTime", appName: "FaceTime"), preview: true)
        }
    }

    private func refreshUpcoming() {
        clock = Date()
        upcoming = previewEvent ?? CalendarLink.shared.nextEvent()
    }

    /// The meeting a call or recording right now belongs to: going on, or starting within a few minutes.
    var eventNow: CalendarLink.Event? {
        CalendarLink.shared.currentEvent() ?? previewEvent.flatMap { $0.start.timeIntervalSinceNow < 10 * 60 ? $0 : nil }
    }

    // MARK: Calls

    /// The call a recording is about to stop for; the countdown card is up.
    @ObservationIgnored private var ending: Task<Void, Never>?
    /// A call that started while the previous recording was still being saved: asked about right after.
    @ObservationIgnored private var callWaiting: CallDetector.Call?
    /// The call a recording stopped for, while it counts down.
    @ObservationIgnored private var endedCall: CallDetector.Call?

    private func callStarted(_ call: CallDetector.Call, preview: Bool = false) {
        if let session = recording, !preview {
            if session.phase == .finishing || session.phase == .done {
                callWaiting = call
            } else if ending != nil, endedCall == call {
                cancelEnding() // the same call is back: it wasn't over
                session.call = call
            } else if session.call == nil, Date().timeIntervalSince(session.meeting.startedAt) < 5 * 60 {
                session.call = call // recording was started first, then the call was joined
                Log.write(.calls, "this recording is of the \(call.appName) call")
            }
            return
        }
        guard recording == nil, !isStarting else { return }
        let event = eventNow
        switch preview ? .ask : CallPrefs.mode {
        case .off: return
        case .record: Task { await startRecording(event: event) }
        case .ask:
            CallPrompt.show(call: call, event: event, folder: scopeFolderName, preview: preview) { [weak self] in
                Task { await self?.startRecording(event: event) }
            }
        }
    }

    /// The folder a new recording would be filed in: the one that's open.
    var scopeFolderName: String? {
        if case .folder(let id) = scope { return folder(id: id)?.name }
        return nil
    }

    private func callEnded(_ call: CallDetector.Call) {
        if callWaiting == call { callWaiting = nil }
        guard let session = recording else {
            CallPrompt.hide()
            return
        }
        guard session.call == call, CallPrefs.stopWhenCallEnds, session.phase == .recording, ending == nil else { return }
        // A moment to object: a call app restarting its audio can look like the end.
        let end = Date().addingTimeInterval(Self.endingCountdown)
        endedCall = call
        session.call = nil
        Log.write(.calls, "recording stops in \(Int(Self.endingCountdown)) s")
        CallPrompt.showEnding(appName: call.appName, at: end,
                              stop: { [weak self] in Task { await self?.stopRecording() } },
                              keep: { [weak self] in self?.cancelEnding() })
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.endingCountdown))
            guard !Task.isCancelled, let self else { return }
            self.ending = nil
            await self.stopRecording()
        }
    }

    private static let endingCountdown: TimeInterval = 15

    private func cancelEnding() {
        guard ending != nil else { return }
        ending?.cancel()
        ending = nil
        endedCall = nil
        Log.write(.calls, "countdown cancelled")
        CallPrompt.hide()
    }

    /// Once, after the first recording: calls can only be noticed while Minutes is open.
    private func offerLogin() {
        let key = "offeredLoginForCalls"
        guard CallPrefs.mode != .off, !LoginItem.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        CallPrompt.showLoginOffer { [weak self] in
            if let problem = LoginItem.set(true) { self?.errorMessage = problem }
        }
    }

    func reload() {
        meetings = store.meetings()
        folders = store.folders()
        if case .folder(let id) = scope, !folders.contains(where: { $0.id == id }) { scope = .all }
    }

    /// Files that decide what AI may read, and can't be read themselves: AI is kept out, and the user told.
    private func checkPrivacyFiles() {
        var problems: [String] = []
        if !store.settingsAreReadable {
            problems.append("Minutes' settings file can't be read, so AI access is off. Turn it on again under Settings → AI if you want it.")
        }
        if !store.foldersAreReadable { problems.append(StoreError.foldersUnreadable.localizedDescription) }
        guard !problems.isEmpty else { return }
        Log.write(.app, "PROBLEM can't read: settings \(!store.settingsAreReadable), folders \(!store.foldersAreReadable)")
        errorMessage = problems.joined(separator: "\n\n")
    }

    private func externalChange() {
        recording?.refresh()
        reload()
        claudeAccess = store.loadSettings().claudeAccess
        revision += 1
    }

    func meeting(id: String) -> Meeting? { meetings.first { $0.id == id } }

    /// Shows Ask with a fresh chat about this meeting or folder (or about everything, with nil).
    func ask(about context: ChatContext?) {
        guard claudeAccess else { return }
        chat.newChat(context: context)
        showingAsk = true
    }

    /// Opens the meeting a citation link points at, at that moment.
    func openCitation(_ url: URL) -> Bool {
        guard let c = Citation.parse(url) else { return false }
        guard let m = meeting(id: c.meetingID) else {
            errorMessage = "That meeting isn't in Minutes any more."
            return true
        }
        if let scope, !meetings(in: scope).contains(where: { $0.id == m.id }) { self.scope = .all }
        if scope == nil { scope = .all }
        pendingCitation = (m.id, c.time)
        showingAsk = false
        selection = m.id
        return true
    }

    func askContext(for m: Meeting) -> ChatContext {
        ChatContext(kind: .meeting, ref: m.id,
                    label: "\(m.title) · \(m.startedAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))")
    }

    // MARK: Folders

    func folder(of m: Meeting) -> MeetingFolder? { store.folder(of: m, in: folders) }
    func folder(id: String) -> MeetingFolder? { folders.first { $0.id == id } }
    func isHiddenFromClaude(_ m: Meeting) -> Bool { store.isHiddenFromClaude(m, folders: folders) }

    func meetings(in scope: FolderScope) -> [Meeting] {
        switch scope {
        case .all: meetings
        case .unfiled: meetings.filter { folder(of: $0) == nil }
        case .folder(let id): meetings.filter { folder(of: $0)?.id == id }
        }
    }

    func title(of scope: FolderScope) -> String {
        switch scope {
        case .all: "All Meetings"
        case .unfiled: "Unfiled"
        case .folder(let id): folder(id: id)?.name ?? "Folder"
        }
    }

    /// Creates a folder and selects it. Returns an error message for the name field, or nil on success.
    @discardableResult
    func createFolder(named name: String) -> String? {
        do {
            let f = try store.createFolder(named: name)
            reload()
            scope = .folder(f.id)
            return nil
        } catch { return error.localizedDescription }
    }

    @discardableResult
    func renameFolder(_ id: String, to name: String) -> String? {
        guard var f = folder(id: id) else { return FolderError.notFound.localizedDescription }
        f.name = name
        do { try store.updateFolder(f); reload(); return nil }
        catch { return error.localizedDescription }
    }

    func setFolderHidden(_ id: String, _ hidden: Bool) {
        guard var f = folder(id: id) else { return }
        f.hiddenFromClaude = hidden
        do { try store.updateFolder(f); reload(); revision += 1 }
        catch { fail(nil, error, logged: "Couldn't change the folder") }
    }

    func deleteFolder(_ id: String) {
        do {
            try store.deleteFolder(id: id)
            if scope == .folder(id) { scope = .all }
            reload()
            revision += 1
        } catch { fail("Couldn't delete the folder", error) }
    }

    func move(_ meetingIDs: [String], to folderID: String?) {
        do {
            for id in meetingIDs {
                if let session = recording, session.meeting.id == id {
                    session.setFolder(folderID) // the session writes its own copy of meeting.json
                } else {
                    try store.move(meetingID: id, toFolder: folderID)
                }
            }
            reload()
            revision += 1
        } catch { fail("Couldn't move the meeting", error) }
    }

    // MARK: Recording

    func toggleRecording() {
        Task {
            if isRecording || isStarting { await stopRecording() } else { await startRecording() }
        }
    }

    func startRecording(event: CalendarLink.Event? = nil) async {
        guard recording == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            // File the new recording in the folder that's open, if any.
            var folderID: String?
            if case .folder(let id) = scope { folderID = id }
            let meeting = try store.createMeeting(folderID: folderID)
            let session = RecordingSession(store: store, meeting: meeting)
            if let event = event ?? CalendarLink.shared.currentEvent() { session.apply(event) }
            // Recording during a call: it can stop by itself when the call ends.
            session.call = calls.current
            CallPrompt.hide()
            session.onTrouble = { [weak self] message in
                guard self?.ending == nil else { return } // the countdown card is up
                if let message { CallPrompt.showTrouble(message) } else { CallPrompt.hide() }
            }
            recording = session
            reload()
            selection = meeting.id
            showingAsk = false // a new recording always comes to the front
            do {
                stopRequested = false
                try await session.start(prefs: .current())
                if stopRequested {
                    isStarting = false
                    await stopRecording()
                } else if let call = session.call, calls.current != call, CallPrefs.mode != .off {
                    callEnded(call) // while the speech model was loading
                }
            } catch {
                recording = nil
                try? store.trash(id: meeting.id)
                reload()
                selection = meetings.first?.id
                throw error
            }
        } catch {
            fail(nil, error, logged: "Couldn't start recording")
        }
    }

    func stopRecording() async {
        // Pressed while the speech model loads: stop as soon as the recording has started.
        guard !isStarting else {
            stopRequested = true
            return
        }
        guard let session = recording else { return }
        cancelEnding()
        CallPrompt.hide()
        await session.stop()
        // Someone else asked for the stop as well and has done the rest; there may be a new recording by now.
        guard recording === session else { return }
        if session.isUnsaved {
            guard !isKeepingOn else { return }
            await keepSaving(session)
            guard recording === session else { return }
        }
        recording = nil
        reload()
        selection = session.meeting.id
        revision += 1
        if Prefs.separatesSpeakers, SpeakerSeparation.isAvailable,
           let audio = try? store.audioURL(for: session.meeting.id, speaker: .them),
           FileManager.default.fileExists(atPath: audio.path) {
            findSpeakers(session.meeting.id, quiet: true)
        }
        if let call = callWaiting {
            callWaiting = nil
            callStarted(call)
        } else {
            offerLogin()
        }
    }

    /// The disk is full, say: holds on to the meeting until it can be saved.
    private func keepSaving(_ session: RecordingSession) async {
        isKeepingOn = true
        defer { isKeepingOn = false }
        errorMessage = "The meeting couldn't be saved completely. If the disk is full, make some room. Minutes keeps trying, so leave it open until this meeting is done."
        while session.isUnsaved {
            try? await Task.sleep(for: .seconds(3))
            session.saveEverything()
        }
    }
    @ObservationIgnored private var isKeepingOn = false

    /// Quitting: finishes the recording first, however far along it is. False when that can't be saved yet,
    /// and quitting would lose it.
    func finishBeforeQuitting() async -> Bool {
        if isStarting {
            // It stops as soon as it has started. Not waited for for long: macOS may be asking for permission.
            stopRequested = true
            for _ in 0..<50 where isStarting { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard let session = recording, !isStarting else { return true }
        cancelEnding()
        await session.stop()
        if session.isUnsaved { session.saveEverything() }
        guard session.isUnsaved else { return true }
        Log.write(.app, "PROBLEM not quitting: the meeting isn't saved yet")
        Task { await stopRecording() } // tells the user and keeps trying
        return false
    }

    /// Finishes meetings whose recording was cut off by a crash, a forced quit or the Mac going off.
    private func recoverInterrupted() {
        let found = store.interrupted()
        guard !found.isEmpty else { return }
        let store = store
        Task {
            var saved: [Meeting] = []
            for m in found {
                guard recording?.meeting.id != m.id, let lock = store.recordingLock(for: m.id) else { continue } // being recorded
                defer {
                    withExtendedLifetime(lock) {}
                    store.removeRecordingLock(for: m.id)
                }
                for (speaker, stream) in store.liveAudioFiles(for: m.id) {
                    do { try await LiveAudio.finish(stream, as: store.audioURL(for: m.id, speaker: speaker)) }
                    catch { Log.problem(.audio, "finishing an audio file of \(m.id)", error) }
                }
                guard m.endedAt == nil else { continue }
                var audio: [Speaker: TimeInterval] = [:]
                for (speaker, url) in store.audioFiles(for: m.id) { audio[speaker] = LiveAudio.seconds(of: url) }
                do {
                    let fillIn = audio.isEmpty ? (store.audioFiles(for: m.id).isEmpty ? "" : " Its audio file can't be opened.") : " If the end of the transcript is missing, Transcribe from Audio, in the meeting's ⋯ menu, makes it complete."
                    if let done = try store.closeInterrupted(id: m.id, audio: audio,
                                                             warning: "Minutes was cut off during this recording. This is what was recorded until then." + fillIn) {
                        Log.write(.recording, "recovered \(m.id), which was cut off: \(Int(done.duration ?? 0)) s, audio of \(audio.count) sides")
                        saved.append(done)
                    } else {
                        try store.trash(id: m.id)
                        Log.write(.recording, "removed \(m.id), which was cut off before anything was recorded")
                    }
                } catch { Log.problem(.recording, "recovering \(m.id)", error) }
            }
            reload()
            revision += 1
            guard let newest = saved.first else { return }
            if recording == nil, !showingAsk { selection = newest.id }
            let what = saved.count == 1 ? "“\(newest.title)” was cut off while it was being recorded. What was recorded until then is saved."
                                        : "\(saved.count) meetings were cut off while they were being recorded. What was recorded until then is saved."
            errorMessage = [errorMessage, what].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    /// Puts back the lines that were left out as echoes.
    func restoreEchoes(_ id: String) {
        do { try store.restoreEchoes(id: id); revision += 1 }
        catch { fail("Couldn't put the lines back", error) }
    }

    /// Tells apart the people on the other side and labels their lines (Speaker 2, Speaker 3, …).
    /// `quiet` skips the error message (after a recording, when it runs on its own).
    func findSpeakers(_ id: String, quiet: Bool = false) {
        guard !findingSpeakers.contains(id) else { return }
        findingSpeakers.insert(id)
        let store = store
        Task {
            defer { findingSpeakers.remove(id) }
            do {
                let audio = try store.audioURL(for: id, speaker: .them)
                let found = try await Task.detached(priority: .utility) { try await SpeakerSeparation.turns(in: audio) }.value
                // Read the transcript only now, so edits made while this ran aren't lost.
                let segments = store.transcript(id: id)
                // Turns are timed from the start of the audio file; lines from the start of the meeting.
                let offset = store.meeting(id: id)?.meetingTime(0, speaker: .them) ?? 0
                let (labelled, keys) = Voices.assignment(found.turns.map { $0.shifted(by: offset) }, to: segments)
                if labelled != segments { try store.saveTranscript(labelled, id: id) }
                Log.write(.transcript, "\(id): \(Set(found.turns.map(\.speaker)).count) speakers found on the other side")
                // Keep each voice's embedding with the meeting, so naming a speaker later teaches Minutes the voice.
                var embeddings: [String: [Float]] = [:]
                for (speaker, key) in keys { if let e = found.voices[speaker] { embeddings[key] = e } }
                try store.saveSpeakerEmbeddings(embeddings, id: id)
                let recognized = recognizeVoices(embeddings, in: id)
                revision += 1
                if !quiet {
                    let voices = Set(labelled.filter { $0.speaker == .them }.map(\.voiceKey)).count
                    let named = recognized.isEmpty ? "" : " Recognised " + ListFormatter.localizedString(byJoining: recognized.sorted()) + "."
                    errorMessage = (voices > 1 ? "Found \(voices) speakers on the other side." : "Only one speaker found on the other side.") + named
                }
            } catch {
                if quiet {
                    Log.problem(.transcript, "telling the speakers apart", error)
                } else {
                    fail("Couldn't tell the speakers apart", error)
                }
            }
        }
    }

    /// Everything ⌘K can jump to: meetings, folders, and chats when Ask is on.
    var quickOpenItems: [QuickOpen.Item] {
        let day = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        var items = meetings.map { m -> QuickOpen.Item in
            let folder = folder(of: m)?.name
            return QuickOpen.Item(kind: .meeting, id: m.id, title: m.title,
                                  detail: [m.startedAt.formatted(day), folder].compactMap { $0 }.joined(separator: " · "),
                                  date: m.startedAt,
                                  keywords: [m.startedAt.formatted(day), m.startedAt.formatted(.dateTime.day().month(.wide)), folder]
                                      .compactMap { $0 }.joined(separator: " "))
        }
        items += folders.map { f in
            let n = meetings(in: .folder(f.id)).count
            let newest = meetings(in: .folder(f.id)).map(\.startedAt).max() ?? f.createdAt
            return QuickOpen.Item(kind: .folder, id: f.id, title: f.name,
                                  detail: n == 1 ? "Folder · 1 meeting" : "Folder · \(n) meetings", date: newest)
        }
        if claudeAccess {
            items += chat.chats.map { c in
                QuickOpen.Item(kind: .chat, id: c.id, title: c.title,
                               detail: c.context.map { "Chat about \($0.label)" } ?? "Chat", date: c.updatedAt,
                               keywords: c.context?.label ?? "")
            }
        }
        return items
    }

    /// Shows what ⌘K found.
    func open(_ item: QuickOpen.Item) {
        showingQuickOpen = false
        switch item.kind {
        case .meeting:
            showingAsk = false
            if let s = scope, !meetings(in: s).contains(where: { $0.id == item.id }) { scope = .all }
            if scope == nil { scope = .all }
            selection = item.id
        case .folder:
            showingAsk = false
            scope = .folder(item.id)
            selection = nil
        case .chat:
            guard claudeAccess else { return }
            showingAsk = true
            chat.selection = item.id
        }
    }

    /// Why this meeting can't get chapters, or nil when it can.
    func chaptersUnavailable(for m: Meeting) -> String? {
        if !claudeAccess { return "AI access is off in Settings → AI." }
        if isHiddenFromClaude(m) { return "This meeting is hidden from AI." }
        if m.endedAt == nil || recording?.meeting.id == m.id { return "Chapters can be made once the recording has stopped." }
        if (m.duration ?? 0) < ChapterPlanner.minimumLength { return "This meeting is too short for chapters." }
        return ChapterMaker.unavailableReason
    }

    /// Splits a meeting into chapters with Apple's on-device model, replacing any it had.
    func makeChapters(_ id: String) {
        guard makingChapters[id] == nil, let m = store.meeting(id: id), chaptersUnavailable(for: m) == nil else { return }
        makingChapters[id] = 0
        let store = store
        Task {
            defer { makingChapters[id] = nil }
            do {
                let segments = store.transcript(id: id)
                let chapters = try await ChapterMaker.chapters(for: segments, names: m.speakerNamer(for: segments)) { [weak self] done in
                    self?.makingChapters[id] = done
                }
                Log.write(.transcript, "\(id): \(chapters.count) chapters made")
                guard !chapters.isEmpty else {
                    errorMessage = "Couldn't find separate subjects in this meeting."
                    return
                }
                try store.saveChapters(chapters, id: id)
                revision += 1
            } catch {
                fail("Couldn't generate chapters", error)
            }
        }
    }

    /// Makes the transcript again from the saved audio, replacing the one there is.
    func transcribeFromAudio(_ id: String) {
        guard transcribing[id] == nil, recording?.meeting.id != id, let meeting = store.meeting(id: id) else { return }
        transcribing[id] = 0
        let store = store
        let prefs = RecordingPrefs.current()
        Task {
            defer { transcribing[id] = nil }
            let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: workspace) }
            do {
                try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let files = store.audioFiles(for: id)
                let locale = meeting.locale.map(Locale.init(identifier:)) ?? prefs.locale
                var result = try await Task.detached(priority: .userInitiated) {
                    try await AudioTranscription.run(meeting: meeting, files: files, workspace: workspace, locale: locale) { done in
                        Task { @MainActor [weak self] in if self?.transcribing[id] != nil { self?.transcribing[id] = done } }
                    }
                }.value
                Log.write(.transcript, "\(id): \(result.segments.count) lines transcribed from saved audio, \(result.repaired.count) files put back to normal speed")
                guard !result.segments.isEmpty else {
                    errorMessage = "No speech was found in the saved audio."
                    return
                }
                let vocabulary = prefs.vocabulary.adding(meeting.attendees)
                if !vocabulary.isEmpty {
                    for i in result.segments.indices {
                        result.segments[i].text = vocabulary.correct(result.segments[i].text, isWord: SpellCheck.checker(meeting.locale ?? prefs.locale.identifier))
                    }
                }
                for (speaker, url) in result.repaired { try store.replaceAudio(for: id, speaker: speaker, with: url) }
                try store.saveTranscript(result.segments, id: id)
                try store.saveEchoes(result.echoes, id: id)
                revision += 1
                if !result.repaired.isEmpty {
                    errorMessage = "The transcript is back. Some of the audio had been saved too fast, so it was put back to normal speed. The original file is kept in the meeting's folder."
                }
                if Prefs.separatesSpeakers, SpeakerSeparation.isAvailable, files[.them] != nil { findSpeakers(id, quiet: true) }
            } catch {
                fail("Couldn't transcribe the audio", error)
            }
        }
    }

    func removeChapters(_ id: String) {
        do { try store.saveChapters([], id: id); revision += 1 }
        catch { fail("Couldn't remove the chapters", error) }
    }

    /// Names voices Minutes has heard before (you named them in an earlier meeting). Speakers you've
    /// already named in this meeting keep their names. Returns the names it gave.
    @discardableResult
    private func recognizeVoices(_ embeddings: [String: [Float]], in id: String) -> [String] {
        guard Prefs.recognizesVoices, !embeddings.isEmpty, let m = store.meeting(id: id) else { return [] }
        let prints = store.voiceprints()
        guard !prints.isEmpty else { return [] }
        let open = embeddings.filter { m.speakerNames[$0.key] == nil }
        let taken = Set(m.speakerNames.values.map { $0.lowercased() })
        let names = VoiceMatch.names(for: open, from: prints.filter { !taken.contains($0.name.lowercased()) })
        guard !names.isEmpty else { return [] }
        do {
            try store.updateMeeting(id: id) { m in
                for (key, name) in names where m.speakerNames[key] == nil { m.speakerNames[key] = name }
            }
        } catch {
            fail("Couldn't save the recognised speakers", error)
            return []
        }
        reload()
        return Array(names.values)
    }

    /// Naming a speaker teaches Minutes that voice, when the meeting has its embedding.
    func learnVoice(_ key: String, name: String, meetingID: String) {
        guard Prefs.recognizesVoices, !name.isEmpty, let sample = store.speakerEmbeddings(id: meetingID)[key] else { return }
        do {
            try store.learnVoice(name, sample: sample)
            voiceprintsRevision += 1
        } catch {
            fail("Couldn't remember \(name)'s voice", error, logged: "Couldn't remember a voice")
        }
    }

    /// Bumps when voiceprints change, so Settings redraws its list.
    var voiceprintsRevision = 0

    // MARK: Editing

    /// Changes only what `change` touches, in the meeting as it is on disk right now.
    func update(_ id: String, _ change: (inout Meeting) -> Void) {
        do {
            try store.updateMeeting(id: id, change)
            reload()
        } catch {
            fail("Couldn't save the meeting", error)
        }
    }

    func setHidden(_ hidden: Bool, _ id: String) {
        do {
            try store.setHidden(hidden, id: id)
            reload()
        } catch {
            fail(hidden ? "The meeting isn't hidden from AI, because that couldn't be saved" : "The meeting is still hidden from AI", error,
                 logged: "Couldn't change hiding")
        }
    }

    func trash(_ id: String) {
        guard recording?.meeting.id != id else { return }
        do {
            notes.flush()
            try store.trash(id: id)
            notes.forget(id)
            if selection == id { selection = nil }
            reload()
        } catch {
            fail("Couldn't move the meeting to the Trash", error)
        }
    }

    func revealInFinder(_ id: String? = nil) {
        let url = id.flatMap { try? store.folder(for: $0) } ?? store.root
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Claude (MCP) setup

    var mcpExecutablePath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/minutes-mcp").path
    }

    var claudeCodeCommand: String {
        "claude mcp add --scope user minutes -- \"\(mcpExecutablePath)\""
    }

    var claudeDesktopSnippet: String {
        """
        "minutes": {
          "command": "\(mcpExecutablePath)"
        }
        """
    }

    static var claudeDesktopConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    /// Adds (or updates) the `minutes` entry under `mcpServers` in Claude Desktop's config, keeping everything
    /// else as it was, after saving a backup next to it.
    func addToClaudeDesktop() throws -> String {
        let url = Self.claudeDesktopConfigURL
        let fm = FileManager.default
        let existing = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        let updated = try ClaudeDesktopConfig.adding(command: mcpExecutablePath, to: existing)
        if existing != nil {
            let backup = url.deletingLastPathComponent().appendingPathComponent("claude_desktop_config.backup-before-minutes.json")
            if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: url, to: backup) }
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try updated.write(to: url, options: .atomic)
        return "Added. Quit and reopen Claude Desktop to use it."
    }
}

/// Calls back (debounced) when anything under a folder changes.
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let callback: () -> Void

    init(url: URL, callback: @escaping () -> Void) {
        self.callback = callback
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let handler: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue().callback()
        }
        stream = FSEventStreamCreate(nil, handler, &context, [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
