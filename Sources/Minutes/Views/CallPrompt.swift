import AppKit
import SwiftUI

/// The small "Record this call?" card in the top-right corner when a call starts. A floating panel that
/// shows over full-screen calls and on every desktop, doesn't take focus from the call, and goes away by
/// itself after a while or when the call ends.
@MainActor
enum CallPrompt {
    private static var panel: NSPanel?
    private static var timeout: Task<Void, Never>?

    static func show(appName: String, eventTitle: String?, record: @escaping () -> Void) {
        hide()
        let view = CallPromptView(appName: appName, eventTitle: eventTitle,
                                  record: { hide(); record() }, dismiss: { hide() })
            .modifier(AppearanceModifier())
            .tint(Palette.accent)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.contentView = host
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - size.width - 16, y: f.maxY - size.height - 12))
        }
        p.orderFrontRegardless()
        panel = p
        timeout = Task {
            try? await Task.sleep(for: .seconds(60))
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

private struct CallPromptView: View {
    let appName: String
    let eventTitle: String?
    let record: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(Palette.vermilion.opacity(0.16)).frame(width: 30, height: 30)
                Circle().fill(Palette.vermilion).frame(width: 10, height: 10)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(eventTitle.map { "Record “\($0)”?" } ?? "Record this call?")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                Text("\(appName) is using your microphone. Minutes transcribes on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(action: record) {
                        Label("Record", systemImage: "record.circle")
                    }
                    .buttonStyle(HeaderButtonStyle(prominent: true))
                    Button("Not Now", action: dismiss)
                        .buttonStyle(HeaderButtonStyle())
                }
                .padding(.top, 6)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.rule))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Minutes: record this call?")
    }
}
