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
    @State var searchOpen = false
    @FocusState var searching: Bool
    @AppStorage("streamer") var privacy = false
    @AppStorage("dense") var dense = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { model.mission.back() } label: {
                    Label("AgentsAbove", systemImage: "chevron.left").fontWeight(.medium)
                }.buttonStyle(.plain).help("Back to live chats")
                Divider().frame(height: 16)
                Text(privacy ? "Streamer mode" : draft.page.rawValue).font(.headline).lineLimit(1)
                Spacer()
                if !privacy {
                    Menu {
                        Button("Choose folder…") { choose() }
                        ForEach(model.projects.filter { !$0.root.isEmpty }) { p in
                            Button(p.name) { draft.select(p.root) }
                        }
                    } label: {
                        Label(draft.folder.isEmpty ? "Project" : (draft.folder as NSString).lastPathComponent, systemImage: "folder").lineLimit(1)
                    }.frame(maxWidth: 170).disabled(draft.busy).help(draft.folder)
                    Button { searchOpen.toggle(); if !searchOpen { query = "" } } label: { Image(systemName: "magnifyingglass") }.keyboardShortcut("k")
                    Button { go(.launch) } label: { Image(systemName: "plus") }.keyboardShortcut("n")
                }
            }.padding(.horizontal, 16).frame(height: 48)
            if !privacy {
                HStack(spacing: 3) {
                    ForEach([Page.overview, .launch, .changes, .relay, .queue, .insights]) { page in
                        Button { go(page) } label: {
                            Text(page.rawValue).font(.system(size: 12, weight: draft.page == page ? .semibold : .regular))
                                .frame(maxWidth: .infinity).frame(height: 28)
                                .background(Color.wash(draft.page == page ? 0.27 : 0), in: Capsule())
                                .contentShape(Capsule())
                        }.buttonStyle(.plain)
                    }
                    Menu("More") {
                        ForEach([Page.race, .workflow, .rules, .tools, .look]) { page in
                            Button { go(page) } label: { Label(page.rawValue, systemImage: page.symbol) }
                        }
                    }.fixedSize()
                }.padding(4).background(.quaternary, in: Capsule()).padding(.horizontal, 12).padding(.bottom, 8)
                if searchOpen {
                    TextField("Find a tool, chat, project or account", text: $query)
                        .focused($searching).onAppear { searching = true }.textFieldStyle(.roundedBorder).padding(.horizontal, 16).padding(.bottom, 8)
                        .onSubmit { if let page = pages.first { go(page) } }
                }
            }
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
                            if searchOpen {
                                ForEach(pages) { page in
                                    Button { go(page) } label: { Label(page.rawValue, systemImage: page.symbol) }.buttonStyle(.plain)
                                }
                                if !query.isEmpty { matches }
                            } else { content }
                        }.padding(dense ? 8 : 13).frame(maxWidth: .infinity, alignment: .leading)
                    }.id(draft.page)
                }
        }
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
        searchOpen = false
        searching = false
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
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
            Text("Starts while AgentsAbove is running, when the account has capacity and the folder and account are idle.").foregroundStyle(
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
