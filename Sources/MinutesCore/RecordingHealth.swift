import Foundation

/// Watches one side of a recording for its sound stopping altogether. A quiet room still delivers audio,
/// so nothing arriving for a while means the capture is broken, not that nobody is talking.
public struct SideWatch: Sendable {
    public enum Change: Equatable, Sendable {
        /// No audio since this moment.
        case stopped(since: Date)
        /// Audio is back after missing this stretch.
        case recovered(from: Date, to: Date)
    }

    /// Longer than switching to headphones takes, so an ordinary switch stays quiet.
    public static let patience: TimeInterval = 8
    private var baseline: Date
    private var stoppedSince: Date?

    public init(from start: Date) { baseline = start }

    /// Recording (re)started at this moment, for example after a pause.
    public mutating func reset(_ now: Date) {
        baseline = now
        stoppedSince = nil
    }

    /// `lastAudio`: when audio last arrived, if ever.
    public mutating func observe(lastAudio: Date?, now: Date) -> Change? {
        let last = max(lastAudio ?? baseline, baseline)
        if let since = stoppedSince {
            guard last > since else { return nil }
            stoppedSince = nil
            return .recovered(from: since, to: last)
        }
        guard now.timeIntervalSince(last) >= Self.patience else { return nil }
        stoppedSince = last
        return .stopped(since: last)
    }
}

/// What one side of a recording is picking up right now.
public enum SoundState: Sendable, Equatable {
    /// Sound in the last few seconds.
    case hearing
    /// Recording, but there's nothing to hear.
    case quiet
    /// Nothing is being recorded: no permission, or the audio stopped arriving.
    case missing
}

public enum SoundLevel {
    /// Meter levels run from 0 (−60 dB) to 1. A quiet room sits around 0.1, speech around 0.5.
    static let floor: Float = 0.2
    static let loud: Float = 0.7

    public static func isSound(_ level: Float) -> Bool { level > floor }

    /// How far up a meter with `steps` steps this is: 0 only when there's nothing to hear.
    public static func step(_ level: Float, of steps: Int) -> Int {
        guard isSound(level) else { return 0 }
        return max(1, min(steps, Int(((level - floor) / (loud - floor) * Float(steps)).rounded())))
    }

    /// The words for the menu bar when a side is not being recorded; nil when both are. Short, because macOS
    /// hides menu bar items that do not fit beside the notch.
    public static func problem(_ states: [Speaker: SoundState]) -> String? {
        switch (states[.me] == .missing, states[.them] == .missing) {
        case (true, true): "No sound"
        case (true, false): "No mic"
        case (false, true): "No Mac audio"
        case (false, false): nil
        }
    }
}

/// Puts a transcript together from the two sides' lines, in any order they arrive.
public enum TranscriptMerge {
    /// Adds a line in time order, leaving out the microphone's copy of what the speakers played (see
    /// `EchoFilter`). Either side of an echo can arrive first. Returns whether anything changed.
    @discardableResult
    public static func insert(_ segment: Segment, into segments: inout [Segment]) -> Bool {
        let near = segments.filter { abs($0.start - segment.start) < 30 }
        if segment.speaker == .me, EchoFilter.isEcho(segment, of: near) { return false }
        if segment.speaker == .them {
            let context = near + [segment]
            segments.removeAll { $0.speaker == .me && abs($0.start - segment.start) < 30 && EchoFilter.isEcho($0, of: context) }
        }
        let i = segments.firstIndex { $0.start > segment.start } ?? segments.endIndex
        segments.insert(segment, at: i)
        return true
    }
}
