import MinutesCore
import SwiftUI

// MARK: - Folders column (the tinted envelope shell)

struct FoldersColumn: View {
    @Environment(AppModel.self) private var model
    @State private var naming: FolderNaming?

    var body: some View {
        ZStack {
            TintPattern().ignoresSafeArea()
            list
                .environment(\.colorScheme, .dark) // white text and selection on the cobalt ground
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    naming = FolderNaming(folderID: nil, name: "")
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.onCobalt)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .help("Make a folder to group meetings by type")
                Button { model.showingHelp = true } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Palette.onCobalt)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .help("Shortcuts and tips (⌘?)")
                .accessibilityLabel("Shortcuts and Tips")
            }
            .buttonStyle(.plain)
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.vertical, 6)
        }
        .sheet(item: $naming) { FolderNameSheet(naming: $0) }
    }

    private var list: some View {
        @Bindable var model = model
        // One selection for the whole column: the Ask row, or which meetings to show.
        let selection = Binding<SidebarItem?>(
            get: { model.showingAsk ? .ask : model.scope.map(SidebarItem.scope) },
            set: { item in
                switch item {
                case .ask: model.showingAsk = true
                case .scope(let s): model.showingAsk = false; model.scope = s
                case nil: break
                }
            })
        return List(selection: selection) {
            Section {
                if model.claudeAccess { AskRow().tag(SidebarItem.ask) }
                ScopeRow(scope: .all, symbol: "tray.full", count: model.meetings.count)
                    .tag(SidebarItem.scope(.all))
                if !model.folders.isEmpty {
                    ScopeRow(scope: .unfiled, symbol: "tray", count: model.meetings(in: .unfiled).count)
                        .tag(SidebarItem.scope(.unfiled))
                }
            }
            Section {
                if model.folders.isEmpty {
                    Text("Group meetings by type, like “Sales calls” or “1:1s”. Then ask about a whole folder.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.onCobaltSecondary)
                        .padding(.vertical, 2)
                        .selectionDisabled()
                }
                ForEach(model.folders) { f in
                    ScopeRow(scope: .folder(f.id), symbol: "folder", count: model.meetings(in: .folder(f.id)).count,
                             hidden: f.hiddenFromClaude)
                        .tag(SidebarItem.scope(.folder(f.id)))
                        .dropDestination(for: String.self) { ids, _ in
                            model.move(ids, to: f.id)
                            return true
                        }
                        .contextMenu {
                            if model.claudeAccess {
                                Button("Ask About This Folder") {
                                    model.ask(about: ChatContext(kind: .folder, ref: f.name, label: f.name))
                                }
                                .disabled(f.hiddenFromClaude)
                                Divider()
                            }
                            Button("Rename") { naming = FolderNaming(folderID: f.id, name: f.name) }
                            Toggle("Hide from AI", isOn: Binding(get: { f.hiddenFromClaude },
                                                                     set: { model.setFolderHidden(f.id, $0) }))
                            Divider()
                            Button("Delete Folder", role: .destructive) { naming = nil; confirmDelete = f }
                        }
                }
            } header: {
                Text("Folders")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.onCobaltSecondary)
            }
        }
        .scrollContentBackground(.hidden)
        .tint(Palette.selectionOnCobalt)
        .safeAreaInset(edge: .top, spacing: 0) {
            Wordmark()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 8)
        }
        .confirmationDialog(confirmDelete.map { "Delete the folder “\($0.name)”?" } ?? "",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { f in
            Button("Delete Folder", role: .destructive) { model.deleteFolder(f.id) }
        } message: { f in
            Text(f.hiddenFromClaude
                 ? "Its meetings move to Unfiled and stay hidden from AI. No meetings are deleted."
                 : "Its meetings move to Unfiled. No meetings are deleted.")
        }
    }

    @State private var confirmDelete: MeetingFolder?
}

enum SidebarItem: Hashable {
    case ask
    case scope(FolderScope)
}

/// The Ask row: chats with an AI about meetings, shown in place of the meeting list.
private struct AskRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 13))
                .foregroundStyle(Palette.onCobaltSecondary)
                .frame(width: 18)
            Text("Ask")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.onCobalt)
            Spacer(minLength: 4)
            if model.chat.isRunning { ProgressView().controlSize(.mini) }
            Text("⌘J")
                .font(.system(size: 11))
                .foregroundStyle(Palette.onCobaltSecondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ask about meetings")
    }
}

/// One row in the folders column: All Meetings, Unfiled, or a folder. Dropping meetings onto a folder files them.
private struct ScopeRow: View {
    @Environment(AppModel.self) private var model
    let scope: FolderScope
    let symbol: String
    let count: Int
    var hidden = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(Palette.onCobaltSecondary)
                .frame(width: 18)
            Text(model.title(of: scope))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.onCobalt)
                .lineLimit(1)
            Spacer(minLength: 4)
            if hidden { TintChip().help("Hidden from AI, with every meeting in it") }
            Text("\(count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Palette.onCobaltSecondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct FolderNaming: Identifiable {
    var id: String { folderID ?? "new" }
    var folderID: String?
    var name: String
}

/// New Folder / Rename: one field, with the store's own validation message under it.
struct FolderNameSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var naming: FolderNaming
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(naming.folderID == nil ? "New Folder" : "Rename Folder")
                .font(.headline)
            TextField("Name, e.g. Sales calls", text: $naming.name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit(save)
            if let problem {
                Text(problem).font(.callout).foregroundStyle(Palette.vermilion)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(naming.folderID == nil ? "Create" : "Rename", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(naming.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }

    private func save() {
        let error = naming.folderID.map { model.renameFolder($0, to: naming.name) } ?? model.createFolder(named: naming.name)
        if let error { problem = error } else { dismiss() }
    }
}

// MARK: - Meetings column

/// Says it's searching, but only when that takes long enough to wonder.
private struct SearchingHint: View {
    @State private var shown = false

    var body: some View {
        Text("Searching…")
            .font(.system(size: 12))
            .foregroundStyle(Palette.inkSecondary)
            .opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .seconds(0.4))
                shown = !Task.isCancelled
            }
    }
}

struct MeetingsColumn: View {
    @Environment(AppModel.self) private var model
    @Binding var query: String
    @State private var found: Found?

    private struct Search: Equatable { var query: String; var scope: FolderScope }
    private struct Found { var search: Search; var results: [MeetingStore.SearchResult] }

    private var scope: FolderScope { model.scope ?? .all }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            if isSearching {
                if results.isEmpty, found?.search != search {
                    SearchingHint().id(query).selectionDisabled()
                } else if results.isEmpty {
                    Text(scope == .all ? "No meetings mention “\(query)”." : "No meetings in \(model.title(of: scope)) mention “\(query)”.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkSecondary)
                        .selectionDisabled()
                }
                ForEach(results, id: \.meeting.id) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        MeetingRow(meeting: model.meeting(id: r.meeting.id) ?? r.meeting, showFolder: scope == .all)
                        if let hit = r.hits.first, hit.place != .title {
                            Text(hit.snippet)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.inkSecondary)
                                .lineLimit(2)
                        }
                    }
                    .tag(r.meeting.id)
                    .draggable(r.meeting.id)
                }
            } else {
                ForEach(groups, id: \.day) { group in
                    Section {
                        ForEach(group.meetings) { m in
                            MeetingRow(meeting: m, showFolder: scope == .all)
                                .tag(m.id)
                                .draggable(m.id)
                                // Dividers go between a day's meetings, not after the last one.
                                .listRowSeparator(m.id == group.meetings.last?.id ? .hidden : .automatic, edges: .bottom)
                        }
                    } header: {
                        Text(group.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                if model.meetings(in: scope).isEmpty {
                    Text(emptyText)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkSecondary)
                        .padding(.top, 4)
                        .selectionDisabled()
                }
            }
        }
        // macOS measures rows in a day section added while the list is showing (the first recording
        // of the day) one line tall, cutting off the time. A new set of days rebuilds the list.
        .id(isSearching ? [] : groups.map(\.day))
        .scrollContentBackground(.hidden)
        .background(Palette.paperRaised)
        .navigationTitle(model.title(of: scope))
        .task(id: search) { await keepSearching() }
        .onChange(of: model.scope) {
            // Keep the open meeting only if it's in the folder just chosen (a live recording always stays).
            if let id = model.selection, model.recording?.meeting.id != id,
               !model.meetings(in: scope).contains(where: { $0.id == id }) {
                model.selection = nil
            }
        }
        .searchable(text: $query, placement: .sidebar,
                    prompt: scope == .all ? "Search meetings" : "Search \(model.title(of: scope))")
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty {
                Menu("Move to Folder") { FolderMenuItems(meetingIDs: Array(ids)) }
            }
            if let id = ids.first, ids.count == 1, model.recording?.meeting.id != id {
                Button("Show in Finder") { model.revealInFinder(id) }
                Divider()
                Button("Move to Trash", role: .destructive) { model.trash(id) }
            }
        }
    }

    private var search: Search { Search(query: query, scope: scope) }

    /// The latest results. Those of the words typed before stay until the new ones are in.
    private var results: [MeetingStore.SearchResult] {
        guard let found, found.search.scope == scope else { return [] }
        return found.results.filter { model.meeting(id: $0.meeting.id) != nil } // not what was trashed since
    }

    /// Searches in the background once typing pauses, and again when meetings have changed (during a
    /// recording that's all the time, so only every few seconds).
    private func keepSearching() async {
        guard isSearching else { found = nil; return }
        let search = search, store = model.store
        var searched: Int?
        var pause = Duration.seconds(0.15)
        while true {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            pause = .seconds(3)
            guard searched != model.revision else { continue }
            searched = model.revision
            let results = await Self.run(search, in: store)
            guard !Task.isCancelled else { return }
            found = Found(search: search, results: results)
        }
    }

    @concurrent private static func run(_ search: Search, in store: MeetingStore) async -> [MeetingStore.SearchResult] {
        store.search(search.query, includeHidden: true, in: search.scope, maxHitsPerMeeting: 1)
    }

    private var emptyText: String {
        switch scope {
        case .all: "Meetings you record appear here."
        case .unfiled: "Every meeting is in a folder."
        case .folder: "Nothing here yet. Drag meetings onto the folder, or record while it's open to file new meetings here."
        }
    }

    private struct DayGroup { var day: Date; var title: String; var meetings: [Meeting] }

    private var groups: [DayGroup] {
        let cal = Calendar.current
        let byDay = Dictionary(grouping: model.meetings(in: scope)) { cal.startOfDay(for: $0.startedAt) }
        return byDay.keys.sorted(by: >).map { day in
            let title: String
            if cal.isDateInToday(day) { title = "Today" }
            else if cal.isDateInYesterday(day) { title = "Yesterday" }
            else { title = day.formatted(.dateTime.weekday(.wide).day().month(.wide)) }
            return DayGroup(day: day, title: title, meetings: byDay[day]!)
        }
    }
}

struct MeetingRow: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    var showFolder = false

    private var isLive: Bool { model.recording?.meeting.id == meeting.id }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isLive ? model.recording!.meeting.title : meeting.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if isLive {
                        Circle().fill(Palette.vermilion).frame(width: 6, height: 6)
                    }
                    Text(subtitle)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if model.isHiddenFromClaude(meeting) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                    .help("Hidden from AI")
                    .accessibilityLabel("Hidden from AI")
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var s = meeting.startedAt.formatted(date: .omitted, time: .shortened)
        if let d = meeting.duration { s += " · " + TranscriptFormatter.duration(d) }
        else if isLive { s += " · recording" }
        if showFolder, let f = model.folder(of: meeting) { s += " · " + f.name }
        return s
    }
}

/// The items of a "Move to Folder" menu: every folder plus Unfiled; a check marks where a single meeting is now.
struct FolderMenuItems: View {
    @Environment(AppModel.self) private var model
    let meetingIDs: [String]

    private var current: String?? {
        guard meetingIDs.count == 1, let m = model.meeting(id: meetingIDs[0]) else { return .none }
        return .some(model.folder(of: m)?.id)
    }

    var body: some View {
        ForEach(model.folders) { f in
            Toggle(f.name, isOn: Binding(get: { current == .some(f.id) }, set: { _ in model.move(meetingIDs, to: f.id) }))
        }
        if !model.folders.isEmpty { Divider() }
        Toggle("Unfiled", isOn: Binding(get: { current == .some(nil) }, set: { _ in model.move(meetingIDs, to: nil) }))
    }
}
