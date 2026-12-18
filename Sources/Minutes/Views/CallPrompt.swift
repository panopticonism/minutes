import AppKit
import SwiftUI

/// "Record this call?" when a call starts: a small Minutes card in the top-right corner of the screen.
///
/// A floating, non-activating panel: it shows over full-screen calls and on every desktop without taking
/// focus from the call. It's left out of screen sharing and screen recordings, so the others on the call
/// never see it. It stays until you answer, the call ends, or five minutes pass.
@MainActor
enum CallPrompt {
    private static var panel: NSPanel?
    private static var timeout: Task<Void, Never>?
    private static let width: CGFloat = 320
    private static let margin: CGFloat = 12

    static func show(call: CallDetector.Call, event: CalendarLink.Event?, folder: String?, preview: Bool = false,
                     record: @escaping () -> Void) {
        present(CallCard(appName: call.appName, event: event,
                         record: { hide(); record() }, dismiss: { hide() }), preview: preview)
    }

    /// Says over whatever you're doing that part of the recording isn't working. Same card, so it needs no
    /// notification permission and the others on a shared screen don't see it.
    static func showTrouble(_ message: String, preview: Bool = false) {
        present(NoticeCard(symbol: "exclamationmark.triangle.fill", title: "Part of this recording is missing",
                           message: { _ in message }, primary: ("Open Minutes", {
                               hide()
                               NSWorkspace.shared.open(Bundle.main.bundleURL)
                           }), secondary: ("Dismiss", { hide() })), preview: preview)
    }

    /// The call is over: counts down to stopping, with a way to keep going.
    static func showEnding(appName: String, at end: Date, preview: Bool = false, stop: @escaping () -> Void, keep: @escaping () -> Void) {
        present(NoticeCard(symbol: "phone.down.fill", title: "\(appName) call ended",
                           message: { now in "Recording stops in \(max(0, Int(end.timeIntervalSince(now).rounded(.up)))) seconds." },
                           primary: ("Stop Now", { hide(); stop() }), secondary: ("Keep Recording", { hide(); keep() })),
                preview: preview)
    }

    /// Offered once: calls can only be noticed while Minutes is open.
    static func showLoginOffer(preview: Bool = false, accept: @escaping () -> Void) {
        present(NoticeCard(symbol: "phone.badge.waveform.fill", title: "Ask to record your next call?",
                           message: { _ in "Minutes notices calls only while it's open. It can open at login and wait in the menu bar." },
                           primary: ("Open at Login", { hide(); accept() }), secondary: ("Not Now", { hide() })), preview: preview)
    }

    private static func present(_ card: some View, preview: Bool) {
        hide()
        let host = NSHostingView(rootView: card.frame(width: width).modifier(AppearanceModifier()))
        host.frame.size = NSSize(width: width, height: host.fittingSize.height)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: host.frame.size),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        // Never in a screen share or recording (`--preview-call` keeps it capturable, to check its look).
        p.sharingType = preview ? .readOnly : .none
        p.contentView = host
        // The screen with the menu bar; the card's right edge sits a margin inside it.
        guard let screen = NSScreen.screens.first else { return }
        let f = screen.visibleFrame
        let size = p.frame.size
        let origin = NSPoint(x: f.maxX - size.width - margin, y: f.maxY - size.height - margin)
        p.setFrameOrigin(NSPoint(x: origin.x, y: origin.y + 8))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrameOrigin(origin)
            p.animator().alphaValue = 1
        }
        panel = p
        timeout = Task {
            try? await Task.sleep(for: .seconds(preview ? 3600 : 300))
            if !Task.isCancelled { hide() }
        }
    }

    static func hide() {
        timeout?.cancel()
        timeout = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

/// The envelope lining (cobalt), the app's icon, and the red stamp for Record: the same parts as the main window.
private struct CallCard: View {
    let appName: String
    let event: CalendarLink.Event?
    let record: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.map { "Record “\($0.title)”?" } ?? "Record this call?")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.onCobalt)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(event.map { "\(appName) · \($0.timeRange)" } ?? "\(appName) is using your microphone")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.onCobaltSecondary)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Button(action: record) {
                        HStack(spacing: 6) {
                            Circle().fill(Color.white).frame(width: 7, height: 7)
                            Text("Record")
                        }
                    }
                    .buttonStyle(CardButtonStyle(fill: Color(hex: 0xD93A1F)))
                    .keyboardShortcut(.defaultAction)
                    Button("Not Now", action: dismiss)
                        .buttonStyle(CardButtonStyle(fill: Color.white.opacity(0.14)))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Palette.cobalt, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Minutes: record this call?")
    }
}

/// A short message with two buttons, in the call card's look.
private struct NoticeCard: View {
    let symbol: String
    let title: String
    /// The text at a moment, so a countdown can count.
    let message: (Date) -> String
    let primary: (title: String, run: () -> Void)
    let secondary: (title: String, run: () -> Void)

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(Palette.onCobalt)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.onCobalt)
                    TimelineView(.periodic(from: .now, by: 0.5)) { time in
                        Text(message(time.date))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Palette.onCobaltSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    Button(primary.title, action: primary.run)
                        .buttonStyle(CardButtonStyle(fill: Color(hex: 0xD93A1F)))
                    Button(secondary.title, action: secondary.run)
                        .buttonStyle(CardButtonStyle(fill: Color.white.opacity(0.14)))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Palette.cobalt, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Minutes: \(title)")
    }
}

private struct CardButtonStyle: ButtonStyle {
    let fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(minHeight: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(fill).opacity(configuration.isPressed ? 0.8 : 1))
            .contentShape(Rectangle())
    }
}
