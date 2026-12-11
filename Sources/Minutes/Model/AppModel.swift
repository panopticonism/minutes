import AppKit
import MinutesCore
import Observation

@MainActor @Observable
final class AppModel {
    let store = MeetingStore()
    private(set) var meetings: [Meeting] = []
    var selection: String?
    private(set) var recording: RecordingSession?
    private(set) var isStarting = false
    var errorMessage: String?
    /// Privacy Curtain: covers meeting content (for screen sharing). Recording continues underneath.
    var curtainDrawn = false
    /// Bumped when a meeting's files change underneath an open view (e.g. Claude saved a summary).
    private(set) var revision = 0

    var claudeAccess: Bool {
        didSet {
            guard claudeAccess != oldValue else { return }
            do { try store.saveSettings(SharedSettings(claudeAccess: claudeAccess)) }
            catch { errorMessage = "Couldn't save the setting: \(error.localizedDescription)" }
        }
    }

    var isRecording: Bool { recording != nil }

    @ObservationIgnored private var watcher: DirectoryWatcher?

    init() {
        try? store.ensureDirectories()
        claudeAccess = store.loadSettings().claudeAccess
        reload()
        // Claude can rename meetings or save summaries through MCP while the app is open.
        watcher = DirectoryWatcher(url: store.meetingsDir) { [weak self] in
            Task { @MainActor in self?.externalChange() }
        }
    }

    func reload() {
        meetings = store.meetings()
    }

    private func externalChange() {
        reload()
        claudeAccess = store.loadSettings().claudeAccess
        revision += 1
    }

    func meeting(id: String) -> Meeting? { meetings.first { $0.id == id } }

    // MARK: Recording

    func toggleRecording() {
        Task {
            if isRecording { await stopRecording() } else { await startRecording() }
        }
    }

    func startRecording() async {
        guard recording == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let meeting = try store.createMeeting()
            let session = RecordingSession(store: store, meeting: meeting)
            recording = session
            reload()
            selection = meeting.id
            do {
                try await session.start(prefs: .current())
            } catch {
                recording = nil
                try? store.trash(id: meeting.id)
                reload()
                selection = meetings.first?.id
                throw error
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopRecording() async {
        guard let session = recording else { return }
        await session.stop()
        recording = nil
        reload()
        selection = session.meeting.id
        revision += 1
    }

    // MARK: Editing

    func update(_ meeting: Meeting) {
        do {
            try store.save(meeting)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func trash(_ id: String) {
        guard recording?.meeting.id != id else { return }
        do {
            try store.trash(id: id)
            if selection == id { selection = nil }
            reload()
        } catch {
            errorMessage = "Couldn't move the meeting to the Trash: \(error.localizedDescription)"
        }
    }

    func revealInFinder(_ id: String? = nil) {
        let url = id.flatMap { try? store.folder(for: $0) } ?? store.root
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Claude (MCP) setup

    var mcpExecutablePath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/minutes-mcp").path
    }

    var claudeCodeCommand: String {
        "claude mcp add --scope user minutes -- \"\(mcpExecutablePath)\""
    }

    var claudeDesktopSnippet: String {
        """
        "minutes": {
          "command": "\(mcpExecutablePath)"
        }
        """
    }

    static var claudeDesktopConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    /// Adds (or updates) the `minutes` entry under `mcpServers` in Claude Desktop's config, keeping everything
    /// else as it was, after saving a backup next to it.
    func addToClaudeDesktop() throws -> String {
        let url = Self.claudeDesktopConfigURL
        let fm = FileManager.default
        var config: [String: Any] = [:]
        if fm.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            if !data.isEmpty {
                guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw SetupError.unreadableConfig
                }
                config = obj
            }
            let backup = url.deletingLastPathComponent().appendingPathComponent("claude_desktop_config.backup-before-minutes.json")
            if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: url, to: backup) }
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers["minutes"] = ["command": mcpExecutablePath]
        config["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: url, options: .atomic)
        return "Added. Quit and reopen Claude Desktop to use it."
    }
}

enum SetupError: LocalizedError {
    case unreadableConfig
    var errorDescription: String? { "Claude Desktop's config file isn't valid JSON, so it was left alone." }
}

/// Calls back (debounced) when anything under a folder changes.
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let callback: () -> Void

    init(url: URL, callback: @escaping () -> Void) {
        self.callback = callback
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let handler: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue().callback()
        }
        stream = FSEventStreamCreate(nil, handler, &context, [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
