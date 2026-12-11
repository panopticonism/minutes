import MinutesCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView(query: query)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
        } detail: {
            Group {
                if let session = model.recording, model.selection == session.meeting.id {
                    RecordingView(session: session)
                } else if let id = model.selection, model.meeting(id: id) != nil {
                    MeetingDetailView(meetingID: id).id(id)
                } else {
                    EmptyStateView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.paper)
            .toolbarBackground(Palette.paper, for: .windowToolbar)
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search meetings")
        // Under the curtain nothing is readable by assistive tech or reachable with the keyboard either.
        .accessibilityHidden(model.curtainDrawn)
        .disabled(model.curtainDrawn)
        .overlay {
            if model.curtainDrawn {
                PrivacyCurtain(isRecording: model.isRecording) {
                    withAnimation(.easeOut(duration: 0.22)) { model.curtainDrawn = false }
                }
                .ignoresSafeArea()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                CurtainButton()
                RecordButton()
            }
        }
        .alert("Minutes", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

struct CurtainButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.22)) { model.curtainDrawn.toggle() }
        } label: {
            Label(model.curtainDrawn ? "Open Curtain" : "Curtain",
                  systemImage: model.curtainDrawn ? "envelope.open" : "envelope")
        }
        .help(model.curtainDrawn ? "Show meetings again (⌥⌘P)" : "Cover meetings before you share your screen (⌥⌘P)")
    }
}

struct RecordButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.toggleRecording()
        } label: {
            if model.isStarting {
                Label("Starting…", systemImage: "hourglass")
            } else if model.isRecording {
                Label("Stop", systemImage: "stop.fill")
            } else {
                Label("Record", systemImage: "record.circle")
            }
        }
        .labelStyle(.titleAndIcon)
        .tint(model.isRecording ? Palette.vermilion : Palette.accent)
        .disabled(model.isStarting || model.recording?.phase == .finishing)
        .help(model.isRecording ? "Stop recording (⇧⌘R)" : "Record a meeting (⇧⌘R)")
    }
}

/// First run and "nothing selected": says what the app does and how to use its two signature habits.
struct EmptyStateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.meetings.isEmpty ? "Nothing recorded yet" : "Pick a meeting")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("Minutes records your microphone and your Mac's audio, and writes the transcript on this Mac as people talk.")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.inkSecondary)
            }
            Button {
                model.toggleRecording()
            } label: {
                Label("Record a Meeting", systemImage: "record.circle")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isRecording || model.isStarting)

            VStack(alignment: .leading, spacing: 12) {
                Fact(symbol: "lock", text: "Audio and transcripts never leave this Mac.")
                Fact(symbol: "envelope", text: "Sharing your screen? Draw the curtain with ⌥⌘P. Recording carries on underneath.")
                Fact(symbol: "text.bubble", text: "Ask Claude about a meeting later. It only sees the meetings you don't hide.")
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(40)
    }

    private struct Fact: View {
        let symbol: String
        let text: String
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(Palette.accent)
                    .frame(width: 18)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    let query: String

    var body: some View {
        ZStack {
            TintPattern().ignoresSafeArea()
            list
                .environment(\.colorScheme, .dark) // white text and selection on the cobalt ground
                .tint(Palette.selectionOnCobalt)
        }
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                ForEach(groups, id: \.day) { group in
                    Section {
                        ForEach(group.meetings) { MeetingRow(meeting: $0).tag($0.id) }
                    } header: {
                        Text(group.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.onCobaltSecondary)
                    }
                }
                if model.meetings.isEmpty {
                    Text("Meetings you record appear here.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.onCobaltSecondary)
                        .listRowBackground(Color.clear)
                }
            } else {
                let results = model.store.search(query, includeHidden: true, maxHitsPerMeeting: 1)
                if results.isEmpty {
                    Text("No meetings mention “\(query)”.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.onCobaltSecondary)
                }
                ForEach(results, id: \.meeting.id) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        MeetingRow(meeting: r.meeting)
                        if let hit = r.hits.first, hit.place != .title {
                            Text(hit.snippet)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.onCobaltSecondary)
                                .lineLimit(2)
                        }
                    }
                    .tag(r.meeting.id)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            Wordmark()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 4)
                .padding(.bottom, 10)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, model.recording?.meeting.id != id {
                Button("Show in Finder") { model.revealInFinder(id) }
                Divider()
                Button("Move to Trash", role: .destructive) { model.trash(id) }
            }
        }
    }

    private struct Group { var day: Date; var title: String; var meetings: [Meeting] }

    private var groups: [Group] {
        let cal = Calendar.current
        let byDay = Dictionary(grouping: model.meetings) { cal.startOfDay(for: $0.startedAt) }
        return byDay.keys.sorted(by: >).map { day in
            let title: String
            if cal.isDateInToday(day) { title = "Today" }
            else if cal.isDateInYesterday(day) { title = "Yesterday" }
            else { title = day.formatted(.dateTime.weekday(.wide).day().month(.wide)) }
            return Group(day: day, title: title, meetings: byDay[day]!)
        }
    }
}

struct MeetingRow: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting

    private var isLive: Bool { model.recording?.meeting.id == meeting.id }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isLive ? model.recording!.meeting.title : meeting.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.onCobalt)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if isLive {
                        Circle().fill(Palette.vermilion).frame(width: 6, height: 6)
                    }
                    Text(subtitle)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Palette.onCobaltSecondary)
                }
            }
            Spacer(minLength: 0)
            if meeting.hiddenFromClaude {
                TintChip().help("Hidden from Claude")
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var s = meeting.startedAt.formatted(date: .omitted, time: .shortened)
        if let d = meeting.duration { s += " · " + TranscriptFormatter.duration(d) }
        else if isLive { s += " · recording" }
        return s
    }
}
