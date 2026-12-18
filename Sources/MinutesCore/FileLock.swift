import Foundation

/// A lock another process can see, held for as long as this object lives. macOS lets go of it when the
/// process ends for any reason, so a crash never leaves one behind.
public final class FileLock {
    private let descriptor: Int32

    /// Nil when someone else holds it (or, with `wait`, only when the file can't be opened).
    public init?(_ url: URL, wait: Bool = false) {
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | (wait ? 0 : LOCK_NB)) == 0 else {
            close(fd)
            return nil
        }
        descriptor = fd
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
