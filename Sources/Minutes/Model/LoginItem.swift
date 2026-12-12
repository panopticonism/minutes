import ServiceManagement

/// "Open Minutes at login", through macOS's own login items (System Settings → General → Login Items).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Turns it on or off; returns a message to show if macOS refused.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if on, SMAppService.mainApp.status == .requiresApproval {
                return "Allow Minutes in System Settings → General → Login Items."
            }
            return nil
        } catch {
            return "Couldn't change it: \(error.localizedDescription)"
        }
    }
}
