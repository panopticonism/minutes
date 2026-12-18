import AVFoundation
import Testing
@testable import MinutesAudio

private func tone(rate: Double, seconds: Double, hz: Float = 440) -> AVAudioPCMBuffer {
    let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(rate * seconds))!
    b.frameLength = b.frameCapacity
    for i in 0..<Int(b.frameLength) { b.floatChannelData![0][i] = sinf(Float(i) * 2 * .pi * hz / Float(rate)) * 0.5 }
    return b
}

private func seconds(_ buffers: [AVAudioPCMBuffer]) -> Double {
    buffers.reduce(0) { $0 + Double($1.frameLength) / $1.format.sampleRate }
}

private func isSilent(_ b: AVAudioPCMBuffer) -> Bool {
    (0..<Int(b.frameLength)).allSatisfy { b.floatChannelData![0][$0] == 0 }
}

@Suite struct SteadyTrackTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aNewSampleRateKeepsItsLengthAndPitch() {
        let track = SteadyTrack()
        var out: [AVAudioPCMBuffer] = []
        // Built-in mic, then a Bluetooth headset, then a 44.1 kHz USB mic: one second each, 0.1 s at a time.
        for (n, rate) in [48_000.0, 24_000, 44_100].enumerated() {
            for i in 1...10 { out += track.add(tone(rate: rate, seconds: 0.1), arrived: t0 + Double(n) + Double(i) / 10) }
        }
        #expect(out.allSatisfy { $0.format.sampleRate == 48_000 && $0.format.channelCount == 1 })
        #expect(abs(seconds(out) - 3) < 0.02)
        // 440 Hz crosses zero 88 times in 0.1 s; at double speed it would be 176.
        let headset = out[15]
        let p = headset.floatChannelData![0]
        let crossings = (1..<Int(headset.frameLength)).count { (p[$0] >= 0) != (p[$0 - 1] >= 0) }
        #expect((80...96).contains(crossings))
    }

    @Test func theHoleInASwitchIsFilledWithSilence() {
        let track = SteadyTrack()
        _ = track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0)
        track.interrupt()
        let out = track.add(tone(rate: 24_000, seconds: 0.1), arrived: t0 + 2.6) // sound from 2.5 to 2.6
        #expect(abs(seconds(out) - 2.6) < 0.01)
        #expect(out.dropLast().allSatisfy(isSilent) && !isSilent(out.last!))
        // Only once.
        #expect(track.add(tone(rate: 24_000, seconds: 0.1), arrived: t0 + 2.7).count == 1)
    }

    @Test func lateBuffersWithoutASwitchAddNothing() {
        let track = SteadyTrack()
        _ = track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0)
        #expect(track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0 + 1).count == 1)
    }

    @Test func aPauseIsLeftOut() {
        let track = SteadyTrack()
        _ = track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0)
        track.pause(at: t0 + 0.05)
        #expect(track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0 + 600).count == 1)
    }

    @Test func aHoleThatAPauseBeganInIsStillFilled() {
        for noticed in [true, false] {
            let track = SteadyTrack()
            _ = track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0)
            if noticed { track.interrupt() } // the device was seen to be gone, or wasn't yet
            track.pause(at: t0 + 300)
            let out = track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0 + 900)
            #expect(abs(seconds(out) - 300.1) < 0.01)
            #expect(track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0 + 900.1).count == 1)
        }
    }

    @Test func nothingToFillBeforeTheFirstSound() {
        let track = SteadyTrack()
        track.interrupt()
        #expect(track.add(tone(rate: 48_000, seconds: 0.1), arrived: t0).count == 1)
    }
}

@Suite struct TapStreamsTests {
    @Test func aHeadsetsOwnMicrophoneIsSkipped() throws {
        let stereo = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        var mic = [Float](repeating: 0.9, count: 4)
        var mac: [Float] = [0.1, 0.2, 0.1, 0.2, 0.1, 0.2, 0.1, 0.2]
        mic.withUnsafeMutableBytes { m in
            mac.withUnsafeMutableBytes { c in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 16, mData: m.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 32, mData: c.baseAddress)
                let b = TapStreams.tapped(in: list.unsafePointer, format: stereo)
                #expect(b?.frameLength == 4)
                #expect(b?.floatChannelData?[0][0] == 0.1 && b?.floatChannelData?[0][1] == 0.2)
                // Only the microphone there: nothing, rather than the microphone as the other side.
                list.count = 1
                #expect(TapStreams.tapped(in: list.unsafePointer, format: stereo) == nil)
            }
        }
    }
}
