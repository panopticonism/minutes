import Foundation

extension MeetingStore {
    /// Claims a meeting for recording, or for tidying up after one that was cut off. Nil while another copy
    /// of Minutes is recording it.
    public func recordingLock(for id: String) -> FileLock? {
        (try? folder(for: id)).flatMap { FileLock($0.appendingPathComponent("recording.lock")) }
    }

    public func removeRecordingLock(for id: String) {
        if let url = try? folder(for: id).appendingPathComponent("recording.lock") { try? FileManager.default.removeItem(at: url) }
    }

    /// Meetings whose recording was cut off (a crash, a forced quit, the Mac going off), or whose audio
    /// wasn't put in its final format. Includes one being recorded right now: check `recordingLock`.
    public func interrupted() -> [Meeting] {
        meetings().filter { $0.endedAt == nil || !liveAudioFiles(for: $0.id).isEmpty }
    }

    /// Ends a meeting whose recording was cut off, as long as what was saved of it lasts. `audio` is how many
    /// seconds each side's audio has. Returns nil, changing nothing, when nothing at all was recorded; audio
    /// that's there but can't be read counts as something.
    public func closeInterrupted(id: String, audio: [Speaker: TimeInterval], warning: String) throws -> Meeting? {
        guard let m = meeting(id: id) else { throw StoreError.notFound(id) }
        let lines = transcript(id: id)
        let heard = audio.filter { $0.value > 0 }
        guard !lines.isEmpty || !heard.isEmpty
                || holdsUnreadAudio(id) && heard.isEmpty
                || !notes(id: id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let length = max(lines.map(\.end).max() ?? 0, heard.map { m.meetingTime($0.value, speaker: $0.key) }.max() ?? 0)
        return try updateMeeting(id: id) {
            $0.endedAt = $0.startedAt.addingTimeInterval($0.pausedFor + length)
            if !$0.warnings.contains(warning) { $0.warnings.append(warning) }
        }
    }

    private func holdsUnreadAudio(_ id: String) -> Bool {
        (liveAudioFiles(for: id).map(\.value) + audioFiles(for: id).map(\.value)).contains {
            ((try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int) ?? 0) > 0
        }
    }

    // MARK: Lines left out as echoes

    private func echoesURL(_ id: String) throws -> URL { try folder(for: id).appendingPathComponent("echoes.json") }

    /// Microphone lines left out of the transcript because they repeated what the speakers played.
    public func echoes(id: String) -> [Segment] {
        guard let url = try? echoesURL(id), let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decoder.decode([Segment].self, from: data)) ?? []
    }

    public func saveEchoes(_ echoes: [Segment], id: String) throws {
        let url = try echoesURL(id)
        if echoes.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } else {
            try write(Self.encoder.encode(echoes), to: url)
        }
    }

    /// Puts them back in the transcript.
    public func restoreEchoes(id: String) throws {
        try saveTranscript(TranscriptMerge.restoring(echoes(id: id), to: transcript(id: id)), id: id)
        try saveEchoes([], id: id)
    }
}
