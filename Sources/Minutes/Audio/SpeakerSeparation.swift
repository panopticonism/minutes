import CoreML
import FluidAudio
import Foundation
import MinutesCore

/// Tells apart the people on the other side of a call, on this Mac, from the saved "them" audio.
///
/// Uses FluidAudio's offline diarizer with models bundled in the app (Contents/Resources/SpeakerModels).
/// The models are loaded straight from the bundle, never through FluidAudio's own loader, which would
/// download missing files: Minutes makes no network request here.
enum SpeakerSeparation {
    enum Failure: LocalizedError {
        case modelsMissing
        case noAudio
        case badParameters

        var errorDescription: String? {
            switch self {
            case .modelsMissing: "This copy of Minutes was built without the speaker models."
            case .noAudio: "There's no saved audio of the other side for this meeting. Speakers can only be told apart when audio is kept."
            case .badParameters: "The speaker models' parameters couldn't be read."
            }
        }
    }

    static var modelsURL: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("SpeakerModels", isDirectory: true),
              FileManager.default.fileExists(atPath: url.appendingPathComponent("Embedding.mlmodelc").path)
        else { return nil }
        return url
    }

    static var isAvailable: Bool { modelsURL != nil }

    /// Who spoke when in this audio file, and each speaker's voice embedding (speaker id → 256 numbers).
    static func turns(in audio: URL) async throws -> (turns: [SpeakerTurn], voices: [String: [Float]]) {
        guard let dir = modelsURL else { throw Failure.modelsMissing }
        guard FileManager.default.fileExists(atPath: audio.path) else { throw Failure.noAudio }
        let models = try loadModels(from: dir)
        let manager = OfflineDiarizerManager(config: .default)
        manager.initialize(models: models)
        let result = try await manager.process(audio)
        let turns = result.segments.map {
            SpeakerTurn(start: TimeInterval($0.startTimeSeconds), end: TimeInterval($0.endTimeSeconds), speaker: $0.speakerId)
        }
        return (turns, result.speakerDatabase ?? [:])
    }

    private static func loadModels(from dir: URL) throws -> OfflineDiarizerModels {
        let started = Date()
        func model(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
            let config = MLModelConfiguration()
            config.computeUnits = units
            return try MLModel(contentsOf: dir.appendingPathComponent(name), configuration: config)
        }
        return OfflineDiarizerModels(
            segmentationModel: try model(ModelNames.OfflineDiarizer.segmentationFile, .all),
            // FluidAudio runs the filter bank on the CPU: it's faster there.
            fbankModel: try model(ModelNames.OfflineDiarizer.fbankFile, .cpuOnly),
            embeddingModel: try model(ModelNames.OfflineDiarizer.embeddingFile, .all),
            pldaRhoModel: try model(ModelNames.OfflineDiarizer.pldaRhoFile, .all),
            pldaPsi: try pldaPsi(dir.appendingPathComponent(ModelNames.OfflineDiarizer.pldaParameters)),
            compilationDuration: Date().timeIntervalSince(started))
    }

    /// The PLDA "psi" vector: base64 float32 in plda-parameters.json (same format FluidAudio reads).
    private static func pldaPsi(_ url: URL) throws -> [Double] {
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let tensors = root["tensors"] as? [String: Any],
              let psi = tensors["psi"] as? [String: Any],
              let base64 = psi["data_base64"] as? String,
              let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              data.count >= MemoryLayout<Float>.size
        else { throw Failure.badParameters }
        var floats = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.size)
        _ = floats.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return floats.map(Double.init)
    }
}
