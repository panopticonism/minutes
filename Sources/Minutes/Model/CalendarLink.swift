import EventKit
import Foundation

/// Reads the Mac's calendars (on this Mac, through EventKit) to name a recording after the meeting it's
/// part of and to note who was invited. Off until the user turns it on in Settings; read-only.
@MainActor
final class CalendarLink {
    static let shared = CalendarLink()

    struct Event: Equatable {
        var id: String
        var title: String
        var start: Date
        var end: Date
        /// Invited people other than the user, by name (or email when there's no name).
        var attendees: [String]
    }

    private let store = EKEventStore()

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Prefs.useCalendar) }
    var hasAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// Asks macOS for calendar access (once; after that the answer is remembered in System Settings).
    func requestAccess() async -> Bool {
        if hasAccess { return true }
        do { return try await store.requestFullAccessToEvents() } catch { return false }
    }

    /// The meeting going on now: started up to 15 minutes ago or starting within 10, or still running.
    /// Prefers events with other people in them, then the one whose start is closest to now.
    func currentEvent(at now: Date = Date()) -> Event? {
        guard isEnabled, hasAccess else { return nil }
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600),
                                                 end: now.addingTimeInterval(10 * 60), calendars: nil)
        let candidates = store.events(matching: predicate).filter {
            !$0.isAllDay && $0.startDate <= now.addingTimeInterval(10 * 60) && $0.endDate > now
                && $0.status != .canceled && $0.availability != .free
        }
        let best = candidates.min { a, b in
            let pa = (a.attendees?.isEmpty ?? true) ? 1 : 0
            let pb = (b.attendees?.isEmpty ?? true) ? 1 : 0
            if pa != pb { return pa < pb }
            return abs(a.startDate.timeIntervalSince(now)) < abs(b.startDate.timeIntervalSince(now))
        }
        return best.map(Self.event)
    }

    /// The next meeting starting within `window`, for "Record “…”" in the menu bar.
    func nextEvent(within window: TimeInterval = 15 * 60, now: Date = Date()) -> Event? {
        guard isEnabled, hasAccess else { return nil }
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(window), calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && $0.startDate >= now }
            .min { $0.startDate < $1.startDate }
            .map(Self.event)
    }

    private static func event(_ e: EKEvent) -> Event {
        let people = (e.attendees ?? []).filter { !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource }
        let names = people.compactMap { p -> String? in
            if let n = p.name?.trimmingCharacters(in: .whitespaces), !n.isEmpty, !n.contains("@") { return n }
            let address = p.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
            return address.isEmpty ? nil : address
        }
        let title = (e.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Event(id: e.calendarItemIdentifier, title: title.isEmpty ? "Meeting" : title,
                     start: e.startDate, end: e.endDate, attendees: Array(NSOrderedSet(array: names)) as? [String] ?? names)
    }
}
