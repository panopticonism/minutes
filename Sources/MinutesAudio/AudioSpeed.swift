import AVFoundation

/// Repairs audio saved at the wrong speed. Until 0.4.0, Minutes went on writing 48 kHz files after a
/// Bluetooth headset dropped the Mac's audio to a lower rate, so the file plays too fast and is too short.
public enum AudioSpeed {
    /// The rates devices really run at, most likely first (calls on Bluetooth headsets: 16 and 24 kHz).
    static let rates = [16_000.0, 24_000, 8_000, 32_000, 44_100]

    /// The rate the audio was probably recorded at, if that makes its length fit the meeting's. Nil when the
    /// length is already right, or when no usual rate explains it (recording just stopped early).
    /// A file that stopped early can fit by chance, so check the result before trusting it.
    public static func likelyRate(stated: Double, fileSeconds: TimeInterval, meetingSeconds: TimeInterval) -> Double? {
        guard fileSeconds > 5, meetingSeconds > 0, fileSeconds < meetingSeconds * 0.95 else { return nil }
        let slack = max(1.5, meetingSeconds * 0.01)
        return rates.filter { $0 < stated }
            .map { ($0, abs(fileSeconds * stated / $0 - meetingSeconds)) }
            .filter { $0.1 <= slack }
            .min { $0.1 < $1.1 }?.0
    }

    /// Writes `source` to `destination` as if its samples had been recorded at `rate`.
    public static func rewrite(_ source: URL, recordedAt rate: Double, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let track = SteadyTrack()
        let output = try AVAudioFile(forWriting: destination, settings: SteadyTrack.fileSettings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { output.close() }
        guard let real = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let chunk = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384) else { return }
        while input.framePosition < input.length {
            try Task.checkCancellation()
            try input.read(into: chunk)
            guard chunk.frameLength > 0, let relabelled = AVAudioPCMBuffer(pcmFormat: real, frameCapacity: chunk.frameLength) else { break }
            relabelled.frameLength = chunk.frameLength
            relabelled.floatChannelData![0].update(from: chunk.floatChannelData![0], count: Int(chunk.frameLength))
            for b in track.add(relabelled, arrived: Date()) { try output.write(from: b) }
        }
    }
}
