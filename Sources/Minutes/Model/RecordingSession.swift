import AppKit
import AVFoundation
import MinutesCore
import Observation

struct RecordingPrefs {
    var locale: Locale
    var echoCancellation: Bool
    var keepAudio: Bool
    var vocabulary: Vocabulary

    static func current() -> RecordingPrefs {
        let d = UserDefaults.standard
        let id = d.string(forKey: Prefs.localeID) ?? ""
        return RecordingPrefs(locale: id.isEmpty ? Prefs.defaultLocale : Locale(identifier: id),
                              echoCancellation: d.bool(forKey: Prefs.echoCancellation),
                              keepAudio: d.object(forKey: Prefs.keepAudio) as? Bool ?? true,
                              vocabulary: Vocabulary(parsing: d.string(forKey: Prefs.vocabulary) ?? ""))
    }
}

/// Whether a word is spelled right, per the Mac's dictionary (including words the user taught it).
@MainActor
enum SpellCheck {
    static func isWord(_ w: String) -> Bool {
        let range = NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: "en", wrap: false,
                                                        inSpellDocumentWithTag: 0, wordCount: nil)
        return range.location == NSNotFound
    }
}

enum Prefs {
    static let localeID = "localeID"
    static let echoCancellation = "echoCancellation"
    static let keepAudio = "keepAudio"
    /// Words and names to fix after transcription, one per line (see `Vocabulary`).
    static let vocabulary = "vocabulary"
    /// Name recordings after the calendar event they happen during (off until turned on).
    static let useCalendar = "useCalendar"
    /// After a meeting, tell apart the people on the other side (on by default; needs kept audio).
    static let separateSpeakers = "separateSpeakers"
    static var separatesSpeakers: Bool { UserDefaults.standard.object(forKey: separateSpeakers) as? Bool ?? true }
    static let recognizeVoices = "recognizeVoices"
    static var recognizesVoices: Bool { UserDefaults.standard.object(forKey: recognizeVoices) as? Bool ?? true }
    /// "dark" (default), "light" or "system".
    static let appearance = "appearance"
    /// The user asked for English meetings; use their regional English if the Mac is set to one.
    static var defaultLocale: Locale {
        let current = Locale.current
        return current.language.languageCode == "en" ? current : Locale(identifier: "en-US")
    }
}

/// One meeting being recorded: two audio sources, two live transcribers, the notes being typed.
/// Everything is saved as it goes, so a crash loses at most a couple of seconds.
@MainActor @Observable
final class RecordingSession {
    enum Phase: Equatable {
        case preparing(String)
        case recording
        case finishing
        case done
    }

    private(set) var meeting: Meeting
    private(set) var segments: [Segment] = []
    private(set) var volatile: [Speaker: String] = [:]
    private(set) var levels: [Speaker: Float] = [:]
    private(set) var phase: Phase = .preparing("Starting…")
    private(set) var elapsed: TimeInterval = 0
    private(set) var warnings: [String] = [] { didSet { if warnings != oldValue { saveWarnings(); logWarnings(since: oldValue) } } }
    /// Sides no audio is coming from right now, though they should be recording.
    private(set) var stopped: Set<Speaker> = []
    /// What each side is picking up, for the menu bar. Changes far less often than `levels`.
    private(set) var sound: [Speaker: SoundState] = [:]
    /// The louder side's level in `SoundIcon.steps`, for the menu bar's moving bars.
    private(set) var soundStep = 0
    /// Sides macOS doesn't let Minutes hear. The Mac's audio still "arrives" then, but as silence.
    @ObservationIgnored private var denied: Set<Speaker> = []
    @ObservationIgnored private var heardAt: [Speaker: Date] = [:]
    @ObservationIgnored private var lastStep = Date.distantPast
    /// A side stopped (a message to show over whatever the user is doing), or all sides are back (nil).
    @ObservationIgnored var onTrouble: ((String?) -> Void)?
    private(set) var activeSources: Set<Speaker> = []
    /// Paused: the microphone and computer audio are switched off (not just ignored) until resumed.
    private(set) var isPaused = false
    var notes: String = "" { didSet { scheduleSave(notes: true) } }
    /// The call this recording is of, when one was going on as it started.
    @ObservationIgnored var call: CallDetector.Call?

    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private var mic: MicCapture?
    @ObservationIgnored private var system: SystemAudioCapture?
    @ObservationIgnored private var pipelines: [Speaker: SourcePipeline] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var notesDirty = false
    @ObservationIgnored private var transcriptDirty = false
    @ObservationIgnored private var watches: [Speaker: SideWatch] = [:]
    @ObservationIgnored private var stopMessages: [Speaker: String] = [:]
    /// Echo cancellation left this Mac's microphone silent, so it's off for the rest of the recording.
    @ObservationIgnored private var skipEchoCancellation = false
    @ObservationIgnored private var prefs: RecordingPrefs?
    /// A side that couldn't be (re)started after a device change: what the user was told, and when to try again.
    @ObservationIgnored private var troubles: [Speaker: (message: String, retry: Date)] = [:]
    @ObservationIgnored private var micAllowed = false
    @ObservationIgnored private var micRestarts: [Date] = []
    /// How often each side was set up, so one that keeps failing doesn't fill the log.
    @ObservationIgnored private var setups: [Speaker: Int] = [:]
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var pausedTotal: TimeInterval = 0

    init(store: MeetingStore, meeting: Meeting) {
        self.store = store
        self.meeting = meeting
    }

    /// Changes meeting.json as it is on disk and keeps the session's copy in step. Only the fields named
    /// change, so a title the AI set over MCP during the recording isn't overwritten by an older copy.
    private func updateMeeting(_ change: (inout Meeting) -> Void) {
        do { meeting = try store.updateMeeting(id: meeting.id, change) }
        catch { warnings.append("Saving failed: \(error.localizedDescription)") }
    }

    /// Keeps the warnings with the meeting, so what went wrong can still be read afterwards.
    private func saveWarnings() {
        if let m = try? store.updateMeeting(id: meeting.id, { $0.warnings = warnings }) { meeting = m }
    }

    private func logWarnings(since old: [String]) {
        for w in warnings where !old.contains(w) { Log.write(.recording, "WARNING \(w)") }
    }

    /// Picks up changes made elsewhere (the AI renamed the meeting, or it was filed in a folder).
    func refresh() {
        if let m = store.meeting(id: meeting.id) { meeting = m }
    }

    /// Files the live meeting in another folder.
    func setFolder(_ folderID: String?) {
        updateMeeting { $0.folderID = folderID }
    }

    /// Takes the title and invited people from the calendar event this meeting is part of.
    func apply(_ event: CalendarLink.Event) {
        updateMeeting {
            $0.title = event.title
            $0.attendees = event.attendees
            $0.calendarEventID = event.id
        }
    }

    func rename(_ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        updateMeeting { $0.title = t }
    }

    func start(prefs: RecordingPrefs) async throws {
        // Ask for access first: macOS waits for the user's answer, which mustn't count as meeting time.
        phase = .preparing("Checking access…")
        _ = await AVAudioApplication.requestRecordPermission()
        _ = await SystemAudioPermission.request()
        phase = .preparing("Loading the on-device speech model…")
        let locale = try await LiveTranscriber.prepare(locale: prefs.locale)
        // The meeting's clock starts now, just before audio does, so its length and timestamps leave out
        // permission prompts and model loading.
        meeting = try store.updateMeeting(id: meeting.id) {
            $0.locale = locale.identifier(.bcp47)
            $0.startedAt = Date()
        }

        Log.write(.recording, "started \(meeting.id), transcribing in \(locale.identifier)")
        phase = .preparing("Starting audio…")
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Recording a meeting")
        for speaker in Speaker.allCases {
            let transcriber = LiveTranscriber(speaker: speaker, locale: locale)
            transcriber.onVolatile = { [weak self] text in
                DispatchQueue.main.async { self?.volatile[speaker] = text }
            }
            transcriber.onFinal = { [weak self] segment in
                DispatchQueue.main.async { self?.add(segment) }
            }
            transcriber.onError = { [weak self] error in
                DispatchQueue.main.async { self?.warnings.append("Transcription (\(speaker.label)): \(error.localizedDescription)") }
            }
            try await transcriber.start()
            let audioURL = prefs.keepAudio ? try? store.audioURL(for: meeting.id, speaker: speaker) : nil
            let pipeline = SourcePipeline(speaker: speaker, meetingStart: meeting.startedAt, transcriber: transcriber, audioURL: audioURL)
            pipeline.onLevel = { [weak self] level in
                DispatchQueue.main.async { self?.heard(level, speaker) }
            }
            pipelines[speaker] = pipeline
        }

        self.prefs = prefs
        await startCaptures(prefs)

        guard !activeSources.isEmpty else {
            await abandon()
            throw RecordingError.noSources
        }
        phase = .recording
        updateSound()
        for speaker in Speaker.allCases { watches[speaker] = SideWatch(from: Date()) }
        if !warnings.isEmpty { onTrouble?(warnings[0]) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func startCaptures(_ prefs: RecordingPrefs) async {
        let mayHearMic = await AVAudioApplication.requestRecordPermission()
        let mayHearMac = await SystemAudioPermission.request()
        // Paused or stopped again while macOS was asked: leave everything off.
        guard !isPaused, phase != .finishing, phase != .done else { return }
        Log.write(.audio, "allowed to hear: microphone \(mayHearMic ? "yes" : "no"), Mac audio \(mayHearMac ? "yes" : "no")")
        activeSources = []
        denied = []
        micAllowed = mayHearMic
        if micAllowed {
            startMic(prefs)
        } else {
            denied.insert(.me)
            warn("Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone.")
        }
        // Without permission the capture "works" but is silent, so check first and say so plainly.
        if mayHearMac == false {
            denied.insert(.them)
            warn(SystemAudioPermission.deniedMessage)
        }
        startSystem()
    }

    private func startMic(_ prefs: RecordingPrefs) {
        mic?.stop() // never two at once: the sound would be recorded twice
        mic = nil
        let capture = MicCapture()
        let pipeline = pipelines[.me]!
        started(.me, what: "Microphone") {
            try capture.start(echoCancellation: prefs.echoCancellation && !skipEchoCancellation) { pipeline.ingest($0) }
            mic = capture
        }
    }

    private func startSystem() {
        system?.stop()
        system = nil
        let capture = SystemAudioCapture()
        let pipeline = pipelines[.them]!
        started(.them, what: "Computer audio") {
            try capture.start { pipeline.ingest($0) }
            system = capture
        }
    }

    /// Runs `start`, showing a warning while it fails and taking it away once it works.
    private func started(_ speaker: Speaker, what: String, _ start: () throws -> Void) {
        let old = troubles.removeValue(forKey: speaker)?.message
        var message: String?
        do {
            try start()
            activeSources.insert(speaker)
        } catch {
            activeSources.remove(speaker)
            levels[speaker] = nil
            message = "\(what): \(error.localizedDescription)"
            troubles[speaker] = (message!, Date().addingTimeInterval(2))
        }
        logSetup(speaker, problem: message)
        guard old != message else { return }
        if let old { warnings.removeAll { $0 == old } }
        if let message { warn(message) }
    }

    private func logSetup(_ speaker: Speaker, because reason: String? = nil, problem: String? = nil) {
        if reason == nil { setups[speaker, default: 0] += 1 }
        let n = setups[speaker] ?? 0
        guard n <= 5 || n.isMultiple(of: 50) else { return }
        let side = speaker == .me ? "microphone" : "Mac audio"
        if let reason {
            Log.write(.audio, "\(side): \(reason), setting it up again")
        } else {
            let device = AudioDevices.describe(speaker == .me ? AudioDevices.defaultInput : AudioDevices.defaultOutput)
            Log.write(.audio, "\(side) \(problem == nil ? "on" : "FAILED on") \(device) (setup \(n))")
        }
    }

    private func warn(_ message: String) {
        if !warnings.contains(message) { warnings.append(message) }
    }

    /// Follows the user to another microphone or output (headphones plugged in, a Bluetooth headset chosen):
    /// a side whose device changed or stopped is set up again on the current one.
    private func followDevices() {
        guard phase == .recording, !isPaused, let prefs else { return }
        func due(_ speaker: Speaker) -> Bool { troubles[speaker].map { $0.retry <= Date() } ?? true }
        // Turning a headset's microphone on can itself stop the capture; if that repeats, leave it longer to settle.
        micRestarts.removeAll { Date().timeIntervalSince($0) > 20 }
        let settled = micRestarts.last.map { Date().timeIntervalSince($0) >= Double(micRestarts.count - 1) } ?? true
        if micAllowed, due(.me), settled, let reason = mic == nil ? "not running" : mic?.staleReason {
            logSetup(.me, because: reason)
            micRestarts.append(Date())
            if let mic, mic.echoCancellationActive, !mic.hasHeard { skipEchoCancellation = true }
            mic?.stop()
            mic = nil
            pipelines[.me]?.interrupt()
            startMic(prefs)
        }
        // After the microphone: turning on a headset's microphone can change its output too.
        if due(.them), let reason = system == nil ? "not running" : system?.staleReason {
            logSetup(.them, because: reason)
            system?.stop()
            system = nil
            pipelines[.them]?.interrupt()
            startSystem()
        }
    }

    /// For the self-test: sets both sides up again as a device change would.
    func restartCaptures() {
        mic?.stop()
        mic = nil
        system?.stop()
        system = nil
        troubles = [:]
        followDevices()
    }

    /// Switches both sources off. The paused stretch is left out of the transcript, the audio and the timer.
    func pause() {
        guard phase == .recording, !isPaused else { return }
        Log.write(.recording, "paused")
        isPaused = true
        pausedAt = Date()
        mic?.stop()
        mic = nil
        system?.stop()
        system = nil
        closeStopMessages(until: Self.clock(Date()))
        for pipeline in pipelines.values { pipeline.pause() }
        levels = [:]
        soundStep = 0
    }

    func resume() async {
        guard phase == .recording, isPaused, let prefs else { return }
        if let pausedAt { pausedTotal += Date().timeIntervalSince(pausedAt) }
        pausedAt = nil
        isPaused = false
        Log.write(.recording, "resumed")
        for speaker in Speaker.allCases { watches[speaker]?.reset(Date()) }
        await startCaptures(prefs)
    }

    func togglePause() async {
        if isPaused { await resume() } else { pause() }
    }

    func stop() async {
        guard phase == .recording else { return }
        if let pausedAt { pausedTotal += Date().timeIntervalSince(pausedAt) }
        pausedAt = nil
        isPaused = false
        phase = .finishing
        timer?.invalidate()
        mic?.stop()
        system?.stop()
        closeStopMessages(until: "the end")
        for pipeline in pipelines.values { await pipeline.finish() }
        volatile = [:]
        pendingSave?.cancel()
        saveNow(notes: true, transcript: true)
        // Each side's audio file starts when its first sound arrived, after the speech model loaded;
        // playback and speaker separation line the files up with the transcript by these.
        var offsets: [String: TimeInterval] = [:]
        if prefs?.keepAudio == true {
            for (speaker, pipeline) in pipelines where pipeline.hasReceivedAudio {
                offsets[speaker.rawValue] = pipeline.transcriber.timeOffset
            }
        }
        updateMeeting {
            $0.endedAt = Date()
            $0.audioOffsets = offsets
            $0.pausedFor = pausedTotal
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        logEnd()
        phase = .done
    }

    private func logEnd() {
        let sides = Speaker.allCases.map { speaker in
            let lines = segments.filter { $0.speaker == speaker }.count
            return "\(speaker == .me ? "microphone" : "Mac audio") \(Int(pipelines[speaker]?.secondsOfAudio ?? 0)) s of audio and \(lines) lines"
        }
        Log.write(.recording, "stopped \(meeting.id) after \(Int(meeting.duration ?? 0)) s (paused \(Int(pausedTotal)) s): \(sides.joined(separator: ", "))")
    }

    private func abandon() async {
        mic?.stop()
        system?.stop()
        for pipeline in pipelines.values { await pipeline.transcriber.cancel() }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func tick() {
        followDevices()
        let pausedNow = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
        elapsed = Date().timeIntervalSince(meeting.startedAt) - pausedTotal - pausedNow
        checkSound()
        updateSound()
    }

    private func heard(_ level: Float, _ speaker: Speaker) {
        guard phase == .recording, !isPaused else { return }
        levels[speaker] = level
        if SoundLevel.isSound(level) { heardAt[speaker] = Date() }
        // Ten times a second at most, up at once and down a step at a time, so the bars don't flicker.
        guard Date().timeIntervalSince(lastStep) > 0.1 else { return }
        lastStep = Date()
        let now = SoundLevel.step(levels.values.max() ?? 0, of: SoundIcon.steps)
        let next = now >= soundStep ? now : soundStep - 1
        if next != soundStep { soundStep = next }
    }

    private func updateSound() {
        guard !isPaused else { return }
        var states: [Speaker: SoundState] = [:]
        for speaker in Speaker.allCases {
            // A meter left at its last level would look like sound.
            if let last = pipelines[speaker]?.lastAudio, Date().timeIntervalSince(last) > 1, levels[speaker] != 0 { levels[speaker] = 0 }
            let recent = heardAt[speaker].map { Date().timeIntervalSince($0) < 3 } ?? false
            states[speaker] = denied.contains(speaker) || stopped.contains(speaker) ? .missing : recent ? .hearing : .quiet
        }
        if states != sound { sound = states }
        if soundStep > 0, !levels.values.contains(where: SoundLevel.isSound) { soundStep = 0 }
    }

    /// Notices a side that went silent for good, says so, and notes afterwards what was missed.
    private func checkSound() {
        guard phase == .recording, !isPaused else { return }
        for speaker in Speaker.allCases where speaker == .them || micAllowed {
            guard let change = watches[speaker]?.observe(lastAudio: pipelines[speaker]?.lastAudio, now: Date()) else { continue }
            let side = Self.side(speaker)
            let old = stopMessages.removeValue(forKey: speaker)
            warnings.removeAll { $0 == old }
            switch change {
            case .stopped(let since):
                let never = pipelines[speaker]?.hasReceivedAudio == false
                let message = "\(side) \(never ? "isn't being recorded" : "stopped recording at \(Self.clock(since))"). Minutes keeps trying. Check the \(speaker == .me ? "input" : "output") in Sound settings."
                stopMessages[speaker] = message
                stopped.insert(speaker)
                warn(message)
                onTrouble?(message)
            case .recovered(let from, let to):
                stopped.remove(speaker)
                warn("\(side) wasn't recorded from \(Self.clock(from)) to \(Self.clock(to)).")
                if stopped.isEmpty { onTrouble?(nil) }
            }
        }
    }

    /// Recording ends or pauses with a side still missing: say what was missed instead of "keeps trying".
    private func closeStopMessages(until end: String) {
        for (speaker, message) in stopMessages {
            guard let i = warnings.firstIndex(of: message) else { continue }
            let missed = pipelines[speaker]?.lastAudio.map { "from \(Self.clock($0)) to \(end)" } ?? (end == "the end" ? "at all" : "until \(end)")
            warnings[i] = "\(Self.side(speaker)) wasn't recorded \(missed)."
        }
        if !stopped.isEmpty { onTrouble?(nil) }
        stopMessages = [:]
        stopped = []
    }

    private static func side(_ speaker: Speaker) -> String { speaker == .me ? "Your microphone" : "Your Mac's audio" }
    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .standard) }

    private func add(_ segment: Segment) {
        var segment = segment
        if let vocabulary = prefs?.vocabulary.adding(meeting.attendees), !vocabulary.isEmpty {
            segment.text = vocabulary.correct(segment.text, isWord: SpellCheck.isWord)
        }
        if TranscriptMerge.insert(segment, into: &segments) { scheduleSave(transcript: true) }
    }

    private func scheduleSave(notes: Bool = false, transcript: Bool = false) {
        notesDirty = notesDirty || notes
        transcriptDirty = transcriptDirty || transcript
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            self.pendingSave = nil
            self.saveNow(notes: self.notesDirty, transcript: self.transcriptDirty)
        }
    }

    private func saveNow(notes: Bool, transcript: Bool) {
        do {
            if notes { try store.saveNotes(self.notes, id: meeting.id) }
            if transcript { try store.saveTranscript(segments, id: meeting.id) }
            notesDirty = false
            transcriptDirty = false
        } catch {
            warnings.append("Saving failed: \(error.localizedDescription)")
        }
    }
}

enum RecordingError: LocalizedError {
    case noSources

    var errorDescription: String? {
        "Couldn't record from the microphone or the computer's audio. Check Minutes' permissions in System Settings → Privacy & Security."
    }
}
