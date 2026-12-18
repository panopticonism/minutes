import Foundation
import MinutesCore

/// Headless recording for testing: `Minutes --selftest-record 15`. Add `--restart` to set both sides up
/// again a third and two thirds of the way through, as switching to headphones and back does.
/// Set MINUTES_DATA_DIR to keep test meetings out of the real library.
enum SelfTest {
    /// `Minutes --selftest-chapters <meeting id>`: makes that meeting's chapters, prints them, saves nothing.
    static func chapters(id: String) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            let store = MeetingStore()
            guard let m = store.meeting(id: id) else { print("No meeting \(id)"); exit(1) }
            if let why = ChapterMaker.unavailableReason { print(why); exit(1) }
            let segments = store.transcript(id: id)
            let clock = ContinuousClock.now
            do {
                let chapters = try await ChapterMaker.chapters(for: segments, names: m.speakerNamer(for: segments)) { _ in }
                for c in chapters { print("\(TranscriptFormatter.timestamp(c.start))  \(c.title)") }
                print("Took \(ContinuousClock.now - clock)")
                exit(0)
            } catch {
                print("Failed: \(error)")
                exit(1)
            }
        }
        dispatchMain()
    }

    /// `Minutes --selftest-transcribe <meeting id>`: transcribes that meeting's saved audio, prints it, saves nothing.
    static func transcribe(id: String) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            let store = MeetingStore()
            guard let m = store.meeting(id: id) else { print("No meeting \(id)"); exit(1) }
            let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: workspace) }
            do {
                try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
                let r = try await AudioTranscription.run(meeting: m, files: store.audioFiles(for: id), workspace: workspace,
                                                         locale: Locale(identifier: m.locale ?? "en-US")) { _ in }
                print("Repaired: \(r.repaired.keys.map(\.label).sorted())")
                print(TranscriptFormatter.transcriptText(r.segments))
                try? FileManager.default.removeItem(at: workspace)
                exit(0)
            } catch { print("Failed: \(error)"); exit(1) }
        }
        dispatchMain()
    }

    static func run(seconds: Double) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            let store = MeetingStore()
            do {
                let meeting = try store.createMeeting(title: "Self-test")
                let session = RecordingSession(store: store, meeting: meeting)
                print("Recording \(Int(seconds))s into \(try store.folder(for: meeting.id).path)")
                try await session.start(prefs: .current())
                print("Sources: \(session.activeSources.map(\.label).sorted().joined(separator: ", "))")
                if CommandLine.arguments.contains("--restart") {
                    for _ in 0..<2 {
                        try await Task.sleep(for: .seconds(seconds / 3))
                        session.restartCaptures()
                        print("Restarted: \(session.activeSources.map(\.label).sorted().joined(separator: ", "))")
                    }
                    try await Task.sleep(for: .seconds(seconds / 3))
                } else {
                    try await Task.sleep(for: .seconds(seconds))
                }
                print("Levels: \(session.levels.map { "\($0.key.label)=\(String(format: "%.2f", $0.value))" }.sorted().joined(separator: " "))")
                await session.stop()
                for w in session.warnings { print("Warning: \(w)") }
                print("Segments: \(session.segments.count)")
                print(TranscriptFormatter.transcriptText(store.transcript(id: meeting.id)))
                Log.file.flush()
                exit(0)
            } catch {
                print("Self-test failed: \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }
}
