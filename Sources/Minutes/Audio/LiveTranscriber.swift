import AVFoundation
import CoreMedia
import MinutesCore
import Speech

/// Streams audio into Apple's on-device SpeechAnalyzer and reports partial ("volatile") and final text.
/// Recognition runs entirely on the Mac; the only network use is macOS downloading the speech model once.
final class LiveTranscriber: @unchecked Sendable {
    let speaker: Speaker
    /// Seconds between the meeting start and the first buffer this transcriber received.
    var timeOffset: TimeInterval = 0
    var onVolatile: ((String) -> Void)?
    var onFinal: ((Segment) -> Void)?
    var onError: ((Error) -> Void)?

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var resultsTask: Task<Void, Never>?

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
                                                  text: text))
                        }
                        self.onVolatile?("")
                    } else {
                        self.onVolatile?(text)
                    }
                }
            } catch {
                self?.onError?(error)
            }
        }
        try await analyzer.start(inputSequence: input)
    }

    /// Feed a mono Float32 buffer. Call from one serial queue.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converted = convert(buffer) else { return }
        inputContinuation.yield(AnalyzerInput(buffer: converted))
    }

    /// Ends the input and waits until every last word is final. Never hangs a stop: a transcriber that got no
    /// audio is cancelled outright (finalizing one with no input doesn't return), and finalizing is time-limited.
    func finish(receivedAudio: Bool, timeout: Duration = .seconds(20)) async {
        guard receivedAudio else {
            await cancel()
            return
        }
        inputContinuation.finish()
        let analyzer = self.analyzer
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
                catch { Log.problem(.transcript, "finishing the transcript", error) }
                return true
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if finished {
            await resultsTask?.value
        } else {
            onError?(TranscriptionError.finalizeTimedOut)
            await analyzer.cancelAndFinishNow()
            resultsTask?.cancel()
        }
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

enum TranscriptionError: LocalizedError {
    case unavailable
    case unsupportedLocale(String)
    case finalizeTimedOut

    var errorDescription: String? {
        switch self {
        case .unavailable: "On-device transcription isn't available on this Mac."
        case .unsupportedLocale(let id): "On-device transcription doesn't support “\(id)”. Pick another language in Settings."
        case .finalizeTimedOut: "The last few seconds may be missing from the transcript."
        }
    }
}
