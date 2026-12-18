import AVFoundation

/// Turns whatever the current device delivers into one steady track: always 48 kHz mono, with silence where
/// a device switch left a hole. The saved audio and the transcriber both count time by the audio they've
/// been given, so a new sample rate or a missing second would otherwise shift everything after it.
/// Use from one queue.
public final class SteadyTrack {
    public static let sampleRate = 48_000.0
    public let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SteadyTrack.sampleRate, channels: 1, interleaved: false)!

    /// How kept audio is saved.
    public static let fileSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 64_000,
    ]

    private var converter: AVAudioConverter?
    private var lastArrival: Date?
    private var interrupted = false
    /// Silence still to add for a hole that a pause began in.
    private var owed: TimeInterval = 0
    private lazy var silentSecond = silence(frames: AVAudioFrameCount(Self.sampleRate))

    public init() {}

    /// The device went away or is being switched: fill the hole when audio comes back.
    public func interrupt() { interrupted = true }

    /// Recording was paused: the paused stretch is left out, so there's no hole to fill. But if the sound had
    /// already stopped by then, the part before the pause is a hole like any other.
    public func pause(at now: Date) {
        if let lastArrival, interrupted || now.timeIntervalSince(lastArrival) > 1 {
            owed += max(0, now.timeIntervalSince(lastArrival))
        }
        interrupted = false
        lastArrival = nil
    }

    /// The buffers to add to the track for a mono buffer whose last sample arrived at `arrived`.
    public func add(_ buffer: AVAudioPCMBuffer, arrived: Date) -> [AVAudioPCMBuffer] {
        guard buffer.frameLength > 0, let steady = convert(buffer) else { return [] }
        if interrupted, let lastArrival {
            owed += max(0, arrived.timeIntervalSince(lastArrival) - Double(buffer.frameLength) / buffer.format.sampleRate)
        }
        var out = silence(seconds: owed)
        owed = 0
        interrupted = false
        lastArrival = arrived
        out.append(steady)
        return out
    }

    private func silence(seconds: TimeInterval) -> [AVAudioPCMBuffer] {
        guard seconds > 0.01 else { return [] }
        let frames = Int((seconds * Self.sampleRate).rounded())
        let whole = Int(Self.sampleRate)
        // The same silent second again and again, so a long hole takes no memory.
        var out = [AVAudioPCMBuffer](repeating: silentSecond, count: frames / whole)
        if frames % whole > 0 { out.append(silence(frames: AVAudioFrameCount(frames % whole))) }
        return out
    }

    private func silence(frames: AVAudioFrameCount) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        b.frameLength = frames
        b.floatChannelData![0].update(repeating: 0, count: Int(frames))
        return b
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        let status = converter.convert(to: out, error: nil) { _, inputStatus in
            inputStatus.pointee = fed ? .noDataNow : .haveData
            defer { fed = true }
            return fed ? nil : buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }
}

/// The Mac's audio inside what a capture device delivers. Headsets that are one device with their own
/// microphone put that microphone's streams first; the tapped audio always comes last.
public enum TapStreams {
    public static func tapped(in list: UnsafePointer<AudioBufferList>, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let wanted = format.isInterleaved ? 1 : Int(format.channelCount)
        guard buffers.count >= wanted, format.streamDescription.pointee.mBytesPerFrame > 0 else { return nil }
        let tap = Array(buffers.suffix(wanted))
        let frames = tap[0].mDataByteSize / format.streamDescription.pointee.mBytesPerFrame
        guard frames > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        out.frameLength = frames
        for (to, from) in zip(UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList), tap) {
            guard let d = to.mData, let s = from.mData, from.mNumberChannels == to.mNumberChannels else { return nil }
            memcpy(d, s, Int(min(to.mDataByteSize, from.mDataByteSize)))
        }
        return out
    }
}
