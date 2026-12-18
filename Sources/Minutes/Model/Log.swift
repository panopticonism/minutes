import AppKit
import MinutesCore

/// What Minutes did and what went wrong, in `Logs/minutes.log` in the data folder, for tracking down problems.
/// Never what was said or typed, meeting titles, or names of people, folders or audio devices.
enum Log {
    enum Area: String { case app, recording, audio, calls, transcript, ask }

    static let file = LogFile(url: MeetingStore.defaultRoot.appendingPathComponent("Logs/minutes.log"))

    static func write(_ area: Area, _ message: String) { file.write(message, area: area.rawValue) }

    static func problem(_ area: Area, _ what: String, _ error: Error) {
        write(area, "PROBLEM \(what): \(LogFile.describe(error))")
    }

    private static let quitMark = "quit"

    /// The first lines of a run: what's running where, and whether the last run ended in a crash.
    @MainActor static func launched() {
        if let last = file.lastLine, !last.hasSuffix("[\(Area.app.rawValue)] \(quitMark)") {
            write(.app, "PROBLEM the previous run didn't quit normally (it crashed, was forced to quit, or the Mac went off)")
        }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        write(.app, "opened Minutes \(version) (\(build)) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(model)")
        let prefs = RecordingPrefs.current()
        write(.app, "settings: language \(prefs.locale.identifier), echo cancellation \(on(prefs.echoCancellation)), "
              + "keep audio \(on(prefs.keepAudio)), tell speakers apart \(on(Prefs.separatesSpeakers)), "
              + "calls \(CallPrefs.mode.rawValue), stop after calls \(on(CallPrefs.stopWhenCallEnds)), open at login \(on(LoginItem.isEnabled))")
    }

    static func quit() {
        write(.app, quitMark)
        file.flush()
    }

    @MainActor static func show() {
        file.flush()
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

    static func on(_ value: Bool) -> String { value ? "on" : "off" }

    private static var model: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "unknown Mac" }
        var name = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &name, &size, nil, 0)
        return String(cString: name)
    }
}
