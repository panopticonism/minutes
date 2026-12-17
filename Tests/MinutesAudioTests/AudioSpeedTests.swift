import AVFoundation
import Testing
@testable import MinutesAudio

@Suite struct AudioSpeedTests {
    @Test func aWholeCallSavedTooFastIsRecognised() {
        // The reported call: 7:12 of audio for a 21:39 meeting, from a 16 kHz headset.
        #expect(AudioSpeed.likelyRate(stated: 48_000, fileSeconds: 432, meetingSeconds: 1299) == 16_000)
        #expect(AudioSpeed.likelyRate(stated: 48_000, fileSeconds: 600, meetingSeconds: 1200) == 24_000)
    }

    @Test func otherLengthsAreLeftAlone() {
        #expect(AudioSpeed.likelyRate(stated: 48_000, fileSeconds: 1298, meetingSeconds: 1299) == nil) // right already
        #expect(AudioSpeed.likelyRate(stated: 48_000, fileSeconds: 520, meetingSeconds: 1299) == nil)  // stopped early
        #expect(AudioSpeed.likelyRate(stated: 48_000, fileSeconds: 1, meetingSeconds: 3) == nil)       // too short to tell
    }

    @Test func rewritingRestoresLengthAndPitch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fast = dir.appendingPathComponent("fast.m4a"), fixed = dir.appendingPathComponent("fixed.m4a")
        // Two seconds of a 1320 Hz tone at 48 kHz: really six seconds of 440 Hz at 16 kHz.
        let f = SteadyTrack().format
        let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 96_000)!
        b.frameLength = 96_000
        for i in 0..<96_000 { b.floatChannelData![0][i] = sinf(Float(i) * 2 * .pi * 1320 / 48_000) * 0.5 }
        let w = try AVAudioFile(forWriting: fast, settings: SteadyTrack.fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try w.write(from: b)
        w.close()

        try AudioSpeed.rewrite(fast, recordedAt: 16_000, to: fixed)
        let r = try AVAudioFile(forReading: fixed)
        #expect(abs(Double(r.length) / 48_000 - 6) < 0.1)
        r.framePosition = 96_000
        let middle = AVAudioPCMBuffer(pcmFormat: r.processingFormat, frameCapacity: 48_000)!
        try r.read(into: middle, frameCount: 48_000)
        let p = middle.floatChannelData![0]
        let crossings = (1..<Int(middle.frameLength)).count { (p[$0] >= 0) != (p[$0 - 1] >= 0) }
        #expect((870...890).contains(crossings)) // 440 Hz for a second
    }
}
