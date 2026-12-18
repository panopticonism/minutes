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
    /// Adds a line in time order. The microphone's copy of what the speakers played (see `EchoFilter`) goes
    /// to `echoes` instead, so it can be put back. Either side of an echo can arrive first.
    public static func insert(_ segment: Segment, into segments: inout [Segment], echoes: inout [Segment]) {
        func isNear(_ s: Segment) -> Bool { abs(s.start - segment.start) < 60 }
        if segment.speaker == .me, EchoFilter.isEcho(segment, of: segments.filter(isNear)) {
            add(segment, to: &echoes)
            return
        }
        if segment.speaker == .them {
            let context = segments.filter { isNear($0) && $0.speaker == .them } + [segment]
            let found = segments.filter { $0.speaker == .me && isNear($0) && EchoFilter.isEcho($0, of: context) }
            if !found.isEmpty {
                let ids = Set(found.map(\.id))
                segments.removeAll { ids.contains($0.id) }
                for echo in found { add(echo, to: &echoes) }
            }
        }
        add(segment, to: &segments)
    }

    /// The transcript with the lines that were taken for echoes back in their places.
    public static func restoring(_ echoes: [Segment], to segments: [Segment]) -> [Segment] {
        var all = segments
        let there = Set(segments.map(\.id))
        for echo in echoes where !there.contains(echo.id) { add(echo, to: &all) }
        return all
    }

    private static func add(_ segment: Segment, to segments: inout [Segment]) {
        segments.insert(segment, at: segments.firstIndex { $0.start > segment.start } ?? segments.endIndex)
    }
}
