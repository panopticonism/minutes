import AVFoundation
import MinutesAudio
import MinutesCore

/// One audio source (mic or system audio): buffers arrive on an audio thread, get handed to a serial queue,
/// and from there go to the level meter, the transcriber and, if the user keeps audio, a file.
final class SourcePipeline: @unchecked Sendable {
    let speaker: Speaker
    var onLevel: ((Float) -> Void)?
    /// Writing the audio file failed, or works again (nil). Only told about changes.
    var onWriteProblem: ((Error?) -> Void)?

    private let meetingStart: Date
    private let queue: DispatchQueue
    private let track = SteadyTrack()
    private let writer: TrackWriter?
    private let feed: SpeechFeed
    private var firstSound: TimeInterval?
    private var pausedFor: TimeInterval = 0
    private var pausedAt: Date?
    private var lastLevel = Date.distantPast
    private var lastArrival: Date?
    private var writeFailed = false

    /// For the log: how much audio there was, gaps filled in. Safe from any thread.
    var secondsOfAudio: TimeInterval { queue.sync { feed.seconds } }
    /// When audio last arrived, if any has. Safe from any thread.
    var lastAudio: Date? { queue.sync { lastArrival } }
    /// Where this side's track starts on the meeting's clock; nil until audio has arrived. Safe from any thread.
    var offset: TimeInterval? { queue.sync { firstSound } }
    var hasReceivedAudio: Bool { offset != nil }
    /// Audio nobody transcribed, because no transcriber was running for too long. Safe from any thread.
    var untranscribed: TimeInterval { queue.sync { feed.lost } }

    init(speaker: Speaker, meetingStart: Date, transcriber: LiveTranscriber, audioURL: URL?) {
        self.speaker = speaker
        self.meetingStart = meetingStart
        feed = SpeechFeed(sink: transcriber)
        writer = audioURL.map { TrackWriter(url: $0) }
        queue = DispatchQueue(label: "minutes.pipeline.\(speaker.rawValue)", qos: .userInitiated)
    }

    /// Called on the capture thread with a buffer we own.
    func ingest(_ buffer: AVAudioPCMBuffer) {
        let arrived = Date()
        queue.async { [self] in
            if firstSound == nil {
                let start = max(0, arrived.timeIntervalSince(meetingStart) - pausedFor)
                firstSound = start
                feed.withSink { ($0 as? LiveTranscriber)?.timeOffset = start }
            }
            lastArrival = arrived
            for steady in track.add(buffer, arrived: arrived) {
                feed.add(steady)
                write(steady)
            }
            if arrived.timeIntervalSince(lastLevel) > 0.08 {
                lastLevel = arrived
                onLevel?(AudioUtil.level(of: buffer))
            }
        }
    }

    /// The device is being switched: what's missed is filled with silence, so later lines keep their times.
    func interrupt() { queue.async { [track] in track.interrupt() } }

    /// Recording was paused: what's missed is left out.
    func pause(at now: Date) {
        queue.async { [self] in
            track.pause(at: now)
            pausedAt = now
        }
    }

    func resume(at now: Date) {
        queue.async { [self] in
            if let pausedAt { pausedFor += now.timeIntervalSince(pausedAt) }
            pausedAt = nil
        }
    }

    // MARK: Transcribers

    /// Everything up to here, on the meeting's clock, is text now.
    func settled(until time: TimeInterval) {
        queue.async { [self] in feed.settled(until: time - (firstSound ?? 0)) }
    }

    func disconnectTranscriber() { queue.async { [self] in feed.disconnect() } }

    /// Goes on with another transcriber, from the first audio that isn't text yet.
    func connect(_ transcriber: LiveTranscriber, replay: Bool) {
        queue.sync {
            // Its clock has to be right before it gets any audio.
            let start = (firstSound ?? 0) + feed.nextStart(replay: replay)
            transcriber.timeOffset = start
            feed.connect(transcriber, replay: replay)
        }
    }

    // MARK: The file

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard let writer else { return }
        report { try writer.write(buffer) }
    }

    private func report(_ work: () throws -> Void) {
        do {
            try work()
            if writeFailed { onWriteProblem?(nil) }
            writeFailed = false
        } catch {
            if !writeFailed { onWriteProblem?(error) } // once, not for every buffer
            writeFailed = true
        }
    }

    /// Takes in the audio that's still queued, then closes the file.
    func closeAudio() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if let writer { report { try writer.close() } }
                c.resume()
            }
        }
    }
}
