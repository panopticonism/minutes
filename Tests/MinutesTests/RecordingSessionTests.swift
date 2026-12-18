import AVFoundation
import Testing
@testable import Minutes
@testable import MinutesAudio
@testable import MinutesCore

/// Keeps tests out of the real library and its log. Everything here goes through it.
private let sandbox: URL = {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-app-tests-\(UUID().uuidString)")
    setenv("MINUTES_DATA_DIR", url.path, 1)
    precondition(Log.file.url.path.hasPrefix(url.path))
    return url
}()

func tempStore() throws -> MeetingStore {
    let store = MeetingStore(root: sandbox.appendingPathComponent(UUID().uuidString))
    try store.ensureDirectories()
    return store
}

/// Stands in for the speech model. The test says when there are words, and when it breaks.
private final class FakeTranscriber: Transcriber, @unchecked Sendable {
    var timeOffset: TimeInterval = 0
    var onVolatile: ((String) -> Void)?
    var onFinal: ((Segment) -> Void)?
    var onSettled: ((TimeInterval) -> Void)?
    var onError: ((Error) -> Void)?
    let speaker: Speaker
    var failsToStart = false
    /// Said only once the recording is being finished.
    var lastWords: String?
    var finishTakes: Duration = .zero
    private let lock = NSLock()
    private var received = 0.0
    var seconds: Double { lock.withLock { received } }

    init(_ speaker: Speaker) { self.speaker = speaker }

    func start() async throws { if failsToStart { throw TranscriptionError.unavailable } }
    func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { received += Double(buffer.frameLength) / 48_000 } }
    func say(_ text: String, at start: Double) {
        onFinal?(Segment(speaker: speaker, start: start, end: start + 1, text: text))
    }
    func finish() async -> Bool {
        try? await Task.sleep(for: finishTakes)
        if let lastWords { say(lastWords, at: 50) }
        return true
    }
    func cancel() async {}
}

/// Sound on demand.
private final class FakeInput: AudioInput {
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private(set) var starts = 0
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) { self.onBuffer = onBuffer; starts += 1 }
    func stop() { onBuffer = nil }
    func play(seconds: Double) {
        for _ in 0..<Int(seconds * 10) {
            let b = AVAudioPCMBuffer(pcmFormat: SteadyTrack().format, frameCapacity: 4800)!
            b.frameLength = 4800
            for i in 0..<4800 { b.floatChannelData![0][i] = Float(0.3 * sin(Double(i) / 10)) }
            onBuffer?(b)
        }
    }
}

@MainActor
private final class Rig {
    let store: MeetingStore
    let session: RecordingSession
    let inputs: [Speaker: FakeInput] = [.me: FakeInput(), .them: FakeInput()]
    private(set) var made: [Speaker: [FakeTranscriber]] = [:]
    var setUp: (FakeTranscriber) -> Void = { _ in }
    var troubles: [String?] = []
    let keepAudio: Bool

    init(keepAudio: Bool = true) throws {
        store = try tempStore()
        self.keepAudio = keepAudio
        let box = Box()
        let parts = RecordingParts(inputs: inputs, prepare: { $0 }, transcriber: { speaker, _ in
            MainActor.assumeIsolated { box.rig!.make(speaker) }
        })
        session = RecordingSession(store: store, meeting: try store.createMeeting(), parts: parts)
        box.rig = self
        session.onTrouble = { [weak self] in self?.troubles.append($0) }
    }

    private final class Box: @unchecked Sendable { weak var rig: Rig? }

    private func make(_ speaker: Speaker) -> FakeTranscriber {
        let t = FakeTranscriber(speaker)
        setUp(t)
        made[speaker, default: []].append(t)
        return t
    }

    var id: String { session.meeting.id }
    var saved: Meeting { store.meeting(id: id)! }

    func start() async throws {
        try await session.start(prefs: RecordingPrefs(locale: Locale(identifier: "en-US"), echoCancellation: false,
                                                      keepAudio: keepAudio, vocabulary: Vocabulary()))
    }

    func wait(_ what: String, _ done: () -> Bool) async { await waitFor(what, done) }
}

@MainActor private func waitFor(_ what: String, _ done: () -> Bool) async {
    let end = ContinuousClock.now + .seconds(15)
    while !done() {
        guard ContinuousClock.now < end else { Issue.record("waited too long for \(what)"); return }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

@Suite(.serialized) @MainActor struct RecordingSessionTests {
    @Test func aRecordingIsSavedWithItsLastWordsAndAudio() async throws {
        let rig = try Rig()
        rig.setUp = { $0.lastWords = $0.speaker == .me ? "bye" : nil }
        try await rig.start()
        for input in rig.inputs.values { input.play(seconds: 3) }
        rig.made[.them]![0].say("hello there", at: 1)
        rig.session.notes = "- a note"
        await rig.session.stop()

        #expect(rig.session.phase == .done && !rig.session.isUnsaved)
        #expect(rig.store.transcript(id: rig.id).map(\.text) == ["hello there", "bye"])
        #expect(rig.store.notes(id: rig.id) == "- a note")
        #expect(rig.saved.endedAt != nil && rig.saved.warnings.isEmpty)
        #expect(rig.saved.audioOffsets.count == 2)
        for s in Speaker.allCases {
            let length = try #require(LiveAudio.seconds(of: rig.store.audioURL(for: rig.id, speaker: s)))
            #expect(abs(length - 3) < 0.2)
        }
        #expect(rig.store.liveAudioFiles(for: rig.id).isEmpty && rig.store.interrupted().isEmpty)
    }

    @Test func everyoneWhoAsksForAStopWaitsForAllOfIt() async throws {
        let rig = try Rig()
        rig.setUp = { $0.lastWords = "the end"; $0.finishTakes = .milliseconds(600) }
        try await rig.start()
        rig.inputs[.me]!.play(seconds: 1)
        async let first: Void = rig.session.stop()
        await rig.wait("finishing") { rig.session.phase == .finishing }
        // What's there already is on disk before the slow part.
        await rig.wait("the first save") { rig.saved.endedAt != nil }
        #expect(rig.session.phase == .finishing)
        await rig.session.stop() // quitting, say
        #expect(rig.session.phase == .done)
        #expect(rig.store.transcript(id: rig.id).contains { $0.text == "the end" })
        await first
    }

    @Test func aTranscriberThatBreaksIsReplacedAndGetsTheAudioAgain() async throws {
        let rig = try Rig()
        try await rig.start()
        rig.inputs[.me]!.play(seconds: 4)
        let first = rig.made[.me]![0]
        await rig.wait("the audio") { first.seconds > 3.9 }
        first.onSettled?(first.timeOffset + 3)
        first.onError?(TranscriptionError.interrupted)
        await rig.wait("another transcriber") { rig.made[.me]!.count == 2 && rig.made[.me]![1].seconds > 0.9 }
        let second = rig.made[.me]![1]
        #expect(second.seconds < 1.2)
        #expect(abs(second.timeOffset - first.timeOffset - 3) < 0.2)
        second.say("after the break", at: 5)
        await rig.session.stop()
        #expect(rig.saved.warnings.isEmpty && rig.troubles.compactMap { $0 }.isEmpty) // nothing was lost
        #expect(rig.store.transcript(id: rig.id).map(\.text) == ["after the break"])
    }

    @Test func aTranscriberThatCannotComeBackIsReported() async throws {
        let rig = try Rig()
        try await rig.start()
        rig.inputs[.them]!.play(seconds: 1)
        rig.setUp = { $0.failsToStart = true }
        rig.made[.them]![0].onError?(TranscriptionError.interrupted)
        await rig.wait("the warning") { !rig.session.warnings.isEmpty }
        #expect(rig.troubles.contains { $0?.contains("isn't being transcribed") == true })
        await rig.session.stop()
        #expect(rig.saved.warnings.contains { $0.contains("Transcribe from Audio") })
        #expect(!rig.saved.warnings.contains { $0.contains("keeps trying") })
    }

    @Test func whatCannotBeSavedIsKeptUntilItCan() async throws {
        let rig = try Rig(keepAudio: false)
        try await rig.start()
        let folder = try rig.store.folder(for: rig.id).path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        rig.made[.me]![0].say("important", at: 1)
        rig.session.notes = "also important"
        await rig.wait("the warning") { rig.session.savingFails }
        #expect(!rig.session.notesSaved)
        #expect(rig.troubles.contains { $0?.contains("can't be saved right now") == true })
        await rig.session.stop()
        #expect(rig.session.isUnsaved)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        rig.session.saveEverything()
        #expect(!rig.session.isUnsaved)
        #expect(rig.store.transcript(id: rig.id).map(\.text) == ["important"])
        #expect(rig.store.notes(id: rig.id) == "also important")
        #expect(rig.saved.endedAt != nil && rig.saved.warnings.isEmpty)
    }

    @Test func aPauseIsLeftOutOfTheTimes() async throws {
        let rig = try Rig()
        try await rig.start()
        rig.inputs[.me]!.play(seconds: 1)
        await rig.wait("the first sound") { rig.made[.me]![0].seconds > 0.9 }
        rig.session.pause()
        rig.inputs[.me]!.play(seconds: 5) // switched off: not recorded
        try await Task.sleep(for: .seconds(1))
        await rig.session.resume()
        #expect(rig.inputs[.me]!.starts == 2)
        #expect(rig.saved.pausedFor > 0.9) // known already, in case it's cut off
        rig.inputs[.them]!.play(seconds: 1) // heard for the first time after the pause
        await rig.session.stop()
        #expect(rig.saved.audioOffsets["them"]! < 0.9)
        #expect(abs(try #require(LiveAudio.seconds(of: rig.store.audioURL(for: rig.id, speaker: .me))) - 1) < 0.2)
    }

    @Test func aRecordingThatCannotStartLeavesNothingRunning() async throws {
        let rig = try Rig()
        rig.setUp = { $0.failsToStart = $0.speaker == .them }
        await #expect(throws: (any Error).self) { try await rig.start() }
        #expect(rig.inputs.values.allSatisfy { $0.starts == 0 })
        #expect(rig.store.recordingLock(for: rig.id) != nil) // let go of
    }

    @Test func aMeetingBeingRecordedIsNotTakenForOneThatWasCutOff() async throws {
        let rig = try Rig()
        try await rig.start()
        #expect(rig.store.recordingLock(for: rig.id) == nil)
        await rig.session.stop()
        #expect(rig.store.recordingLock(for: rig.id) != nil)
    }

    @Test func aRenameByAnAIDuringARecordingStays() async throws {
        let rig = try Rig()
        try await rig.start()
        try rig.store.updateMeeting(id: rig.id) { $0.title = "Named by AI" }
        await rig.session.stop()
        #expect(rig.saved.title == "Named by AI")
    }
}

@Suite @MainActor struct NotesSaverTests {
    @Test func savesAMomentAfterTyping() async throws {
        let store = try tempStore(), m = try store.createMeeting()
        let notes = NotesSaver(store: store, delay: .milliseconds(50))
        notes.type("one", m.id)
        #expect(notes.status(m.id) == .saving && notes.notes(m.id) == "one")
        await waitFor("the save") { notes.status(m.id) == .saved }
        #expect(store.notes(id: m.id) == "one")
    }

    @Test func neverSaysSavedWhenItIsNot() async throws {
        let store = try tempStore(), m = try store.createMeeting(), other = try store.createMeeting()
        let folder = try store.folder(for: m.id).path
        let notes = NotesSaver(store: store, delay: .milliseconds(20), retry: .milliseconds(100))
        var told = 0
        notes.onFailure = { _ in told += 1 }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        notes.type("kept", m.id)
        notes.type("fine", other.id)
        #expect(!notes.flush())
        #expect(notes.status(m.id) == .failed && notes.status(other.id) == .saved)
        #expect(notes.notes(m.id) == "kept") // also when the meeting is opened again
        try await Task.sleep(for: .milliseconds(400))
        #expect(told == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        await waitFor("another try") { notes.status(m.id) == .saved }
        #expect(store.notes(id: m.id) == "kept")
    }
}

@Suite struct ProcessLinesTests {
    private func run(_ script: String, stdin: String? = nil, onLine: @escaping (String) throws -> Void = { _ in }) async throws {
        try await ProcessLines.run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], cwd: FileManager.default.temporaryDirectory,
                                   env: [:], stdin: stdin, onLine: onLine)
    }

    @Test func aToolThatQuitsBeforeReadingTheQuestionIsAnError() async {
        let long = String(repeating: "question ", count: 100_000)
        for _ in 0..<5 {
            await #expect(throws: AgentError.self) { try await run("echo broken >&2; exit 3", stdin: long) }
        }
    }

    @Test func aLongQuestionAndAnswerCanPassEachOther() async throws {
        let long = String(repeating: String(repeating: "æ", count: 99) + "\n", count: 10_000)
        var count = 0
        try await run("cat", stdin: long) { count += $0.count }
        #expect(count == 990_000)
    }

    @Test func emptyLinesAndAnUnfinishedLastLineStay() async throws {
        var lines: [String] = []
        try await run("printf 'one\\n\\ntwo'") { lines.append($0) }
        #expect(lines == ["one", "", "two"])
    }

    @Test func aToolIsStoppedWhenItsOutputIsNoGood() async throws {
        struct Bad: Error {}
        let began = ContinuousClock.now
        await #expect(throws: Bad.self) { try await run("echo x; exec sleep 20") { _ in throw Bad() } }
        #expect(ContinuousClock.now - began < .seconds(5))
    }
}

@Suite struct SpellCheckTests {
    @Test func usesTheDictionaryOfTheMeetingsLanguage() {
        let available = ["en", "en_GB", "da", "pt_BR", "nb"]
        #expect(SpellCheck.language(for: "da-DK", available: available) == "da")
        #expect(SpellCheck.language(for: "en_US@rg=dkzzzz", available: available) == "en")
        #expect(SpellCheck.language(for: "pt-PT", available: available) == "pt_BR")
        #expect(SpellCheck.language(for: "no-NO", available: available) == "nb")
        #expect(SpellCheck.language(for: "ja-JP", available: available) == nil)
    }

    @Test @MainActor func withoutADictionaryNothingIsCorrectedBySound() {
        let isWord = SpellCheck.checker("ja-JP")
        #expect(Vocabulary(terms: ["Kubernetes"]).correct("kubernet's", isWord: isWord) == "kubernet's")
    }
}
