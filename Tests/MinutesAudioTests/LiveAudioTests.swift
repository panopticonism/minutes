import AVFoundation
import Testing
@testable import MinutesAudio

private func tenth(hz: Double, from sample: Int = 0) -> AVAudioPCMBuffer {
    let b = AVAudioPCMBuffer(pcmFormat: SteadyTrack().format, frameCapacity: 4800)!
    b.frameLength = 4800
    for i in 0..<4800 { b.floatChannelData![0][i] = Float(0.4 * sin(2 * .pi * hz * Double(sample + i) / 48_000)) }
    return b
}

private func pitch(_ url: URL, at seconds: Double) throws -> Double {
    let f = try AVAudioFile(forReading: url)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 48_000)!
    f.framePosition = AVAudioFramePosition(seconds * 48_000)
    try f.read(into: b, frameCount: 48_000)
    let p = b.floatChannelData![0]
    return Double((1..<Int(b.frameLength)).filter { (p[$0 - 1] < 0) != (p[$0] < 0) }.count) / 2
}

@Suite struct LiveAudioTests {
    private let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// 20 seconds of a 400 Hz tone that goes up to 800 Hz halfway.
    private func record(_ writer: TrackWriter) throws {
        for i in 0..<200 { try writer.write(tenth(hz: i < 100 ? 400 : 800, from: i * 4800)) }
    }

    @Test func aRecordingThatWasCutOffCanBeRecovered() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let live = dir.appendingPathComponent("me.aac"), cut = dir.appendingPathComponent("cut.aac"), final = dir.appendingPathComponent("me.m4a")
        let writer = TrackWriter(url: live)
        try record(writer)
        // What's on disk while the file is still open, with the last piece torn: as after a crash.
        let onDisk = try Data(contentsOf: live)
        try onDisk.dropLast(100).write(to: cut)
        try await LiveAudio.finish(cut, as: final)
        let length = try #require(LiveAudio.seconds(of: final))
        #expect(length > 19 && length <= 20.1)
        #expect(abs(try pitch(final, at: 5) - 400) < 5)
        #expect(abs(try pitch(final, at: 15) - 800) < 5)
        #expect(!FileManager.default.fileExists(atPath: cut.path))
        let mode = try FileManager.default.attributesOfItem(atPath: final.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        try writer.close()
    }

    @Test func aStreamThatCannotBeReadIsLeftAlone() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let live = dir.appendingPathComponent("me.aac"), final = dir.appendingPathComponent("me.m4a")
        try Data("not audio".utf8).write(to: live)
        await #expect(throws: (any Error).self) { try await LiveAudio.finish(live, as: final) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["me.aac"])
    }

    @Test func audioThatCouldNotBeWrittenIsWrittenLater() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let later = dir.appendingPathComponent("not-yet/me.aac")
        let writer = TrackWriter(url: later)
        for _ in 0..<25 { #expect(throws: (any Error).self) { try writer.write(tenth(hz: 400)) } }
        try FileManager.default.createDirectory(at: later.deletingLastPathComponent(), withIntermediateDirectories: true)
        var failed = 0
        for i in 0..<30 { do { try writer.write(tenth(hz: 800, from: i * 4800)) } catch { failed += 1 } }
        #expect(failed < 20) // it tries again every two seconds
        try writer.close()
        #expect(abs(try #require(LiveAudio.seconds(of: later)) - 5.5) < 0.1)
        #expect(abs(try pitch(later, at: 1) - 400) < 5)
        #expect(abs(try pitch(later, at: 4) - 800) < 5)
        let mode = try FileManager.default.attributesOfItem(atPath: later.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func itStopsHoldingAudioAtSomePoint() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let never = dir.appendingPathComponent("missing/me.aac")
        let writer = TrackWriter(url: never, limit: 8_000)
        for _ in 0..<100 { #expect(throws: (any Error).self) { try writer.write(tenth(hz: 400)) } }
        // What it had until then is still written, and the loss is reported.
        try FileManager.default.createDirectory(at: never.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(throws: TrackWriter.Failure.self) { try writer.close() }
        let kept = try #require(LiveAudio.seconds(of: never))
        #expect(kept > 0.5 && kept < 9, "\(kept)")
    }
}

@Suite struct SpeechFeedTests {
    private final class Sink: SpeechSink {
        var seconds = 0.0
        func append(_ buffer: AVAudioPCMBuffer) { seconds += Double(buffer.frameLength) / 48_000 }
    }

    private func add(_ seconds: Double, to feed: SpeechFeed) { for _ in 0..<Int((seconds * 10).rounded()) { feed.add(tenth(hz: 400)) } }

    @Test func theNextTranscriberGetsWhatWasNotTextYet() {
        let first = Sink(), second = Sink()
        let feed = SpeechFeed(sink: first)
        add(10, to: feed)
        feed.settled(until: 7)
        feed.disconnect()
        add(3, to: feed)
        #expect(abs(first.seconds - 10) < 0.01)
        #expect(abs(feed.nextStart(replay: true) - 7) < 0.11)
        feed.connect(second, replay: true)
        #expect(abs(second.seconds - 6) < 0.11)
        add(1, to: feed)
        #expect(abs(second.seconds - 7) < 0.11)
        #expect(feed.lost == 0)
    }

    @Test func whatItCannotHoldIsCounted() {
        let second = Sink()
        let feed = SpeechFeed(sink: Sink(), limit: 5)
        add(20, to: feed) // more than it holds, but all of it was passed on
        #expect(feed.lost == 0)
        feed.disconnect()
        add(8, to: feed)
        #expect(abs(feed.lost - 8) < 0.2)
        feed.connect(second, replay: false)
        #expect(second.seconds == 0)
        #expect(abs(feed.lost - 13) < 0.2)
        #expect(abs(feed.nextStart(replay: true) - 28) < 0.01)
    }
}
