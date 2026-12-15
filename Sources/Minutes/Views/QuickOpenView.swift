import MinutesCore
import SwiftUI

/// ⌘K: type a few letters of a meeting, folder or chat, then Return to go there.
struct QuickOpenView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    var body: some View {
        let items = QuickOpen.results(model.quickOpenItems, query: query)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Palette.inkTertiary)
                TextField("Go to a meeting, folder or chat", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.ink)
                    .focused($focused)
                    .onSubmit { if items.indices.contains(highlighted) { model.open(items[highlighted]) } }
                    .onKeyPress(.downArrow) { move(1, in: items); return .handled }
                    .onKeyPress(.upArrow) { move(-1, in: items); return .handled }
                    .onChange(of: query) { highlighted = 0 }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Rectangle().fill(Palette.rule).frame(height: 1)
            if items.isEmpty {
                Text(model.quickOpenItems.isEmpty ? "Nothing to open yet." : "Nothing matches “\(query)”.")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                                Text("Recent")
                                    .font(.system(size: 11, weight: .semibold))
                                    .textCase(.uppercase)
                                    .foregroundStyle(Palette.inkSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 2)
                            }
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                QuickOpenRow(item: item, highlighted: i == highlighted)
                                    .id(item.id)
                                    .onTapGesture { model.open(item) }
                                    .onHover { if $0 { highlighted = i } }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: highlighted) {
                        if items.indices.contains(highlighted) { proxy.scrollTo(items[highlighted].id) }
                    }
                }
            }
        }
        .frame(width: 560, height: 400)
        .background(Palette.paperRaised)
        .onAppear { focused = true }
        .onExitCommand { model.showingQuickOpen = false }
    }

    private func move(_ by: Int, in items: [QuickOpen.Item]) {
        guard !items.isEmpty else { return }
        highlighted = min(max(highlighted + by, 0), items.count - 1)
    }
}

private struct QuickOpenRow: View {
    let item: QuickOpen.Item
    let highlighted: Bool

    private var icon: String {
        switch item.kind {
        case .meeting: "waveform"
        case .folder: "folder"
        case .chat: "bubble.left.and.text.bubble.right"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(highlighted ? Color.white : Palette.accent)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(highlighted ? Color.white : Palette.ink)
                    .lineLimit(1)
                Text(item.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(highlighted ? Color.white.opacity(0.8) : Palette.inkSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if highlighted {
                Image(systemName: "return")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(highlighted ? Palette.accent : Color.clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
