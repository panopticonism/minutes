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
    private(set) var warnings: [String] = []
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
    @ObservationIgnored private var warnedNoMic = false
    @ObservationIgnored private var prefs: RecordingPrefs?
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
                DispatchQueue.main.async { self?.levels[speaker] = level }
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
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func startCaptures(_ prefs: RecordingPrefs) async {
        activeSources = []
        if await AVAudioApplication.requestRecordPermission() {
            do {
                let capture = MicCapture()
                let pipeline = pipelines[.me]!
                try capture.start(echoCancellation: prefs.echoCancellation) { pipeline.ingest($0) }
                mic = capture
                activeSources.insert(.me)
            } catch {
                warnings.append("Microphone: \(error.localizedDescription)")
            }
        } else {
            warnings.append("Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone.")
        }

        // Without permission the capture "works" but is silent, so check first and say so plainly.
        if await SystemAudioPermission.request() == false {
            warnings.append(SystemAudioPermission.deniedMessage)
        }
        do {
            let capture = SystemAudioCapture()
            let pipeline = pipelines[.them]!
            try capture.start { pipeline.ingest($0) }
            system = capture
            activeSources.insert(.them)
        } catch {
            warnings.append("Computer audio: \(error.localizedDescription)")
        }
    }

    /// Switches both sources off. The paused stretch is left out of the transcript, the audio and the timer.
    func pause() {
        guard phase == .recording, !isPaused else { return }
        isPaused = true
        pausedAt = Date()
        mic?.stop()
        mic = nil
        system?.stop()
        system = nil
        levels = [:]
    }

    func resume() async {
        guard phase == .recording, isPaused, let prefs else { return }
        if let pausedAt { pausedTotal += Date().timeIntervalSince(pausedAt) }
        pausedAt = nil
        isPaused = false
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
        phase = .done
    }

    private func abandon() async {
        mic?.stop()
        system?.stop()
        for pipeline in pipelines.values { await pipeline.transcriber.cancel() }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func tick() {
        let pausedNow = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
        elapsed = Date().timeIntervalSince(meeting.startedAt) - pausedTotal - pausedNow
        if !warnedNoMic, activeSources.contains(.me), elapsed > 8, pipelines[.me]?.hasReceivedAudio == false {
            warnedNoMic = true
            warnings.append("No sound is coming from the microphone. Check System Settings → Privacy & Security → Microphone, or pick another input in Sound settings.")
        }
    }

    private func add(_ segment: Segment) {
        var segment = segment
        if let vocabulary = prefs?.vocabulary.adding(meeting.attendees), !vocabulary.isEmpty {
            segment.text = vocabulary.correct(segment.text, isWord: SpellCheck.isWord)
        }
        // Drop the mic's copy of what the speakers played (see EchoFilter). Either side can finalize first.
        let near = segments.filter { abs($0.start - segment.start) < 30 }
        if segment.speaker == .me, EchoFilter.isEcho(segment, of: near) { return }
        if segment.speaker == .them {
            let context = near + [segment]
            segments.removeAll { $0.speaker == .me && abs($0.start - segment.start) < 30 && EchoFilter.isEcho($0, of: context) }
        }
        let i = segments.firstIndex { $0.start > segment.start } ?? segments.endIndex
        segments.insert(segment, at: i)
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
