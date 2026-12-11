import AVFoundation

enum AudioUtil {
    /// Copies a buffer into a new mono Float32 buffer at the same sample rate.
    /// Safe to call on a real-time audio thread for the small buffers Core Audio hands us.
    /// Stereo is averaged; with more channels (voice-processing mics report several) only channel 0 is used.
    static func monoCopy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let dst = out.floatChannelData?[0] else { return nil }
        out.frameLength = AVAudioFrameCount(frames)
        let use = channels == 2 ? 2 : 1
        let scale = 1 / Float(use)

        if let src = buffer.floatChannelData {
            if buffer.format.isInterleaved {
                let p = src[0]
                for i in 0..<frames {
                    var s: Float = 0
                    for c in 0..<use { s += p[i * channels + c] }
                    dst[i] = s * scale
                }
            } else {
                for i in 0..<frames {
                    var s: Float = 0
                    for c in 0..<use { s += src[c][i] }
                    dst[i] = s * scale
                }
            }
        } else if let src = buffer.int16ChannelData {
            let k = scale / Float(Int16.max)
            if buffer.format.isInterleaved {
                let p = src[0]
                for i in 0..<frames {
                    var s: Float = 0
                    for c in 0..<use { s += Float(p[i * channels + c]) }
                    dst[i] = s * k
                }
            } else {
                for i in 0..<frames {
                    var s: Float = 0
                    for c in 0..<use { s += Float(src[c][i]) }
                    dst[i] = s * k
                }
            }
        } else {
            return nil
        }
        return out
    }

    /// 0…1 loudness for a level meter (−60 dBFS → 0, 0 dBFS → 1).
    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let p = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += p[i] * p[i] }
        let rms = (sum / Float(n)).squareRoot()
        let db = 20 * log10(max(rms, 1e-7))
        return min(max((db + 60) / 60, 0), 1)
    }
}
