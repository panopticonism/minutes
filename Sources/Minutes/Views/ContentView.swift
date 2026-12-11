import MinutesCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView(query: query)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 400)
        } detail: {
            if let session = model.recording, model.selection == session.meeting.id {
                RecordingView(session: session)
            } else if let id = model.selection, model.meeting(id: id) != nil {
                MeetingDetailView(meetingID: id).id(id)
            } else {
                EmptyStateView()
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search meetings")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { RecordButton() }
        }
        .alert("Minutes", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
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
                Label("Stop", systemImage: "stop.circle.fill").foregroundStyle(.red)
            } else {
                Label("Record", systemImage: "record.circle")
            }
        }
        .labelStyle(.titleAndIcon)
        .disabled(model.isStarting || model.recording?.phase == .finishing)
        .help(model.isRecording ? "Stop recording (⇧⌘R)" : "Record a meeting (⇧⌘R)")
    }
}

struct EmptyStateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label(model.meetings.isEmpty ? "No meetings yet" : "No meeting selected", systemImage: "waveform")
        } description: {
            Text("Minutes records your microphone and your Mac's audio, and transcribes both on this Mac. Nothing is uploaded.")
        } actions: {
            Button("Record a Meeting") { model.toggleRecording() }
                .buttonStyle(.borderedProminent)
                .disabled(model.isRecording || model.isStarting)
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    let query: String

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                ForEach(groups, id: \.day) { group in
                    Section(group.title) {
                        ForEach(group.meetings) { MeetingRow(meeting: $0).tag($0.id) }
                    }
                }
            } else {
                let results = model.store.search(query, includeHidden: true, maxHitsPerMeeting: 1)
                if results.isEmpty {
                    Text("No matches").foregroundStyle(.secondary)
                }
                ForEach(results, id: \.meeting.id) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        MeetingRow(meeting: r.meeting)
                        if let hit = r.hits.first, hit.place != .title {
                            Text(hit.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .tag(r.meeting.id)
                }
            }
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
            else { title = day.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) }
            return Group(day: day, title: title, meetings: byDay[day]!)
        }
    }
}

struct MeetingRow: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting

    var body: some View {
        HStack(spacing: 6) {
            if model.recording?.meeting.id == meeting.id {
                Image(systemName: "record.circle.fill").foregroundStyle(.red).symbolEffect(.pulse)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.recording?.meeting.id == meeting.id ? model.recording!.meeting.title : meeting.title)
                    .lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if meeting.hiddenFromClaude {
                Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Hidden from Claude")
            }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var s = meeting.startedAt.formatted(date: .omitted, time: .shortened)
        if let d = meeting.duration { s += " · " + TranscriptFormatter.duration(d) }
        else if model.recording?.meeting.id == meeting.id { s += " · recording" }
        return s
    }
}
