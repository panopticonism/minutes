import Foundation

/// A voice you've named: a few speaker embeddings (256 numbers each, from the speaker model) taken
/// from meetings where you named that speaker. Used to label the same voice in later meetings.
///
/// Voiceprints stay on this Mac in `voices.json` (owner-only). No AI tool reads them.
public struct Voiceprint: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var samples: [[Float]]
    public var updatedAt: Date

    public init(id: String = UUID().uuidString.lowercased(), name: String, samples: [[Float]], updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.samples = samples
        self.updatedAt = updatedAt
    }

    /// Kept per voice; the oldest go first.
    public static let maxSamples = 12
}

public enum VoiceMatch {
    /// How alike two voices must be (cosine similarity of embeddings) to count as the same person.
    public static let threshold: Float = 0.6
    /// …and how far ahead of the next-best voice, so two similar voices aren't confused.
    public static let margin: Float = 0.08

    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }

    /// How alike a voice is to a voiceprint: its closest sample.
    public static func similarity(_ embedding: [Float], to print: Voiceprint) -> Float {
        print.samples.map { cosine(embedding, $0) }.max() ?? 0
    }

    /// Names for a meeting's voices (voice key → embedding), each name used at most once.
    /// Pairs are taken most-alike first; a voice is only named when it clears the threshold
    /// and is clearly closer to that person than to anyone else.
    public static func names(for voices: [String: [Float]], from prints: [Voiceprint]) -> [String: String] {
        var candidates: [(key: String, name: String, score: Float)] = []
        for (key, embedding) in voices {
            let scored = prints.map { (name: $0.name, score: similarity(embedding, to: $0)) }.sorted { $0.score > $1.score }
            guard let best = scored.first, best.score >= threshold else { continue }
            let runnerUp = scored.dropFirst().first?.score ?? 0
            guard best.score - runnerUp >= margin else { continue }
            candidates.append((key, best.name, best.score))
        }
        var out: [String: String] = [:]
        var usedNames = Set<String>()
        for c in candidates.sorted(by: { $0.score > $1.score }) where out[c.key] == nil && !usedNames.contains(c.name) {
            out[c.key] = c.name
            usedNames.insert(c.name)
        }
        return out
    }
}

extension MeetingStore {
    public var voicesURL: URL { root.appendingPathComponent("voices.json") }

    public func voiceprints() -> [Voiceprint] { (try? readVoiceprints()) ?? [] }

    /// Throws when there is a list but it can't be read, so it's never replaced by a shorter one.
    private func readVoiceprints() throws -> [Voiceprint] {
        do {
            return try Self.decoder.decode([Voiceprint].self, from: Data(contentsOf: voicesURL))
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch CocoaError.fileReadNoSuchFile { return [] }
        catch { throw StoreError.voicesUnreadable }
    }

    public func saveVoiceprints(_ prints: [Voiceprint]) throws {
        try ensureDirectories()
        try write(Self.encoder.encode(prints), to: voicesURL)
    }

    /// Adds a sample of `name`'s voice, to the voiceprint with that name (any case) or a new one.
    public func learnVoice(_ name: String, sample: [Float]) throws {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !sample.isEmpty else { return }
        var prints = try readVoiceprints()
        if let i = prints.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(n) == .orderedSame }) {
            // The same recording named twice adds nothing new.
            if !prints[i].samples.contains(sample) { prints[i].samples.append(sample) }
            prints[i].samples = Array(prints[i].samples.suffix(Voiceprint.maxSamples))
            prints[i].updatedAt = Date()
        } else {
            prints.append(Voiceprint(name: n, samples: [sample]))
        }
        try saveVoiceprints(prints)
    }

    public func forgetVoice(id: String) throws {
        try saveVoiceprints(readVoiceprints().filter { $0.id != id })
    }

    // Each meeting keeps the embedding of every voice found on the other side (`speakers.json`,
    // voice key → embedding), so naming a speaker later can teach Minutes that voice.

    public func speakerEmbeddings(id: String) -> [String: [Float]] {
        guard let url = try? folder(for: id).appendingPathComponent("speakers.json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? Self.decoder.decode([String: [Float]].self, from: data)) ?? [:]
    }

    public func saveSpeakerEmbeddings(_ embeddings: [String: [Float]], id: String) throws {
        try write(Self.encoder.encode(embeddings), to: folder(for: id).appendingPathComponent("speakers.json"))
    }
}
