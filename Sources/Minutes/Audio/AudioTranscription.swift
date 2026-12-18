import AVFoundation
import CoreMedia
import MinutesAudio
import MinutesCore
import Speech

/// Makes a transcript from a meeting's kept audio, on this Mac: for a recording whose live transcript is
/// missing or went wrong. Also puts right audio that was saved at the wrong speed (see `AudioSpeed`).
enum AudioTranscription {
    struct Result: Sendable {
        var segments: [Segment] = []
        /// Microphone lines left out because they repeated the speakers.
        var echoes: [Segment] = []
        /// Sides whose audio had been saved too fast, with the repaired file to put in its place.
        var repaired: [Speaker: URL] = [:]
    }

    enum Failure: LoggableError {
        case noAudio
        var errorDescription: String? { "There's no saved audio for this meeting." }
    }

    /// `files`: each side's audio. Repaired copies are written into `workspace`.
    static func run(meeting: Meeting, files: [Speaker: URL], workspace: URL, locale wanted: Locale,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Result {
        guard !files.isEmpty else { throw Failure.noAudio }
        let locale = try await LiveTranscriber.prepare(locale: wanted)
        var result = Result()
        let sides = Speaker.allCases.filter { files[$0] != nil }
        for (n, speaker) in sides.enumerated() {
            let url = files[speaker]!
            let report: @Sendable (Double) -> Void = { progress((Double(n) + $0) / Double(sides.count)) }
            var lines: [Segment]?
            let offset = meeting.meetingTime(0, speaker: speaker)
            let info = try AVAudioFile(forReading: url)
            let stated = info.fileFormat.sampleRate
            if let duration = meeting.duration,
               let rate = AudioSpeed.likelyRate(stated: stated, fileSeconds: Double(info.length) / info.processingFormat.sampleRate,
                                                meetingSeconds: duration - offset) {
                // The length says it was saved too fast; the words decide. Speech at the wrong speed gives few or none.
                let slower = workspace.appendingPathComponent("\(speaker.rawValue).m4a")
                try AudioSpeed.rewrite(url, recordedAt: rate, to: slower)
                let repaired = try await transcribe(slower, speaker: speaker, locale: locale) { report($0 * 0.7) }
                let asSaved = try await transcribe(url, speaker: speaker, locale: locale) { report(0.7 + $0 * 0.3) }
                if TranscriptFormatter.wordCount(repaired) > TranscriptFormatter.wordCount(asSaved) {
                    result.repaired[speaker] = slower
                    lines = repaired
                } else {
                    lines = asSaved
                }
            }
            if lines == nil { lines = try await transcribe(url, speaker: speaker, locale: locale, progress: report) }
            for var line in lines ?? [] {
                line.start += offset
                line.end += offset
                for i in line.words.indices { line.words[i].start += offset }
                TranscriptMerge.insert(line, into: &result.segments, echoes: &result.echoes)
            }
        }
        return result
    }

    private static func transcribe(_ url: URL, speaker: Speaker, locale: Locale,
                                   progress: @escaping @Sendable (Double) -> Void) async throws -> [Segment] {
        let file = try AVAudioFile(forReading: url)
        let length = Double(file.length) / file.processingFormat.sampleRate
        guard length > 0 else { return [] }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collected = Task {
            var lines: [Segment] = []
            for try await r in transcriber.results {
                let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                let start = r.range.start.seconds, end = r.range.end.seconds
                guard start.isFinite, end.isFinite else { continue }
                progress(min(1, end / length))
                if !text.isEmpty { lines.append(Segment(speaker: speaker, start: start, end: end, text: text,
                                                              words: LiveTranscriber.words(in: r.text, offset: 0))) }
            }
            return lines
        }
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
                collected.cancel()
                return []
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            collected.cancel()
            throw error
        }
        return try await collected.value
    }
}
