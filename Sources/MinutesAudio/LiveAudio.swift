import AVFoundation

/// Audio while it's being recorded. An `.m4a` can only be opened once it has been closed, so a crash or a
/// power cut would cost the whole recording. Instead it's written as a plain AAC stream (`.aac`), where every
/// piece stands on its own, and put into an `.m4a` afterwards without encoding it again.
public enum LiveAudio {
    public enum Failure: LocalizedError {
        case incomplete
        public var errorDescription: String? { "The finished audio file was shorter than the recording." }
    }

    /// How much audio a file holds; nil when it can't be opened.
    public static func seconds(of url: URL) -> TimeInterval? {
        guard let f = try? AVAudioFile(forReading: url), f.processingFormat.sampleRate > 0 else { return nil }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    /// Puts a recorded stream into its final `.m4a`, then removes the stream. The stream is only removed once
    /// the new file is in place and as long as it should be.
    public static func finish(_ stream: URL, as final: URL) async throws {
        let fm = FileManager.default
        let partial = final.deletingPathExtension().appendingPathExtension("partial.m4a")
        try? fm.removeItem(at: partial)
        defer { try? fm.removeItem(at: partial) }
        let asset = AVURLAsset(url: stream, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try await export.export(to: partial, as: .m4a)
        guard let recorded = seconds(of: stream), let kept = seconds(of: partial), kept > recorded - 1 else { throw Failure.incomplete }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
        if fm.fileExists(atPath: final.path) { try fm.removeItem(at: final) }
        try fm.moveItem(at: partial, to: final)
        try fm.removeItem(at: stream)
    }
}

/// Writes one side's track to its stream. While that fails (a full disk), the encoded audio waits in memory
/// and is written once there's room again. Use from one queue.
///
/// `AVAudioFile` could write the same format, but after one failed write it never works again.
public final class TrackWriter {
    public enum Failure: LocalizedError {
        case noEncoder
        case tooMuchWaiting
        public var errorDescription: String? {
            switch self {
            case .noEncoder: "The audio couldn't be encoded."
            case .tooMuchWaiting: "The audio couldn't be saved for too long."
            }
        }
    }

    private let url: URL
    private let limit: Int
    private let encoder: AVAudioConverter?
    private var file: FileHandle?
    /// How much of the file is whole; a write that failed partway is cut back to this.
    private var written: UInt64 = 0
    private var waiting = Data()
    /// Seconds until the next attempt, while writing fails.
    private var pauseLeft: TimeInterval = 0
    private var problem: Error?

    /// `limit`: how many bytes may wait. The default is a little over an hour of audio.
    public init(url: URL, limit: Int = 32_000_000) {
        self.url = url
        self.limit = limit
        encoder = AVAudioFormat(settings: SteadyTrack.fileSettings).flatMap { AVAudioConverter(from: SteadyTrack().format, to: $0) }
        encoder?.bitRate = SteadyTrack.fileSettings[AVEncoderBitRateKey] as? Int ?? 64_000
    }

    /// Throws while the audio can't be written, though usually none of it is lost yet.
    public func write(_ buffer: AVAudioPCMBuffer) throws {
        // After a gap in the stream everything later would be at the wrong time, so that's where it ends.
        if let problem, case Failure.tooMuchWaiting = problem { throw problem }
        try encode(buffer)
        if problem != nil {
            pauseLeft -= Double(buffer.frameLength) / buffer.format.sampleRate
            if pauseLeft > 0 { throw problem! }
        }
        try save()
    }

    /// Writes what's left and closes the file. Throws when the end of the audio is lost.
    public func close() throws {
        defer {
            try? file?.close()
            file = nil
        }
        if problem == nil || !waiting.isEmpty { try encode(nil) }
        try save()
        if let problem { throw problem }
    }

    private func save() throws {
        do {
            let file = try self.file ?? open()
            if !waiting.isEmpty {
                try file.write(contentsOf: waiting)
                written += UInt64(waiting.count)
                waiting = Data()
            }
            if let problem, case Failure.tooMuchWaiting = problem { return }
            problem = nil
        } catch {
            try? file?.truncate(atOffset: written)
            if waiting.count > limit { problem = Failure.tooMuchWaiting } else { problem = error }
            pauseLeft = 2
            throw problem!
        }
    }

    private func open() throws -> FileHandle {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        file = f
        return f
    }

    /// Adds the buffer to what's waiting, as AAC. Nil: that was all, so also what the encoder still holds.
    private func encode(_ buffer: AVAudioPCMBuffer?) throws {
        guard let encoder else { throw Failure.noEncoder }
        var next = buffer
        while true {
            let out = AVAudioCompressedBuffer(format: encoder.outputFormat, packetCapacity: 16, maximumPacketSize: encoder.maximumOutputPacketSize)
            var failure: NSError?
            let status = encoder.convert(to: out, error: &failure) { _, state in
                defer { next = nil }
                state.pointee = next != nil ? .haveData : buffer == nil ? .endOfStream : .noDataNow
                return next
            }
            if status == .error { throw failure ?? Failure.noEncoder }
            for i in 0..<Int(out.packetCount) {
                guard let packet = out.packetDescriptions?[i] else { continue }
                let size = Int(packet.mDataByteSize)
                waiting.append(contentsOf: Self.header(size: size))
                waiting.append(out.data.advanced(by: Int(packet.mStartOffset)).assumingMemoryBound(to: UInt8.self), count: size)
            }
            if status != .haveData || out.packetCount == 0 { return }
        }
    }

    /// What goes before every piece in an ADTS stream: AAC-LC, 48 kHz, mono, and the piece's length.
    private static func header(size: Int) -> [UInt8] {
        let n = size + 7
        return [0xFF, 0xF1, 0x4C, 0x40 | UInt8(n >> 11), UInt8((n >> 3) & 0xFF), UInt8((n & 7) << 5) | 0x1F, 0xFC]
    }
}
