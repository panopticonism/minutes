import AVFoundation
import MinutesCore
import Observation
import SwiftUI

/// Plays a meeting's kept audio: me.m4a and them.m4a together, in step, as one conversation.
/// Times are on the meeting's clock (as in the transcript). Each side's file starts a little after the
/// meeting does (`Meeting.audioOffsets`), so each track is started at its own place.
@MainActor
@Observable
final class MeetingPlayer {
    private struct Track {
        let player: AVAudioPlayer
        /// Where the file starts on the meeting's clock.
        let offset: TimeInterval
    }

    private var tracks: [Track] = []
    private(set) var isPlaying = false
    private(set) var duration: TimeInterval = 0
    var currentTime: TimeInterval = 0
    /// Playback speed, kept between meetings.
    var rate: Float = MeetingPlayer.savedRate {
        didSet {
            if isPlaying { anchor(oldRate: oldValue) }
            tracks.forEach { $0.player.rate = rate }
            UserDefaults.standard.set(rate, forKey: "playbackRate")
        }
    }
    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    private static var savedRate: Float {
        let r = UserDefaults.standard.float(forKey: "playbackRate")
        return rates.contains(r) ? r : 1
    }
    @ObservationIgnored private var timer: Timer?
    /// The meeting time and device time playback last started from; the position is worked out from these.
    @ObservationIgnored private var anchorTime: TimeInterval = 0
    @ObservationIgnored private var anchorDevice: TimeInterval = 0

    init?(store: MeetingStore, meeting: Meeting) {
        tracks = Speaker.allCases.compactMap { s in
            guard let url = try? store.audioURL(for: meeting.id, speaker: s),
                  FileManager.default.fileExists(atPath: url.path),
                  let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
            return Track(player: player, offset: max(0, meeting.meetingTime(0, speaker: s)))
        }
        guard !tracks.isEmpty else { return nil }
        for t in tracks {
            t.player.enableRate = true
            t.player.rate = rate
            t.player.prepareToPlay()
        }
        duration = tracks.map { $0.offset + $0.player.duration }.max() ?? 0
    }

    private var deviceNow: TimeInterval { tracks.first?.player.deviceCurrentTime ?? 0 }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        if currentTime >= duration - 0.05 { currentTime = 0 }
        // Start every track against the same moment of the device clock so the two sides stay in step;
        // a track whose file starts later than this point starts that much later.
        let start = deviceNow + 0.05
        for t in tracks {
            let fileTime = currentTime - t.offset
            guard fileTime < t.player.duration else { continue }
            t.player.currentTime = max(0, fileTime)
            t.player.play(atTime: start + max(0, -fileTime) / Double(rate))
        }
        anchorTime = currentTime
        anchorDevice = start
        isPlaying = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func pause() {
        if isPlaying { currentTime = position }
        tracks.forEach { $0.player.pause() }
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    func seek(to t: TimeInterval) {
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        currentTime = max(0, min(t, duration))
        if wasPlaying { play() }
    }

    private var position: TimeInterval { position(at: rate) }

    private func position(at rate: Float) -> TimeInterval {
        min(duration, anchorTime + max(0, deviceNow - anchorDevice) * Double(rate))
    }

    /// Re-bases the position when the speed changes, so the time played so far counts at the old speed.
    private func anchor(oldRate: Float) {
        anchorTime = position(at: oldRate)
        anchorDevice = deviceNow
    }

    private func tick() {
        currentTime = position
        if currentTime >= duration - 0.05 {
            pause()
            currentTime = duration
        }
    }

    func stop() { pause() }
}

struct AudioPlayerBar: View {
    @Bindable var player: MeetingPlayer
    @State private var scrubbing: TimeInterval?

    static func label(_ rate: Float) -> String {
        rate == rate.rounded() ? "\(Int(rate))×" : "\(String(format: "%g", rate))×"
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 16)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.space, modifiers: [.option])
            .help(player.isPlaying ? "Pause (⌥Space)" : "Play the recording (⌥Space)")
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Text(TranscriptFormatter.timestamp(scrubbing ?? player.currentTime))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Palette.inkSecondary)
                .frame(minWidth: 38, alignment: .trailing)
            Slider(value: Binding(get: { scrubbing ?? player.currentTime }, set: { scrubbing = $0 }),
                   in: 0...max(player.duration, 1)) { editing in
                if !editing, let t = scrubbing { player.seek(to: t); scrubbing = nil }
            }
            .controlSize(.small)
            .accessibilityLabel("Position")
            Text(TranscriptFormatter.timestamp(player.duration))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Palette.inkTertiary)
            Menu {
                Picker("Speed", selection: $player.rate) {
                    ForEach(MeetingPlayer.rates, id: \.self) { Text(Self.label($0)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(Self.label(player.rate))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(player.rate == 1 ? Palette.inkSecondary : Palette.accent)
            .help("Playback speed")
            .accessibilityLabel("Playback speed, \(Self.label(player.rate))")
        }
        .frame(maxWidth: 560)
    }
}
