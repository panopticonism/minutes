import AVFoundation
import MinutesCore
import Observation

struct RecordingPrefs {
    var locale: Locale
    var echoCancellation: Bool
    var keepAudio: Bool

    static func current() -> RecordingPrefs {
        let d = UserDefaults.standard
        let id = d.string(forKey: Prefs.localeID) ?? ""
        return RecordingPrefs(locale: id.isEmpty ? Prefs.defaultLocale : Locale(identifier: id),
                              echoCancellation: d.bool(forKey: Prefs.echoCancellation),
                              keepAudio: d.object(forKey: Prefs.keepAudio) as? Bool ?? true)
    }
}

enum Prefs {
    static let localeID = "localeID"
    static let echoCancellation = "echoCancellation"
    static let keepAudio = "keepAudio"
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
    var notes: String = "" { didSet { scheduleSave(notes: true) } }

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

    init(store: MeetingStore, meeting: Meeting) {
        self.store = store
        self.meeting = meeting
    }

    /// Files the live meeting in another folder (the session writes meeting.json, so it must know).
    func setFolder(_ folderID: String?) {
        meeting.folderID = folderID
        try? store.save(meeting)
    }

    func rename(_ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        meeting.title = t
        try? store.save(meeting)
    }

    func start(prefs: RecordingPrefs) async throws {
        phase = .preparing("Loading the on-device speech model…")
        let locale = try await LiveTranscriber.prepare(locale: prefs.locale)
        meeting.locale = locale.identifier(.bcp47)
        try store.save(meeting)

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

        do {
            let capture = SystemAudioCapture()
            let pipeline = pipelines[.them]!
            try capture.start { pipeline.ingest($0) }
            system = capture
            activeSources.insert(.them)
        } catch {
            warnings.append("Computer audio: \(error.localizedDescription)")
        }

        guard !activeSources.isEmpty else {
            await abandon()
            throw RecordingError.noSources
        }
        phase = .recording
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() async {
        guard phase == .recording else { return }
        phase = .finishing
        timer?.invalidate()
        mic?.stop()
        system?.stop()
        for pipeline in pipelines.values { await pipeline.finish() }
        volatile = [:]
        meeting.endedAt = Date()
        pendingSave?.cancel()
        saveNow(notes: true, transcript: true)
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
        elapsed = Date().timeIntervalSince(meeting.startedAt)
        if !warnedNoMic, activeSources.contains(.me), elapsed > 8, pipelines[.me]?.hasReceivedAudio == false {
            warnedNoMic = true
            warnings.append("No sound is coming from the microphone. Check System Settings → Privacy & Security → Microphone, or pick another input in Sound settings.")
        }
    }

    private func add(_ segment: Segment) {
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
            try store.save(meeting)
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
