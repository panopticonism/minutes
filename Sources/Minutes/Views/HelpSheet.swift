import SwiftUI

/// Every shortcut and the things that are easy to miss, on one page. Opened by the ? in the sidebar or ⌘?.
struct HelpSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private struct Shortcut: Identifiable {
        var id: String { title }
        let title: String, keys: String
    }

    private struct Tip: Identifiable {
        var id: String { title }
        let icon: String, title: String, text: String
    }

    private var groups: [(title: String, items: [Shortcut])] {
        var groups: [(title: String, items: [Shortcut])] = []
        if GlobalKeys.isEnabled {
            groups.append(("In any app", GlobalKeys.keys.map { Shortcut(title: $0.title, keys: $0.label) }))
        }
        var here = [Shortcut(title: "Start or stop recording", keys: "⇧⌘R"),
                    Shortcut(title: "Pause or resume recording", keys: "⇧⌘P"),
                    Shortcut(title: "Go to a meeting, folder or chat", keys: "⌘K")]
        if model.claudeAccess {
            here += [Shortcut(title: "Ask about meetings", keys: "⌘J"), Shortcut(title: "New chat, in Ask", keys: "⌥⌘N")]
        }
        here += [Shortcut(title: "Play or pause the audio", keys: "⌥Space"),
                 Shortcut(title: "Draw or open the curtain", keys: "⌥⌘P"),
                 Shortcut(title: "Open Settings", keys: "⌘,"),
                 Shortcut(title: "Show shortcuts and tips", keys: "⌘?")]
        groups.append(("In Minutes", here))
        groups.append(("In notes", NotesFormat.allCases.map { Shortcut(title: $0.title, keys: $0.shortcutText) }))
        return groups
    }

    private var tips: [Tip] {
        var tips = [
            Tip(icon: "phone", title: "Calls", text: "Minutes offers to record when a call starts. Settings → Recording can make it automatic."),
            Tip(icon: "person.2", title: "Who said what", text: "Click a speaker's label to rename them. Minutes recognizes them next time."),
            Tip(icon: "pencil", title: "Fix a mistake", text: "Point at a line in the transcript and click the pencil."),
            Tip(icon: "play", title: "Listen again", text: "Click a time in the transcript to play from there."),
            Tip(icon: "envelope", title: "Sharing your screen", text: "Draw the curtain to cover your meetings. Recording goes on underneath."),
        ]
        if model.claudeAccess {
            tips += [Tip(icon: "eye", title: "Keep it from AI", text: "Use the eye button on a meeting, or right-click a folder."),
                     Tip(icon: "text.bubble", title: "Saved prompts", text: "Type / in the question box to pick one.")]
        }
        tips.append(Tip(icon: "ellipsis.circle", title: "More options for a meeting", text: "The ⋯ menu can find speakers and make the transcript again from the audio."))
        return tips
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(groups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            heading(group.title)
                            ForEach(group.items) { row($0) }
                        }
                    }
                }
                .frame(width: 300)
                VStack(alignment: .leading, spacing: 14) {
                    heading("Good to know")
                    ForEach(tips) { tip($0) }
                }
                .frame(width: 320)
            }
            .padding(.horizontal, 28)
            .padding(.top, 26)
            .padding(.bottom, 22)
            Rectangle().fill(Palette.rule).frame(height: 1)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .fixedSize()
        .background(Palette.paperRaised)
        .onExitCommand { dismiss() }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ s: Shortcut) -> some View {
        HStack(spacing: 12) {
            Text(s.title)
                .font(.system(size: 13))
                .foregroundStyle(Palette.inkSecondary)
            Spacer(minLength: 0)
            Text(s.keys)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Palette.paper))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.rule))
        }
        .accessibilityElement(children: .combine)
    }

    private func tip(_ t: Tip) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: t.icon)
                .font(.system(size: 13))
                .foregroundStyle(Palette.me)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Text(t.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Help ▸ Shortcuts and Tips (⌘?).
struct HelpCommand: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Shortcuts and Tips") {
            openWindow(id: "main")
            model.showingHelp = true
            NSApp.activate()
        }
        .keyboardShortcut("?", modifiers: .command)
        .disabled(model.curtainDrawn || model.showingQuickOpen)
    }
}
