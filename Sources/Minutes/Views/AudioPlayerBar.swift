import AVFoundation
import MinutesCore
import Observation
import SwiftUI

/// Plays a meeting's kept audio: me.m4a and them.m4a together, in step, as one conversation.
@MainActor
@Observable
final class MeetingPlayer {
    private var players: [AVAudioPlayer] = []
    private(set) var isPlaying = false
    private(set) var duration: TimeInterval = 0
    var currentTime: TimeInterval = 0
    @ObservationIgnored private var timer: Timer?

    init?(store: MeetingStore, meetingID: String) {
        players = Speaker.allCases.compactMap { s in
            guard let url = try? store.audioURL(for: meetingID, speaker: s),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try? AVAudioPlayer(contentsOf: url)
        }
        guard !players.isEmpty else { return nil }
        players.forEach { $0.prepareToPlay() }
        duration = players.map(\.duration).max() ?? 0
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        if currentTime >= duration - 0.05 { currentTime = 0 }
        // Start every track at the same moment so the two sides stay in step.
        let start = (players.first?.deviceCurrentTime ?? 0) + 0.05
        for p in players {
            p.currentTime = min(currentTime, p.duration)
            if currentTime < p.duration { p.play(atTime: start) }
        }
        isPlaying = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func pause() {
        players.forEach { $0.pause() }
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

    private func tick() {
        currentTime = players.map(\.currentTime).max() ?? currentTime
        if !players.contains(where: \.isPlaying) {
            pause()
            if currentTime < 0.1 || currentTime >= duration - 0.3 { currentTime = duration }
        }
    }

    func stop() { pause() }
}

struct AudioPlayerBar: View {
    @Bindable var player: MeetingPlayer
    @State private var scrubbing: TimeInterval?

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
        }
        .frame(maxWidth: 560)
    }
}
