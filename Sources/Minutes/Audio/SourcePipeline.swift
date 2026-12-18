import AVFoundation
import MinutesAudio
import MinutesCore

/// One audio source (mic or system audio): buffers arrive on an audio thread, get handed to a serial queue,
/// and from there go to the level meter, the transcriber and, if the user keeps audio, an m4a file.
final class SourcePipeline: @unchecked Sendable {
    let speaker: Speaker
    let transcriber: LiveTranscriber
    var onLevel: ((Float) -> Void)?

    private let meetingStart: Date
    private let queue: DispatchQueue
    private let audioURL: URL?
    private let track = SteadyTrack()
    private var file: AVAudioFile?
    private var started = false
    private var lastLevel = Date.distantPast
    private var receivedAudio = false
    private var lastArrival: Date?
    private var seconds: TimeInterval = 0
    private var fileFailed = false

    /// For the log: how much audio there was, gaps filled in. Safe from any thread.
    var secondsOfAudio: TimeInterval { queue.sync { seconds } }
    /// When audio last arrived, if any has. Safe from any thread.
    var lastAudio: Date? { queue.sync { lastArrival } }
    /// Whether any audio has arrived yet. Safe from any thread.
    var hasReceivedAudio: Bool { queue.sync { receivedAudio } }

    init(speaker: Speaker, meetingStart: Date, transcriber: LiveTranscriber, audioURL: URL?) {
        self.speaker = speaker
        self.meetingStart = meetingStart
        self.transcriber = transcriber
        self.audioURL = audioURL
        queue = DispatchQueue(label: "minutes.pipeline.\(speaker.rawValue)", qos: .userInitiated)
    }

    /// Called on the capture thread with a buffer we own.
    func ingest(_ buffer: AVAudioPCMBuffer) {
        let arrived = Date()
        queue.async { [self] in
            if !started {
                started = true
                transcriber.timeOffset = max(0, arrived.timeIntervalSince(meetingStart))
            }
            receivedAudio = true
            lastArrival = arrived
            for steady in track.add(buffer, arrived: arrived) {
                seconds += Double(steady.frameLength) / steady.format.sampleRate
                transcriber.append(steady)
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
    func pause() { queue.async { [track] in track.pause() } }

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard let audioURL else { return }
        do {
            if file == nil {
                file = try AVAudioFile(forWriting: audioURL, settings: SteadyTrack.fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            try file?.write(from: buffer)
            fileFailed = false
        } catch {
            if !fileFailed { Log.problem(.audio, "writing \(audioURL.lastPathComponent)", error) } // once, not for every buffer
            fileFailed = true
        }
    }

    /// Drains queued audio, then lets the transcriber finalize.
    func finish() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.async { c.resume() } }
        let hadAudio = queue.sync { receivedAudio }
        await transcriber.finish(receivedAudio: hadAudio)
        queue.sync {
            file?.close()
            file = nil
        }
    }
}
