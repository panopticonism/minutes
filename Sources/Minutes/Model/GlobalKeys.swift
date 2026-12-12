import AppKit
import Carbon.HIToolbox

/// Keys that work from any app, so you can start, pause and stop a recording without leaving the call:
///
///     ⌃⌥R  start or stop recording
///     ⌃⌥P  pause or resume
///
/// Registered as system hot keys (the same way as Spotlight's), which needs no Accessibility
/// permission and lets Minutes see only these two key presses, never any other typing.
@MainActor
enum GlobalKeys {
    static let enabledKey = "globalKeys"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    struct Key {
        let id: UInt32
        let code: Int
        let label: String
        let title: String
    }

    static let keys = [
        Key(id: 1, code: kVK_ANSI_R, label: "⌃⌥R", title: "Start or stop recording"),
        Key(id: 2, code: kVK_ANSI_P, label: "⌃⌥P", title: "Pause or resume recording"),
    ]

    private static var refs: [EventHotKeyRef] = []
    private static var handler: EventHandlerRef?
    private static weak var model: AppModel?
    /// Keys another app already uses, so Settings can say so.
    private(set) static var taken: [String] = []

    /// Turns the keys on or off to match the setting.
    static func update(model: AppModel) {
        self.model = model
        unregister()
        guard isEnabled else { return }
        installHandler()
        let signature = OSType(0x4D4E5453) // "MNTS"
        for key in keys {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key.code), UInt32(controlKey | optionKey),
                                             EventHotKeyID(signature: signature, id: key.id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { taken.append(key.label) }
        }
    }

    private static func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        taken = []
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let pressed = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalKeys.pressed(pressed) } }
            return noErr
        }, 1, &type, nil, &handler)
    }

    private static func pressed(_ id: UInt32) {
        guard let model else { return }
        switch id {
        case 1:
            model.toggleRecording()
        case 2:
            if let session = model.recording, session.phase == .recording {
                Task { await session.togglePause() }
            }
        default:
            break
        }
    }
}
