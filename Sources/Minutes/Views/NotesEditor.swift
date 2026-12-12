import SwiftUI

/// The notes field, made to look writable: a bordered page with a caret ready in it and a
/// prompt while it's empty. Used on the Notes tab and beside the live transcript.
struct NotesEditor: View {
    @Binding var text: String
    var prompt = "Start typing your notes…"
    var hint: String? = "Saved as you type. Markdown works: - for bullets, # for headings."
    var focusOnAppear = true

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(Palette.ink)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .accessibilityLabel("Notes")
                if text.isEmpty {
                    Text(prompt)
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.inkTertiary)
                        .padding(.horizontal, 15) // lines up with the editor's caret
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(Palette.paperRaised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? Palette.accent.opacity(0.7) : Palette.rule, lineWidth: focused ? 1.5 : 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .animation(.easeOut(duration: 0.12), value: focused)
            if let hint {
                Text(hint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkTertiary)
            }
        }
        .onAppear { if focusOnAppear { DispatchQueue.main.async { focused = true } } }
    }
}
