import AVFoundation

/// What turns a side's audio into text.
public protocol SpeechSink: AnyObject {
    func append(_ buffer: AVAudioPCMBuffer)
}

/// Passes a side's audio on to its transcriber, holding on to the part that isn't text yet. When a
/// transcriber fails, the one that takes over gets that part again, so nothing said meanwhile is missed.
/// Times are seconds into the side's track. Use from one queue.
public final class SpeechFeed {
    private var sink: SpeechSink?
    private var held: [(start: TimeInterval, buffer: AVAudioPCMBuffer)] = []
    private let limit: TimeInterval
    /// How much audio there has been.
    public private(set) var seconds: TimeInterval = 0
    /// Audio that had to be let go while nothing was transcribing it.
    public private(set) var lost: TimeInterval = 0

    /// `limit`: how much to hold at most. Two minutes take about 23 MB.
    public init(sink: SpeechSink?, limit: TimeInterval = 120) {
        self.sink = sink
        self.limit = limit
    }

    public var isConnected: Bool { sink != nil }

    public func add(_ buffer: AVAudioPCMBuffer) {
        held.append((seconds, buffer))
        seconds += Self.length(buffer)
        while let first = held.first, seconds - first.start > limit { letGo(of: first.buffer) }
        sink?.append(buffer)
    }

    /// Everything up to here is text now (or had no words in it).
    public func settled(until time: TimeInterval) {
        let keep = held.firstIndex { $0.start + Self.length($0.buffer) > time + 0.001 } ?? held.count
        held.removeFirst(keep)
    }

    /// The transcriber failed: hold the audio until there's another.
    public func disconnect() { sink = nil }

    public func withSink(_ use: (SpeechSink) -> Void) { if let sink { use(sink) } }

    /// Where in the track a transcriber connected now would start.
    public func nextStart(replay: Bool) -> TimeInterval { replay ? held.first?.start ?? seconds : seconds }

    /// Goes on with another transcriber, at `nextStart`. `replay` false skips what was held: after several
    /// failures it may be that very audio the transcriber can't take.
    public func connect(_ new: SpeechSink, replay: Bool) {
        sink = nil
        if !replay { while let first = held.first { letGo(of: first.buffer) } }
        sink = new
        for piece in held { new.append(piece.buffer) }
    }

    private func letGo(of buffer: AVAudioPCMBuffer) {
        held.removeFirst()
        if sink == nil { lost += Self.length(buffer) }
    }

    private static func length(_ b: AVAudioPCMBuffer) -> TimeInterval { Double(b.frameLength) / b.format.sampleRate }
}
