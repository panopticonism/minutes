import Foundation

/// Runs `work` and waits for it at most `limit`. Nil when time ran out: the work is then cancelled but not
/// waited for, so something that never returns (and ignores being cancelled) can't hold up the caller.
public func withDeadline<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T) async -> T? {
    await withCheckedContinuation { continuation in
        let answer = FirstAnswer(continuation)
        let running = Task { answer.give(await work()) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            if answer.give(nil) { running.cancel() }
        }
        Task {
            await running.value
            timer.cancel()
        }
    }
}

private final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T?, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<T?, Never>) { self.continuation = continuation }

    @discardableResult
    func give(_ value: T?) -> Bool {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
        return waiting != nil
    }
}
