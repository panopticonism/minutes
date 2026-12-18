import AppKit
import AVFoundation
import MinutesAudio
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
    /// For a meeting in this language. Without a dictionary for it, every word counts as right, so none is
    /// taken for a misheard name.
    static func checker(_ localeID: String) -> (String) -> Bool {
        guard let language = language(for: localeID, available: NSSpellChecker.shared.availableLanguages) else { return { _ in true } }
        return { w in
            NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: language, wrap: false,
                                                inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }

    /// The dictionary to use: the language itself, or else any variant of it ("pt_BR" for Portuguese).
    nonisolated static func language(for localeID: String, available: [String]) -> String? {
        guard let code = Locale(identifier: localeID).language.languageCode?.identifier else { return nil }
        // Norwegian is "no" to the speech model and "nb" to the spell checker.
        return [code, code == "no" ? "nb" : code].first(where: available.contains) ?? available.first { $0.hasPrefix(code + "_") }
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

/// Sound for a recording from somewhere else than the microphone and the Mac.
protocol AudioInput: AnyObject {
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void)
    func stop()
}

/// What a recording is made with. Tests put in their own.
struct RecordingParts {
    /// Instead of the microphone and the Mac's audio.
    var inputs: [Speaker: any AudioInput]?
    /// Gets the speech model ready; returns the language it will use.
    var prepare: (Locale) async throws -> Locale
    var transcriber: (Speaker, Locale) -> any Transcriber

    static var real: RecordingParts {
        RecordingParts(inputs: SelfTest.playing, prepare: { try await LiveTranscriber.prepare(locale: $0) },
                       transcriber: { LiveTranscriber(speaker: $0, locale: $1) })
    }
}

/// One meeting being recorded: two audio sources, two live transcribers, the notes being typed.
/// Everything is saved as it goes, the audio too, so a crash loses at most a couple of seconds
/// (`AppModel.recoverInterrupted` finishes such a meeting the next time Minutes opens).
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
    /// Microphone lines left out because they repeated the speakers; kept so they can be put back.
    @ObservationIgnored private var echoes: [Segment] = []
    private(set) var volatile: [Speaker: String] = [:]
    private(set) var levels: [Speaker: Float] = [:]
    private(set) var phase: Phase = .preparing("Starting…")
    private(set) var elapsed: TimeInterval = 0
    private(set) var warnings: [String] = [] { didSet { if warnings != oldValue { saveWarnings() } } }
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
    var notes: String = "" { didSet { notesSaved = false; scheduleSave(notes: true) } }
    private(set) var notesSaved = true
    /// Saving doesn't work right now (a full disk); it's tried again and again.
    private(set) var savingFails = false
    /// The call this recording is of, when one was going on as it started.
    @ObservationIgnored var call: CallDetector.Call?

    @ObservationIgnored private let parts: RecordingParts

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
    /// Tells other copies of Minutes that this meeting isn't one that was cut off.
    @ObservationIgnored private var lock: FileLock?
    /// Stopping, which everyone who asks for it waits for.
    @ObservationIgnored private var stopping: Task<Void, Never>?
    /// Things going wrong right now, by what they concern.
    @ObservationIgnored private var ongoing: [String: Ongoing] = [:]
    /// What goes in meeting.json at the end, until it's saved.
    @ObservationIgnored private var ending: Ending?
    @ObservationIgnored private var transcribers: [Speaker: any Transcriber] = [:]
    @ObservationIgnored private var restarts: [Speaker: Task<Void, Never>] = [:]
    @ObservationIgnored private var failures: [Speaker: [Date]] = [:]

    /// A problem shown while it lasts, and what to say instead if it's still there when the recording stops.
    private struct Ongoing { var now: String; var afterwards: String }
    private struct Ending { var at: Date; var offsets: [String: TimeInterval]; var paused: TimeInterval }

    init(store: MeetingStore, meeting: Meeting, parts: RecordingParts = .real) {
        self.store = store
        self.parts = parts
        self.meeting = meeting
        lock = store.recordingLock(for: meeting.id)
    }

    /// Changes meeting.json as it is on disk and keeps the session's copy in step. Only the fields named
    /// change, so a title the AI set over MCP during the recording isn't overwritten by an older copy.
    private func updateMeeting(_ change: (inout Meeting) -> Void) {
        do { meeting = try store.updateMeeting(id: meeting.id, change) }
        catch { savingFailed(error) }
    }

    /// Keeps the warnings with the meeting, so what went wrong can still be read afterwards.
    private func saveWarnings() {
        if let m = try? store.updateMeeting(id: meeting.id, { $0.warnings = warnings }) { meeting = m }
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
        if parts.inputs == nil {
            _ = await AVAudioApplication.requestRecordPermission()
            _ = await SystemAudioPermission.request()
        }
        phase = .preparing("Loading the on-device speech model…")
        let locale = try await parts.prepare(prefs.locale)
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
        self.prefs = prefs
        self.locale = locale
        do {
            for speaker in Speaker.allCases {
                let transcriber = makeTranscriber(speaker, locale: locale)
                transcribers[speaker] = transcriber
                try await transcriber.start()
                let audioURL = prefs.keepAudio ? try store.liveAudioURL(for: meeting.id, speaker: speaker) : nil
                let pipeline = SourcePipeline(speaker: speaker, meetingStart: meeting.startedAt, transcriber: transcriber, audioURL: audioURL)
                pipeline.onLevel = { [weak self] level in
                    DispatchQueue.main.async { self?.heard(level, speaker) }
                }
                pipeline.onWriteProblem = { [weak self] error in
                    DispatchQueue.main.async { self?.audioFile(speaker, problem: error) }
                }
                pipelines[speaker] = pipeline
            }
        } catch {
            await abandon()
            throw error
        }
        await startCaptures(prefs)

        guard !activeSources.isEmpty else {
            await abandon()
            throw RecordingError.noSources
        }
        phase = .recording
        for (speaker, error) in failedEarly { transcriptionFailed(speaker, error) }
        updateSound()
        for speaker in Speaker.allCases { watches[speaker] = SideWatch(from: Date()) }
        if !warnings.isEmpty { onTrouble?(warnings[0]) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func startCaptures(_ prefs: RecordingPrefs) async {
        if let inputs = parts.inputs {
            for (speaker, input) in inputs {
                guard let pipeline = pipelines[speaker] else { continue }
                input.start { pipeline.ingest($0) }
                activeSources.insert(speaker)
            }
            return
        }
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
        var message: String?, logged: String?
        do {
            try start()
            activeSources.insert(speaker)
        } catch {
            activeSources.remove(speaker)
            levels[speaker] = nil
            message = "\(what): \(error.localizedDescription)"
            logged = "\(what): \(LogFile.describe(error))"
            troubles[speaker] = (message!, Date().addingTimeInterval(2))
        }
        logSetup(speaker, problem: message)
        guard old != message else { return }
        if let old { warnings.removeAll { $0 == old } }
        if let message { warn(message, logged: logged) }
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

    /// `logged` replaces words the log shouldn't have, such as the names macOS puts in its messages.
    private func warn(_ message: String, logged: String? = nil) {
        guard !warnings.contains(message) else { return }
        warnings.append(message)
        Log.write(.recording, "WARNING \(logged ?? message)")
    }

    /// Shows a problem for as long as it lasts, also over whatever the user is doing. Nil when it's over.
    private func setOngoing(_ key: String, _ problem: Ongoing?, logged: String? = nil) {
        let old = ongoing[key]
        guard old?.now != problem?.now else { return }
        ongoing[key] = problem
        if let old { warnings.removeAll { $0 == old.now } }
        if let problem {
            warn(problem.now, logged: logged)
            onTrouble?(problem.now)
        } else {
            if old != nil { Log.write(.recording, "over: \(key)") }
            calmDown()
        }
    }

    /// Takes the trouble card away once nothing is wrong any more.
    private func calmDown() {
        if stopped.isEmpty, ongoing.isEmpty { onTrouble?(nil) }
    }

    // MARK: Transcription that fails

    @ObservationIgnored private var locale = Locale(identifier: "en-US") { didSet { isWord = SpellCheck.checker(locale.identifier) } }
    @ObservationIgnored private var isWord: ((String) -> Bool)?

    private func makeTranscriber(_ speaker: Speaker, locale: Locale) -> any Transcriber {
        let transcriber = parts.transcriber(speaker, locale)
        transcriber.onVolatile = { [weak self, weak transcriber] text in
            DispatchQueue.main.async { if let self, self.transcribers[speaker] === transcriber { self.volatile[speaker] = text } }
        }
        transcriber.onFinal = { [weak self] segment in
            DispatchQueue.main.async { self?.add(segment) }
        }
        transcriber.onSettled = { [weak self] time in
            DispatchQueue.main.async { self?.pipelines[speaker]?.settled(until: time) }
        }
        transcriber.onError = { [weak self, weak transcriber] error in
            DispatchQueue.main.async {
                guard let self, let transcriber, self.transcribers[speaker] === transcriber else { return }
                self.transcriptionFailed(speaker, error)
            }
        }
        return transcriber
    }

    /// Sets up another transcriber, which gets the audio that wasn't text yet, so usually nothing is lost and
    /// the user needn't hear about it. They do when it can't be done at once.
    private func transcriptionFailed(_ speaker: Speaker, _ error: Error) {
        Log.problem(.transcript, "transcribing the \(speaker == .me ? "microphone" : "Mac audio")", error)
        volatile[speaker] = nil
        if case .preparing = phase { failedEarly[speaker] = error }
        guard phase == .recording, restarts[speaker] == nil else { return }
        pipelines[speaker]?.disconnectTranscriber()
        failures[speaker, default: []].removeAll { Date().timeIntervalSince($0) > 60 }
        failures[speaker, default: []].append(Date())
        restarts[speaker] = Task { [weak self] in
            while !Task.isCancelled, let self, self.phase == .recording {
                let count = self.failures[speaker]?.count ?? 1
                if count > 1 {
                    self.setOngoing("transcription-\(speaker.rawValue)", self.notTranscribed(speaker))
                    try? await Task.sleep(for: .seconds(min(30, count * 2)))
                    guard !Task.isCancelled, self.phase == .recording else { break }
                }
                let next = self.makeTranscriber(speaker, locale: self.locale)
                do {
                    try await next.start()
                    guard !Task.isCancelled, self.phase == .recording else { await next.cancel(); break }
                    self.restarts[speaker] = nil
                    self.transcribers[speaker] = next
                    self.pipelines[speaker]?.connect(next, replay: count <= 2)
                    Log.write(.transcript, "transcribing the \(speaker == .me ? "microphone" : "Mac audio") again")
                    self.setOngoing("transcription-\(speaker.rawValue)", nil)
                    return
                } catch {
                    Log.problem(.transcript, "starting the transcription again", error)
                    self.failures[speaker, default: []].append(Date())
                }
            }
        }
    }

    /// Sides whose transcriber failed before the recording had started.
    @ObservationIgnored private var failedEarly: [Speaker: Error] = [:]

    private func notTranscribed(_ speaker: Speaker) -> Ongoing {
        let kept = prefs?.keepAudio == true
        return Ongoing(now: "\(Self.side(speaker)) isn't being transcribed right now. Minutes keeps trying." + (kept ? " The audio is still being saved." : ""),
                       afterwards: "The end of the transcript is missing for \(Self.side(speaker, inSentence: true))." + (kept ? Self.fillIn : ""))
    }

    private static let fillIn = " Transcribe from Audio, in the meeting's ⋯ menu, makes it complete."

    /// For the self-test: as if the speech model had given up on this side.
    func breakTranscription(_ speaker: Speaker) {
        transcriptionFailed(speaker, TranscriptionError.interrupted)
    }

    // MARK: Saving that fails

    private func audioFile(_ speaker: Speaker, problem error: Error?) {
        let key = "audio-\(speaker.rawValue)"
        let side = Self.side(speaker, inSentence: true)
        guard let error else { return setOngoing(key, nil) } // nothing was lost
        setOngoing(key, Ongoing(now: "The audio from \(side) can't be saved right now: \(error.localizedDescription) Minutes keeps trying.",
                                afterwards: "The end of the audio from \(side) couldn't be saved."),
                   logged: "can't save the audio from \(side): \(LogFile.describe(error))")
    }

    private func savingFailed(_ error: Error) {
        savingFails = true
        transcriptDirty = true // so that it's tried again, which also tells when saving works again
        setOngoing("saving", Ongoing(now: "The transcript and notes can't be saved right now: \(error.localizedDescription) Minutes keeps trying.",
                                     afterwards: "The transcript and notes couldn't be saved."),
                   logged: "can't save the meeting: \(LogFile.describe(error))")
    }

    /// Follows the user to another microphone or output (headphones plugged in, a Bluetooth headset chosen):
    /// a side whose device changed or stopped is set up again on the current one.
    private func followDevices() {
        guard phase == .recording, !isPaused, parts.inputs == nil, let prefs else { return }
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
        let now = Date()
        isPaused = true
        pausedAt = now
        mic?.stop()
        mic = nil
        system?.stop()
        system = nil
        for input in (parts.inputs ?? [:]).values { input.stop() }
        closeStopMessages(until: Self.clock(Date()))
        for pipeline in pipelines.values { pipeline.pause(at: now) }
        levels = [:]
        soundStep = 0
    }

    func resume() async {
        guard phase == .recording, isPaused, let prefs else { return }
        let now = Date()
        if let pausedAt { pausedTotal += now.timeIntervalSince(pausedAt) }
        pausedAt = nil
        isPaused = false
        for pipeline in pipelines.values { pipeline.resume(at: now) }
        updateMeeting { $0.pausedFor = pausedTotal } // in case the recording is cut off
        Log.write(.recording, "resumed")
        for speaker in Speaker.allCases { watches[speaker]?.reset(Date()) }
        await startCaptures(prefs)
    }

    func togglePause() async {
        if isPaused { await resume() } else { pause() }
    }

    /// Stops and saves. Can be asked for more than once (the button, the call ending, quitting): each returns
    /// only when everything is done.
    func stop() async {
        if stopping == nil {
            guard phase == .recording else { return }
            stopping = Task { await finishUp() }
        }
        await stopping?.value
    }

    /// Saves first what's there already, since the last words can take a while and the Mac may not wait.
    private func finishUp() async {
        if let pausedAt { pausedTotal += Date().timeIntervalSince(pausedAt) }
        pausedAt = nil
        isPaused = false
        phase = .finishing
        timer?.invalidate()
        mic?.stop()
        system?.stop()
        for input in (parts.inputs ?? [:]).values { input.stop() }
        for restart in restarts.values { restart.cancel() }
        closeStopMessages(until: "the end")
        for pipeline in pipelines.values { await pipeline.closeAudio() }
        ending = Ending(at: Date(), offsets: offsets, paused: pausedTotal)
        saveEverything()

        // Then the last words of both sides, and the audio files, at the same time.
        async let me = finishTranscript(.me)
        async let them = finishTranscript(.them)
        async let audio: Void = finishAudio()
        _ = await (me, them, audio)
        volatile = [:]
        closeOngoing()
        saveEverything()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        logEnd()
        lock = nil
        store.removeRecordingLock(for: meeting.id)
        phase = .done
    }

    private func finishTranscript(_ speaker: Speaker) async {
        guard let transcriber = transcribers[speaker] else { return }
        let key = "transcription-\(speaker.rawValue)"
        let running = restarts[speaker] == nil
        let complete = await transcriber.finish()
        if ongoing[key] == nil, !complete || !running {
            warn(notTranscribed(speaker).afterwards)
        }
        if let lost = pipelines[speaker]?.untranscribed, lost > 1 {
            warn("About \(Int(lost.rounded())) seconds of \(Self.side(speaker, inSentence: true)) weren't transcribed." + (prefs?.keepAudio == true ? Self.fillIn : ""))
        }
    }

    /// Puts each side's audio in its final format. What can't be is left for the next time Minutes opens.
    private func finishAudio() async {
        for (speaker, stream) in store.liveAudioFiles(for: meeting.id) {
            do { try await LiveAudio.finish(stream, as: store.audioURL(for: meeting.id, speaker: speaker)) }
            catch {
                warn("The audio from \(Self.side(speaker, inSentence: true)) is saved but can't be played yet. Minutes tries again the next time it opens.",
                     logged: "finishing an audio file: \(LogFile.describe(error))")
            }
        }
    }

    /// Each side's audio file starts when its first sound arrived, after the speech model loaded; playback
    /// and speaker separation line the files up with the transcript by these.
    private var offsets: [String: TimeInterval] {
        guard prefs?.keepAudio == true else { return [:] }
        var found: [String: TimeInterval] = [:]
        for (speaker, pipeline) in pipelines { found[speaker.rawValue] = pipeline.offset }
        return found
    }

    /// Whether anything still has to be written to disk after the recording stopped.
    private(set) var isUnsaved = false

    /// Writes the notes, the transcript and, once stopped, how the recording ended.
    func saveEverything() {
        pendingSave?.cancel()
        pendingSave = nil
        saveNow(notes: true, transcript: true)
        if let ending, !notesDirty, !transcriptDirty {
            do {
                meeting = try store.updateMeeting(id: meeting.id) {
                    $0.endedAt = ending.at
                    $0.audioOffsets = ending.offsets
                    $0.pausedFor = ending.paused
                    $0.warnings = warnings
                }
                isUnsaved = false
                return
            } catch { savingFailed(error) }
        }
        isUnsaved = ending != nil
    }

    /// The recording is over: what's still wrong is told as what came of it.
    private func closeOngoing() {
        for (key, problem) in ongoing where key != "saving" {
            if let i = warnings.firstIndex(of: problem.now) { warnings[i] = problem.afterwards }
            ongoing[key] = nil
        }
        calmDown()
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
        for pipeline in pipelines.values { await pipeline.closeAudio() }
        for transcriber in transcribers.values { _ = await withDeadline(.seconds(3)) { await transcriber.cancel() } }
        lock = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func tick() {
        followDevices()
        let pausedNow = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
        elapsed = Date().timeIntervalSince(meeting.startedAt) - pausedTotal - pausedNow
        checkSound()
        updateSound()
        // Known from the first sound on, and needed if the recording is cut off.
        if meeting.audioOffsets.count < Speaker.allCases.count {
            let known = offsets
            if known.count > meeting.audioOffsets.count { updateMeeting { $0.audioOffsets = known } }
        }
        if notesDirty || transcriptDirty { scheduleSave() } // the last attempt failed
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
                calmDown()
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
        stopMessages = [:]
        guard !stopped.isEmpty else { return }
        stopped = []
        calmDown()
    }

    private static func side(_ speaker: Speaker, inSentence: Bool = false) -> String {
        (inSentence ? "your " : "Your ") + (speaker == .me ? "microphone" : "Mac's audio")
    }
    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .standard) }

    private func add(_ segment: Segment) {
        var segment = segment
        if let vocabulary = prefs?.vocabulary.adding(meeting.attendees), !vocabulary.isEmpty {
            segment.text = vocabulary.correct(segment.text, isWord: isWord ?? SpellCheck.checker(locale.identifier))
        }
        guard phase != .done else { return } // too late: the user may be editing the transcript by now
        TranscriptMerge.insert(segment, into: &segments, echoes: &echoes)
        scheduleSave(transcript: true)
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
        notesDirty = notesDirty || notes
        transcriptDirty = transcriptDirty || transcript
        do {
            if notes {
                try store.saveNotes(self.notes, id: meeting.id)
                notesDirty = false
                notesSaved = true
            }
            if transcript {
                try store.saveTranscript(segments, id: meeting.id)
                try store.saveEchoes(echoes, id: meeting.id)
                transcriptDirty = false
            }
            savingFails = false
            setOngoing("saving", nil)
        } catch { savingFailed(error) }
    }
}

enum RecordingError: LoggableError {
    case noSources

    var errorDescription: String? {
        "Couldn't record from the microphone or the computer's audio. Check Minutes' permissions in System Settings → Privacy & Security."
    }
}
