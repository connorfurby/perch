import SwiftUI

struct Surface<Content: View>: View {
    var title: String
    var icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(.primary)
            content
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.68), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }
}

struct Dashboard: View {
    @ObservedObject var model: Model
    @ObservedObject var draft: Draft
    @State var query = ""
    @FocusState var searching: Bool
    @AppStorage("streamer") var privacy = false
    @AppStorage("dense") var dense = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Label("Perch", systemImage: "bird.fill").font(.title2.bold()).padding(.horizontal, 10)
                TextField("Search   ⌘K", text: $query).textFieldStyle(.roundedBorder).focused($searching)
                    .onSubmit { if let p = pages.first { go(p) } }
                    .disabled(privacy)
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(pages) { page in
                            if query.isEmpty {
                                if page == .overview { caption("Workspace") }
                                if page == .race { caption("Automation") }
                                if page == .insights { caption("Manage") }
                            }
                            Button {
                                go(page)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: page.symbol).frame(width: 18)
                                    Text(page.rawValue)
                                    Spacer()
                                    if page == .queue && !model.flight.queue.isEmpty {
                                        Text("\(model.flight.queue.count)").monospacedDigit()
                                    }
                                }
                                .padding(.horizontal, 10).frame(height: dense ? 27 : 34)
                                .foregroundStyle(draft.page == page ? Color.white : Color.primary)
                                .background(draft.page == page ? Color.indigo : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if !query.isEmpty && !privacy { matches }
                    }
                }
                Label(model.status.summary, systemImage: model.status.needsYou.isEmpty ? "checkmark.circle" : "hand.raised.fill")
                    .foregroundStyle(model.status.needsYou.isEmpty ? Color.secondary : Color.orange).padding(.leading, 8)
            }
            .padding(14).frame(width: 210).background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(privacy ? "Streamer mode" : draft.page.rawValue).font(.title.bold())
                    Spacer()
                    if !privacy {
                        Menu {
                            Button("Choose folder…") { choose() }
                            ForEach(model.projects.filter { !$0.root.isEmpty }) { p in
                                Button(p.name) { draft.select(p.root) }
                            }
                        } label: {
                            Label(
                                draft.folder.isEmpty ? "Choose project" : (draft.folder as NSString).lastPathComponent,
                                systemImage: "folder"
                            )
                            .lineLimit(1)
                        }.frame(maxWidth: 220).disabled(draft.busy).help(draft.folder)
                        Button {
                            go(.launch)
                        } label: {
                            Image(systemName: "plus")
                        }.help("New task").keyboardShortcut("n")
                    }
                }.padding(.horizontal, 24).padding(.vertical, 14)
                Divider()
                if privacy {
                    VStack(spacing: 18) {
                        Image(systemName: "eye.slash").font(.largeTitle)
                        Text(model.status.summary).font(.title)
                        Button("Turn off streamer mode") { privacy = false }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: dense ? 9 : 16) {
                            if draft.busy {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text(draft.progress)
                                }
                            }
                            if !draft.error.isEmpty {
                                HStack {
                                    Text(draft.error).foregroundStyle(.orange).textSelection(.enabled)
                                    Spacer()
                                    Button("Dismiss") { draft.error = "" }
                                }
                            }
                            content
                        }.padding(dense ? 14 : 24).frame(maxWidth: .infinity, alignment: .leading)
                    }.id(draft.page)
                }
            }.background(
                LinearGradient(
                    colors: [.indigo.opacity(0.075), .teal.opacity(0.035), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .background(Button("") { searching = true }.keyboardShortcut("k").hidden())
        .tint(.indigo)
    }

    var pages: [Page] { Page.allCases.filter { query.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(query) } }
    func caption(_ name: String) -> some View {
        Text(name.uppercased()).font(.caption2.bold()).tracking(1.2).foregroundStyle(.secondary).padding(.leading, 10).padding(.top, 12)
            .padding(.bottom, 4)
    }
    func go(_ page: Page) {
        draft.page = page
        query = ""
        searching = false
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { draft.select(url.path) }
    }
    @ViewBuilder var matches: some View {
        caption("Chats")
        ForEach(model.status.sessions.filter { $0.heading.localizedCaseInsensitiveContains(query) }) { s in
            Button(s.heading) { model.open(s.id) }.lineLimit(2).buttonStyle(.plain).padding(6)
        }
        caption("Projects")
        ForEach(model.projects.filter { $0.name.localizedCaseInsensitiveContains(query) }) { p in
            Button(p.name) {
                draft.select(p.root)
                go(.launch)
            }.buttonStyle(.plain).padding(6)
        }
        caption("Accounts")
        ForEach(model.shown.filter { $0.name.localizedCaseInsensitiveContains(query) }) { a in
            Button(a.name) { Opener.website(a) }.buttonStyle(.plain).padding(6)
        }
    }

    @ViewBuilder var content: some View {
        switch draft.page {
        case .overview: overview
        case .queue: queue
        case .insights: Insights(model: model)
        case .look: Appearance(model: model)
        case .tools: Integrations(model: model, draft: draft)
        default:
            if draft.folder.isEmpty {
                ContentUnavailableView {
                    Label("Choose a workspace", systemImage: "folder.badge.plus")
                } description: {
                    Text("Pick a local folder or a recent project to get started.")
                } actions: {
                    Button("Browse…") { choose() }.buttonStyle(.borderedProminent)
                }
            } else {
                Text(draft.folder).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Workspace(model: model, draft: draft).id(draft.folder)
            }
        }
    }
    var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                metric("Working", "\(model.status.list(.working).count)", .teal)
                metric("Needs you", "\(model.status.needsYou.count)", .orange)
                metric("Today", worked(model.book.days[Book.day(Date())]?.total ?? 0), .indigo)
            }
            Surface(title: "Live sessions", icon: "waveform.path.ecg") {
                let live = model.status.needsYou + model.status.list(.working)
                if live.isEmpty { Text("All quiet. Start a task or open a recent chat.").foregroundStyle(.secondary) }
                ForEach(live) { s in sessionRow(s) }
            }
            Surface(title: "Last 12 hours", icon: "sunrise") {
                ForEach(model.status.list(.done, .recent).filter { Date().timeIntervalSince($0.updated) < 43200 }.prefix(15)) { s in
                    sessionRow(s)
                }
                if model.status.list(.done, .recent).isEmpty { Text("Completed chats will appear here.").foregroundStyle(.secondary) }
            }
        }
    }
    func metric(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.system(size: 27, weight: .semibold, design: .rounded)).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background(
            color.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }
    @ViewBuilder func sessionRow(_ s: Session) -> some View {
        HStack {
            Identity(model: model, session: s)
            VStack(alignment: .leading, spacing: 3) {
                Text(s.heading).fontWeight(.medium).lineLimit(1)
                Text(s.activity ?? (s.detail.isEmpty ? s.phase.label : s.detail)).lineLimit(dense ? 1 : 3).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let issue = model.warnings[s.id] { Text(issue).foregroundStyle(.orange) }
            }
            Spacer()
            Text(s.updated, style: .relative).font(.caption).foregroundStyle(.secondary)
            Button("Open") { model.open(s.id) }
            if !s.isCloud && !s.cwd.isEmpty {
                Button("Diff") { model.mission.show(.changes, folder: s.cwd, session: s) }
                Button("Relay") { model.mission.show(.relay, folder: s.cwd, session: s) }
            }
        }
        ForEach(model.asks.filter { $0.session == s.id }) { a in Request(ask: a, model: model) }
        Divider()
    }
    var queue: some View {
        Surface(title: "Scheduled tasks", icon: "clock") {
            Text("Starts while Perch is running, when the account has capacity and the folder and account are idle.").foregroundStyle(
                .secondary)
            ForEach(model.flight.queue) { item in
                Divider()
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.task).lineLimit(3)
                        Text("\(item.account) · \(item.folder) · \(item.date.formatted())").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel") { model.flight.queue.removeAll { $0.id == item.id } }
                }
            }
            Button("Schedule a task…") { go(.launch) }
        }
    }
}
