import Foundation

/// macOS's "System Audio Recording" permission. Without it, the system audio tap still runs but hands over
/// pure silence, with no error and no prompt, so the other side of every call would be lost unnoticed.
///
/// There's no public API for this permission, so Minutes asks the privacy system directly (TCC), the
/// way Apple's audio capture samples do. These calls only check and ask; they change nothing else.
enum SystemAudioPermission {
    enum Status { case allowed, denied, notAsked }

    private static let service = "kTCCServiceAudioCapture" as CFString
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void

    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var status: Status {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .allowed } // can't tell: assume fine
        switch unsafeBitCast(sym, to: Preflight.self)(service, nil) {
        case 0: return .allowed
        case 1: return .denied
        default: return .notAsked
        }
    }

    /// Shows macOS's permission prompt if it hasn't been answered yet. Returns whether Minutes may listen.
    static func request() async -> Bool {
        switch status {
        case .allowed: return true
        case .denied: return false
        case .notAsked:
            guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { return true }
            return await withCheckedContinuation { c in
                unsafeBitCast(sym, to: Request.self)(service, nil) { granted in c.resume(returning: granted) }
            }
        }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    static let deniedMessage = "Minutes isn't allowed to hear your Mac's audio, so the other side of the call won't be recorded. Turn on Minutes under System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only, then start a new recording."
}
