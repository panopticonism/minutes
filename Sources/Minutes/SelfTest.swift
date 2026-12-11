import Foundation
import MinutesCore

/// Headless recording for testing: `Minutes --selftest-record 15`.
/// Set MINUTES_DATA_DIR to keep test meetings out of the real library.
enum SelfTest {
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
                try await Task.sleep(for: .seconds(seconds))
                print("Levels: \(session.levels.map { "\($0.key.label)=\(String(format: "%.2f", $0.value))" }.sorted().joined(separator: " "))")
                await session.stop()
                for w in session.warnings { print("Warning: \(w)") }
                print("Segments: \(session.segments.count)")
                print(TranscriptFormatter.transcriptText(store.transcript(id: meeting.id)))
                exit(0)
            } catch {
                print("Self-test failed: \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }
}
