import AVFoundation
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
    private var file: AVAudioFile?
    private var started = false
    private var lastLevel = Date.distantPast
    private var receivedAudio = false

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
            transcriber.append(buffer)
            write(buffer)
            if arrived.timeIntervalSince(lastLevel) > 0.08 {
                lastLevel = arrived
                onLevel?(AudioUtil.level(of: buffer))
            }
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard let audioURL else { return }
        if file == nil {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: buffer.format.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ]
            file = try? AVAudioFile(forWriting: audioURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        try? file?.write(from: buffer)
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
