import AVFoundation
import MinutesCore
import CoreAudio
import os

/// Captures the default microphone. With echo cancellation on, macOS's voice processing removes what the
/// speakers play from the mic signal, so the other side isn't transcribed twice when you're not on headphones.
final class MicCapture {
    private var engine = AVAudioEngine()
    private(set) var echoCancellationActive = false
    private var device: AudioObjectID?
    /// When sound last arrived (or capture started), to notice a microphone that went quiet altogether.
    private let lastSound = OSAllocatedUnfairLock(initialState: Date())
    private let heard = OSAllocatedUnfairLock(initialState: false)
    /// Whether this capture has delivered any audio.
    var hasHeard: Bool { heard.withLock { $0 } }

    /// The microphone changed or stopped, so this capture no longer records the right thing (or anything).
    /// The audio engine stops itself when its device or that device's format changes, and doesn't start again.
    /// Nil while all is well, otherwise what happened.
    var staleReason: String? {
        guard let now = AudioDevices.defaultInput else { return "no input device" }
        if now != device { return "the input changed" }
        if !engine.isRunning { return "the audio engine stopped" }
        return Date().timeIntervalSince(lastSound.withLock { $0 }) > 4 ? "nothing arrived for 4 s" : nil
    }

    func start(echoCancellation: Bool, handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        if echoCancellation {
            do {
                try startEngine(voiceProcessing: true, handler: handler)
                echoCancellationActive = true
                return
            } catch {
                Log.problem(.audio, "echo cancellation is unavailable, recording the microphone without it", error)
                teardown()
                engine = AVAudioEngine()
            }
        }
        try startEngine(voiceProcessing: false, handler: handler)
    }

    private func startEngine(voiceProcessing: Bool, handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        device = AudioDevices.defaultInput
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Don't turn down the meeting app while we listen.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            // Voice processing wants the output side of the engine wired up too.
            _ = engine.mainMixerNode
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noMicrophone }
        // No format given: a headset may change rate between reading it and tapping, and a mismatch crashes.
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [lastSound, heard] buffer, _ in
            heard.withLock { $0 = true }
            lastSound.withLock { $0 = Date() }
            if let mono = AudioUtil.monoCopy(of: buffer) { handler(mono) }
        }
        engine.prepare()
        try engine.start()
        lastSound.withLock { $0 = Date() }
    }

    func stop() { teardown() }

    private func teardown() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if echoCancellationActive || engine.inputNode.isVoiceProcessingEnabled {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        }
    }
}

enum CaptureError: LoggableError {
    case noMicrophone
    case noOutput
    case coreAudio(String, OSStatus)
    case badFormat

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "No microphone is available."
        case .noOutput: "No sound output is available."
        case .coreAudio(let what, let status): "Couldn't \(what) (Core Audio error \(status))."
        case .badFormat: "The system audio format isn't supported."
        }
    }
}
