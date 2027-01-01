import SwiftUI

/// Start a chat: what to do, in which project, on which account.
struct Composer: View {
    @ObservedObject var model: Model
    @Binding var compose: Compose?
    var close: () -> Void
    @FocusState private var typing: Bool

    private var c: Binding<Compose> { Binding(get: { compose ?? Compose() }, set: { compose = $0 }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("What needs doing?", text: c.text, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(2...6).focused($typing)
                .padding(10)
                .background(Color.wash(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onSubmit(start)
            HStack(spacing: 8) {
                Picker("Project", selection: c.project) {
                    Text("No project").tag("")
                    ForEach(model.projects.filter { !$0.root.isEmpty }) { Text($0.name).tag($0.id) }
                }
                Picker("Account", selection: c.account) {
                    Text(model.routed(model.book.projects[c.wrappedValue.project]?.root ?? "").map { "Auto: \($0.name)" } ?? "Any account").tag("")
                    ForEach(model.eligible(model.book.projects[c.wrappedValue.project]?.root ?? "")) { Text(model.menuName($0)).tag($0.id) }
                }
            }
            .labelsHidden().controlSize(.small)
            HStack {
                Button("More options…") {
                    model.mission.show(.launch, folder: model.book.projects[c.wrappedValue.project]?.root ?? "")
                    model.mission.draft.task = c.wrappedValue.text
                    close()
                }
                Spacer()
                Button("Start", action: start).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
            }
        }
        .padding(14)
        .glass(24)
        .onAppear { typing = true }
    }

    private func start() {
        let now = c.wrappedValue
        let folder = model.book.projects[now.project]?.root ?? ""
        guard let a = now.account.isEmpty ? model.routed(folder) : model.eligible(folder).first(where: { $0.id == now.account }) else {
            model.trouble = "No available account. Check Project rules or choose another account."
            return
        }
        do { try model.launch(a.id, folder, now.text) } catch { model.trouble = error.localizedDescription; return }
        compose = nil
        close()
    }
}

/// Every project, with its chats from all your accounts in one place.
struct Projects: View {
    @ObservedObject var model: Model
    var close: () -> Void
    var start: (String) -> Void
    @State private var open: String?

    var body: some View {
        let all = model.projects
        if all.isEmpty { Hint("A project is a Git repository your agents work in, on this Mac or in Claude Code's cloud. The same repository counts as one project, whichever account or tool is using it.") }
        else {
            Card { ForEach(all.prefix(12)) { p in row(p, open ?? all[0].id == p.id) } }
        }
    }

    private func row(_ p: Project, _ shown: Bool) -> some View {
        let chats = model.chats(p), working = chats.filter { $0.phase == .working }.count, needs = chats.filter { $0.phase.needsYou }.count
        let agents = Agent.allCases.filter { a in p.accounts.contains { model.account($0, a).agent == a && $0.hasPrefix(a.rawValue) } }
        return VStack(alignment: .leading, spacing: 0) {
            Button { open = shown ? "" : p.id } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 4) { ForEach(agents, id: \.self) { Badge(agent: $0, size: 24) } }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).fontWeight(.medium).lineLimit(1)
                        Text([needs > 0 ? "\(needs) waiting" : nil, working > 0 ? "\(working) working" : nil,
                              p.accounts.count > 1 ? "\(p.accounts.count) accounts" : p.accounts.first.flatMap { id in model.accounts.first { $0.id == id }?.name },
                              p.minutes >= 1 ? worked(p.minutes) : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(needs > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(shown ? 90 : 0))
                }
                .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if shown {
                if model.clash(p) {
                    Button("Start in an isolated worktree…") { model.mission.show(.launch, folder: p.root); model.mission.draft.isolate = true; close() }
                    Label("Two agents are changing the same folder", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11)).foregroundStyle(.orange).padding(.horizontal, 12).padding(.vertical, 4)
                }
                ForEach(chats.prefix(5)) { s in
                    Row(session: s, model: model, close: close)
                    if let b = s.branch, b != "main", b != "master" {
                        Label(b, systemImage: "arrow.triangle.branch").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 48).padding(.bottom, 4)
                    }
                }
                HStack(spacing: 8) {
                    if p.root.isEmpty {
                        Button("New Cloud Chat") { if let a = model.shown.first(where: { p.accounts.contains($0.id) && $0.agent == .claude }) { Opener.website(a, "https://claude.ai/code"); close() } }
                    } else {
                        Button("New Chat") { start(p.id) }
                        Button("Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: p.root)) }
                    }
                    Spacer()
                    Menu("Join") {
                        Text("Show as part of")
                        ForEach(model.projects.filter { $0.id != p.id }) { to in Button(to.name) { open = to.id; model.join(p, to: to) } }
                        if model.joined(p) { Divider(); Button("Separate Again") { model.split(p) } }
                    }
                    .fixedSize().help("Treat two projects as one")
                }
                .buttonBorderShape(.capsule).controlSize(.small)
                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 10)
            }
        }
        .background(Color.wash(shown ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// How much your agents got done.
struct Today: View {
    @ObservedObject var model: Model
    @State private var over: Int?

    var body: some View {
        let d = model.book.days[Book.day(Date())] ?? Day()
        let week = (0..<7).reduce(0.0) { $0 + (model.book.days[Book.day(Date().addingTimeInterval(Double(-$1) * 86400))]?.total ?? 0) }
        if week < 1 { Hint("This counts from now on, while Perch is open. Once an agent has worked for a minute, you'll see how long, when, and on what.") }
        else {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(worked(d.total)).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(over.map { "\(clock($0)): \(worked(d.hours[$0]))" } ?? "of agent work today · \(d.chats.count) chat\(d.chats.count == 1 ? "" : "s") · \(worked(week)) in 7 days")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                chart(d)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).glass(24)
            if d.total >= 1 {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Agent.allCases.filter { d.agents[$0.rawValue] ?? 0 >= 1 }, id: \.self) { a in
                        HStack(spacing: 8) { Badge(agent: a, size: 20); Text(a.name); Spacer(); Text(worked(d.agents[a.rawValue] ?? 0)).monospacedDigit().foregroundStyle(.secondary) }
                    }
                    Divider()
                    ForEach(d.projects.filter { $0.value >= 1 }.sorted { $0.value > $1.value }.prefix(5), id: \.key) { k, m in
                        HStack { Text(model.book.projects[model.book.key(k)]?.name ?? (k as NSString).lastPathComponent).lineLimit(1); Spacer(); Text(worked(m)).monospacedDigit().foregroundStyle(.secondary) }
                    }
                }
                .font(.system(size: 12)).padding(16).glass(24)
            }
        }
    }

    private func clock(_ h: Int) -> String { h == 0 ? "12 AM" : h < 12 ? "\(h) AM" : h == 12 ? "12 PM" : "\(h - 12) PM" }

    private func chart(_ d: Day) -> some View {
        let top = max(d.hours.max() ?? 0, 10)
        return VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<24, id: \.self) { h in
                    ZStack(alignment: .bottom) {
                        Color.clear
                        UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                            .fill(d.hours[h] > 0 ? AnyShapeStyle(Color.accentColor.opacity(over == nil || over == h ? 1 : 0.45)) : AnyShapeStyle(Color.wash(0.35)))
                            .frame(height: d.hours[h] > 0 ? max(3, 64 * d.hours[h] / top) : 2)
                    }
                    .contentShape(Rectangle())
                    .onHover { over = $0 ? h : (over == h ? nil : over) }
                    .accessibilityElement().accessibilityLabel("\(clock(h)), \(worked(d.hours[h]))")
                }
            }
            .frame(height: 64)
            HStack(spacing: 0) {
                ForEach([0, 6, 12, 18], id: \.self) { Text(clock($0)).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}
