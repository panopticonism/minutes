import AVFoundation

/// Captures the default microphone. With echo cancellation on, macOS's voice processing removes what the
/// speakers play from the mic signal, so the other side isn't transcribed twice when you're not on headphones.
final class MicCapture {
    private var engine = AVAudioEngine()
    private(set) var echoCancellationActive = false

    func start(echoCancellation: Bool, handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        if echoCancellation {
            do {
                try startEngine(voiceProcessing: true, handler: handler)
                echoCancellationActive = true
                return
            } catch {
                NSLog("Minutes: echo cancellation unavailable (\(error.localizedDescription)); recording the mic without it")
                teardown()
                engine = AVAudioEngine()
            }
        }
        try startEngine(voiceProcessing: false, handler: handler)
    }

    private func startEngine(voiceProcessing: Bool, handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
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
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            if let mono = AudioUtil.monoCopy(of: buffer) { handler(mono) }
        }
        engine.prepare()
        try engine.start()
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

enum CaptureError: LocalizedError {
    case noMicrophone
    case coreAudio(String, OSStatus)
    case badFormat

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "No microphone is available."
        case .coreAudio(let what, let status): "Couldn't \(what) (Core Audio error \(status))."
        case .badFormat: "The system audio format isn't supported."
        }
    }
}
