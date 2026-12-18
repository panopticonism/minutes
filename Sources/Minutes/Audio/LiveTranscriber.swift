import AVFoundation
import CoreMedia
import MinutesAudio
import MinutesCore
import Speech

/// What a recording needs of a transcriber, so tests can stand in for the speech model.
protocol Transcriber: SpeechSink, Sendable {
    var timeOffset: TimeInterval { get set }
    var onVolatile: ((String) -> Void)? { get set }
    var onFinal: ((Segment) -> Void)? { get set }
    var onSettled: ((TimeInterval) -> Void)? { get set }
    var onError: ((Error) -> Void)? { get set }
    func start() async throws
    func finish() async -> Bool
    func cancel() async
}


/// Streams audio into Apple's on-device SpeechAnalyzer and reports partial ("volatile") and final text.
/// Recognition runs entirely on the Mac; the only network use is macOS downloading the speech model once.
/// One that failed can't go on: another takes its place (see `SpeechFeed`).
final class LiveTranscriber: Transcriber, @unchecked Sendable {
    let speaker: Speaker
    /// Seconds between the meeting start and the first buffer this transcriber received.
    var timeOffset: TimeInterval = 0
    var onVolatile: ((String) -> Void)?
    var onFinal: ((Segment) -> Void)?
    /// Everything up to this moment of the meeting is final, words or not.
    var onSettled: ((TimeInterval) -> Void)?
    /// It stopped working. Told at most once.
    var onError: ((Error) -> Void)?

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var resultsTask: Task<Void, Never>?
    private let state = NSLock()
    private var hasAudio = false
    private var failed = false

    init(speaker: Speaker, locale: Locale) {
        self.speaker = speaker
        transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                        reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
        analyzer = SpeechAnalyzer(modules: [transcriber])
        (input, inputContinuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
    }

    /// Finds the closest supported locale and makes sure its model is installed (downloads it from Apple once).
    static func prepare(locale wanted: Locale) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unavailable }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw TranscriptionError.unsupportedLocale(wanted.identifier)
        }
        let probe = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            Log.write(.transcript, "macOS is downloading the speech model for \(locale.identifier)")
            try await request.downloadAndInstall()
            Log.write(.transcript, "the speech model is installed")
        }
        return locale
    }

    static func supportedLocales() async -> [Locale] {
        await SpeechTranscriber.supportedLocales
    }

    func start() async throws {
        analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        guard analyzerFormat != nil else { throw TranscriptionError.noFormat }
        let transcriber = self.transcriber
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if result.isFinal {
                        if !text.isEmpty {
                            let start = result.range.start.seconds
                            let end = result.range.end.seconds
                            self.onFinal?(Segment(speaker: self.speaker,
                                                  start: (start.isFinite ? start : 0) + self.timeOffset,
                                                  end: (end.isFinite ? end : start) + self.timeOffset,
                                                  text: text, words: Self.words(in: result.text, offset: self.timeOffset)))
                        }
                        if result.range.end.seconds.isFinite { self.onSettled?(result.range.end.seconds + self.timeOffset) }
                        self.onVolatile?("")
                    } else {
                        self.onVolatile?(text)
                    }
                }
            } catch {
                self?.fail(error)
            }
        }
        try await analyzer.start(inputSequence: input)
    }

    /// When each word was said. The model gives every stretch of text its time; mostly that's one word.
    static func words(in text: AttributedString, offset: TimeInterval) -> [TimedWord] {
        text.runs.compactMap { run in
            guard let start = run.audioTimeRange?.start.seconds, start.isFinite else { return nil }
            return TimedWord(String(text[run.range].characters), at: start + offset)
        }
    }

    private func fail(_ error: Error) {
        let first = state.withLock { () -> Bool in
            defer { failed = true }
            return !failed
        }
        guard first else { return }
        inputContinuation.finish() // or audio nobody reads would pile up in memory
        onError?(error)
    }

    /// Feed a mono Float32 buffer. Call from one serial queue.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard !state.withLock({ failed }) else { return }
        guard let converted = convert(buffer) else {
            fail(TranscriptionError.badAudio)
            return
        }
        state.withLock { hasAudio = true }
        inputContinuation.yield(AnalyzerInput(buffer: converted))
    }

    /// Ends the input and waits until every last word is final. Never holds up a stop: one that got no audio
    /// is cancelled outright (finalizing one with no input doesn't return), and finalizing is time-limited.
    /// Returns whether everything became text.
    func finish() async -> Bool {
        let (hadAudio, hadFailed) = state.withLock { (hasAudio, failed) }
        guard hadAudio, !hadFailed else {
            _ = await withDeadline(.seconds(3)) { await self.cancel() }
            return !hadFailed
        }
        inputContinuation.finish()
        let (analyzer, results) = (analyzer, resultsTask)
        let finished = await withDeadline(.seconds(20)) { () -> Bool in
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
            catch {
                Log.problem(.transcript, "finishing the transcript", error)
                return false
            }
            await results?.value
            return true
        }
        if finished != true {
            if finished == nil { Log.write(.transcript, "PROBLEM finishing the transcript took too long") }
            _ = await withDeadline(.seconds(3)) { await self.cancel() }
        }
        return finished == true && !state.withLock { failed }
    }

    func cancel() async {
        inputContinuation.finish()
        await analyzer.cancelAndFinishNow()
        resultsTask?.cancel()
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let target = analyzerFormat else { return nil }
        if buffer.format == target { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }
}

enum TranscriptionError: LoggableError {
    case unavailable
    case unsupportedLocale(String)
    case noFormat
    case badAudio
    case interrupted

    var errorDescription: String? {
        switch self {
        case .unavailable: "On-device transcription isn't available on this Mac."
        case .unsupportedLocale(let id): "On-device transcription doesn't support “\(id)”. Pick another language in Settings."
        case .noFormat: "The on-device speech model isn't ready. Try again in a moment."
        case .badAudio: "The audio couldn't be prepared for transcription."
        case .interrupted: "Transcription was interrupted."
        }
    }
}
