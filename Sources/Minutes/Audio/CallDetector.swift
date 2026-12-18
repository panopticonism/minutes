import AppKit
import CoreAudio
import MinutesCore
import Observation

/// Notices when a call starts and ends: a known call app (or a browser, for Meet and the like) starts or
/// stops using the microphone. Asks Core Audio which processes are taking input, every two seconds,
/// entirely on this Mac. Nothing is recorded by this; it only tells the app.
@MainActor
@Observable
final class CallDetector {
    struct Call: Equatable, Sendable {
        var bundleID: String
        var appName: String
        /// A browser also plays things that aren't the call, so its sound says nothing about one going on.
        var isBrowser: Bool { CallDetector.browsers.contains(appName) }
    }

    /// The call going on now, if any.
    private(set) var current: Call?
    @ObservationIgnored var onStart: ((Call) -> Void)?
    @ObservationIgnored var onEnd: ((Call) -> Void)?
    /// Detection was switched off during a call.
    @ObservationIgnored var onOff: (() -> Void)?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var tracker = CallTracker<Call>()

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard CallPrefs.mode != .off else {
            guard current != nil else { return tracker.reset() }
            tracker.reset()
            current = nil
            onOff?()
            return
        }
        let change = tracker.observe(Self.calls(kAudioProcessPropertyIsRunningInput), playing: Self.calls(kAudioProcessPropertyIsRunningOutput).filter { !$0.isBrowser })
        current = tracker.current
        switch change {
        case .started(let c)?: onStart?(c)
        case .ended(let c)?: onEnd?(c)
        case nil: break
        }
    }

    // MARK: Which apps are using the microphone

    /// Call apps (and browsers) by bundle-id prefix. Browsers do their audio in helper processes, hence prefixes.
    static let knownApps: [(prefix: String, name: String)] = [
        ("us.zoom", "Zoom"),
        ("com.microsoft.teams", "Microsoft Teams"),
        ("com.cisco.webex", "Webex"), ("com.webex", "Webex"), ("Cisco-Systems.Spark", "Webex"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.hnc.Discord", "Discord"),
        ("com.skype", "Skype"),
        ("com.google.Chrome", "Chrome"),
        ("com.apple.Safari", "Safari"), ("com.apple.WebKit", "Safari"),
        ("company.thebrowser", "Arc"),
        ("com.microsoft.edgemac", "Edge"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.brave.Browser", "Brave"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
        ("com.operasoftware.Opera", "Opera"),
    ]

    nonisolated static let browsers: Set<String> = ["Chrome", "Safari", "Arc", "Edge", "Firefox", "Brave", "Vivaldi", "Opera"]

    /// Call apps that are taking input or playing sound right now (`direction`), by Core Audio's account.
    static func calls(_ direction: AudioObjectPropertySelector) -> [Call] {
        let own = Bundle.main.bundleIdentifier ?? "local.minutes.app"
        return processObjects().compactMap { object -> Call? in
            guard uint32(object, direction) == 1,
                  let id = string(object, kAudioProcessPropertyBundleID), !id.hasPrefix(own),
                  let app = knownApps.first(where: { id.hasPrefix($0.prefix) }) else { return nil }
            return Call(bundleID: app.prefix, appName: app.name)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID] {
        var a = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var a = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

enum CallPrefs {
    enum Mode: String, CaseIterable, Identifiable {
        case ask, record, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ask: "Ask to record"
            case .record: "Start recording"
            case .off: "Do nothing"
            }
        }
    }

    static let modeKey = "callDetection"
    static let stopKey = "stopWhenCallEnds"

    static var mode: Mode { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .ask }
    static var stopWhenCallEnds: Bool { UserDefaults.standard.object(forKey: stopKey) as? Bool ?? true }
}
