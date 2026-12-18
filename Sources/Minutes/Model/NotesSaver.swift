import Foundation
import MinutesCore
import Observation

/// Saves the notes of finished meetings a moment after typing stops, and knows whether that worked. What
/// couldn't be saved is kept and tried again, also after another meeting is opened.
@MainActor
@Observable
final class NotesSaver {
    enum Status { case saved, saving, failed }

    /// Typed, but not on disk yet, by meeting.
    private(set) var waiting: [String: String] = [:]
    private var failed: Set<String> = []
    /// Told once when saving starts to fail.
    @ObservationIgnored var onFailure: ((Error) -> Void)?
    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let retry: Duration
    @ObservationIgnored private var task: Task<Void, Never>?

    init(store: MeetingStore, delay: Duration = .seconds(0.8), retry: Duration = .seconds(3)) {
        self.store = store
        self.delay = delay
        self.retry = retry
    }

    func status(_ id: String) -> Status { failed.contains(id) ? .failed : waiting[id] == nil ? .saved : .saving }

    /// The notes as last typed, saved or not.
    func notes(_ id: String) -> String { waiting[id] ?? store.notes(id: id) }

    func type(_ text: String, _ id: String) {
        guard text != notes(id) else { return }
        waiting[id] = text
        schedule(delay)
    }

    /// The meeting is gone.
    func forget(_ id: String) {
        waiting[id] = nil
        failed.remove(id)
    }

    /// Saves everything now. Returns whether it worked.
    @discardableResult
    func flush() -> Bool {
        task?.cancel()
        task = nil
        for (id, text) in waiting {
            do {
                try store.saveNotes(text, id: id)
                forget(id)
            } catch {
                if failed.isEmpty { onFailure?(error) }
                failed.insert(id)
            }
        }
        if !waiting.isEmpty { schedule(retry) }
        return waiting.isEmpty
    }

    private func schedule(_ delay: Duration) {
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}
