import Foundation

/// A plain-text log, one line per event, readable only by the user. When it gets long it's set aside
/// as `minutes-older.log`, replacing the one before, and a new one starts, so it never takes much room.
public final class LogFile: @unchecked Sendable {
    public let url: URL
    public var olderURL: URL {
        url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-older.log")
    }
    private let limit: Int
    private let queue = DispatchQueue(label: "minutes.log", qos: .utility)
    private let clock: DateFormatter

    public init(url: URL, limit: Int = 1_000_000) {
        self.url = url
        self.limit = limit
        clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
    }

    /// Safe from any thread; the writing happens in the background.
    public func write(_ message: String, area: String, at date: Date = Date()) {
        queue.async { [self] in
            let flat = message.split(whereSeparator: \.isNewline).joined(separator: " ")
            append("\(clock.string(from: date)) [\(area)] \(flat)\n")
        }
    }

    /// Waits until everything written so far is in the file.
    public func flush() { queue.sync {} }

    /// The newest line, if there is one.
    public var lastLine: String? {
        queue.sync {
            guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            try? h.seek(toOffset: size > 4096 ? size - 4096 : 0)
            let tail = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
            return tail.split(whereSeparator: \.isNewline).last.map(String.init)
        }
    }

    /// Opens the file anew each time: events are rare, and the user may move or delete it whenever.
    private func append(_ line: String) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > limit {
            try? fm.removeItem(at: olderURL)
            try? fm.moveItem(at: url, to: olderURL)
        }
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(line.utf8))
    }

    /// An error for the log: what kind it is and its code. Messages are left out, since macOS puts the names
    /// of files, folders and disks in them, and others repeat what the user or an AI wrote. Minutes' own
    /// errors that name nothing (`LoggableError`) keep theirs.
    public static func describe(_ error: Error) -> String {
        if let e = error as? LoggableError { return e.localizedDescription }
        if error is FolderError || error is AgentError { return "\(type(of: error))" }
        var parts: [String] = []
        var next: NSError? = error as NSError
        while let e = next, parts.count < 4 {
            parts.append("\(e.domain) \(e.code)")
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: ", from ")
    }
}

/// An error of Minutes' own whose message may go in the log: it never holds a name or anything said or typed.
public protocol LoggableError: LocalizedError {}
