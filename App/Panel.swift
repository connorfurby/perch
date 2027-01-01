import SwiftUI

enum Tab: String, CaseIterable {
    case now, usage, projects, today
    var name: String { rawValue.capitalized }
}

/// A chat you are about to start.
struct Compose: Equatable {
    var text = ""
    var project = ""
    /// Empty means whichever account has the most left.
    var account = ""
}

struct Panel: View {
    @ObservedObject var model: Model
    var room: CGFloat = 2000
    @AppStorage("streamer") var streamer = false
    @State var tab = Tab.now
    @State var composing: Compose?
    @State var settings = false
    /// The account whose details are open in settings.
    @State var open: String?
    var resize: (CGFloat) -> Void = { _ in }
    var close: () -> Void = {}

    var body: some View {
        ScrollView(.vertical) {
            GlassGroup {
                VStack(spacing: 10) {
                    header
                    if streamer { Hint("Streamer mode · Open Mission Control to change visibility.") } else {
                        if let t = model.trouble { Notice(text: t) { model.trouble = nil } }
                        if settings { Settings(model: model, open: $open, close: close) } else {
                            if composing != nil { Composer(model: model, compose: $composing, close: close) }
                            tabs
                            switch tab {
                            case .now: main
                            case .usage: limits
                            case .projects: Projects(model: model, close: close) { composing = Compose(project: $0) }
                            case .today: Today(model: model)
                            }
                        }
                    }
                }
            }
            .frame(width: 340)
            .padding(.horizontal, Floating.edge)
            .padding(.top, 6).padding(.bottom, 24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .font(.system(size: 13))
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                if settings { Text("Settings") } else {
                    if !model.status.needsYou.isEmpty { Image(systemName: "hand.raised.fill").foregroundStyle(.orange) }
                    Text(model.status.summary)
                }
            }
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 16).frame(height: 38)
            .glass(19)
            Spacer()
            Button { model.mission.show(); close() } label: { RoundIcon("square.grid.2x2.fill") }
                .buttonStyle(.plain).glass(19, press: true).help("Mission Control  ⌘K")
                .keyboardShortcut("k")
            if !settings && !streamer {
                Button { composing = composing == nil ? Compose() : nil } label: { RoundIcon(composing == nil ? "plus" : "minus") }
                    .buttonStyle(.plain)
                    .glass(19, press: true)
                    .help("New chat").accessibilityLabel("New chat")
            }
            if !streamer {
            Button { settings.toggle() } label: { RoundIcon(settings ? "xmark" : "gearshape.fill") }
                .buttonStyle(.plain)
                .glass(19, press: true)
                .help(settings ? "Close settings" : "Settings").accessibilityLabel(settings ? "Close settings" : "Settings")
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    HStack(spacing: 4) {
                        Text(t.name).font(.system(size: 12, weight: tab == t ? .semibold : .medium)).opacity(tab == t ? 1 : 0.7)
                        // Something there needs you.
                        if t == .usage, model.status.usage.contains(where: { $0.signIn == true }) { Circle().fill(.orange).frame(width: 6, height: 6).accessibilityLabel("An account is signed out") }
                    }
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(Color.wash(tab == t ? 0.26 : 0), in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(tab == t ? .isSelected : [])
            }
        }
        .padding(3)
        .glass(17)
    }

    @ViewBuilder private var main: some View {
        let s = model.status
        let missing = model.shown.filter { !model.connected.contains($0.id) }
        if !missing.isEmpty { Connect(model: model, missing: missing) }
        if model.shown.isEmpty {
            Hint("Perch watches Claude Code, Codex and Grok Build. Add an account in settings to begin.")
        }
        if !s.needsYou.isEmpty { Card(tint: .orange.opacity(0.22)) { rows(s.needsYou, 6) } }
        let rest = s.list(.working) + s.list(.done)
        if !rest.isEmpty || !s.list(.recent).isEmpty {
            Card {
                rows(rest, 7)
                if !s.list(.recent).isEmpty {
                    if !rest.isEmpty { Divider().padding(.horizontal, 12).padding(.vertical, 4) }
                    rows(s.list(.recent), 3)
                }
            }
        }
        if s.sessions.isEmpty, missing.isEmpty, !model.shown.isEmpty { Hint("Nothing running. Press + to start a chat.") }
    }

    /// How much of each account's plan is used.
    @ViewBuilder private var limits: some View {
        let all = model.status.usage
        if all.isEmpty { Hint("Add an account in settings to see how much of its plan is used.") }
        VStack(spacing: 10) {
            ForEach(Array(stride(from: 0, to: all.count, by: 2)), id: \.self) { i in
                HStack(spacing: 10) {
                    ForEach(all[i..<min(i + 2, all.count)]) { u in Tile(usage: u, account: model.account(u.account, u.agent), model: model, close: close) }
                }
            }
        }
    }

    @ViewBuilder private func rows(_ list: [Session], _ most: Int) -> some View {
        ForEach(list.prefix(most)) { Row(session: $0, model: model, close: close) }
        if list.count > most { Text("and \(list.count - most) more").font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 48).padding(.vertical, 4) }
    }
}

private struct RoundIcon: View {
    var name: String
    init(_ name: String) { self.name = name }
    var body: some View { Image(systemName: name).font(.system(size: 14, weight: .semibold)).frame(width: 38, height: 38).contentShape(Circle()) }
}

struct Card<Content: View>: View {
    var tint: Color?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(24, tint: tint)
    }
}

struct Hint: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).glass(24)
    }
}

struct Row: View {
    var session: Session
    @ObservedObject var model: Model
    var close: () -> Void
    @State private var over = false

    var body: some View {
        let asks = model.asks.filter { $0.session == session.id }
        let s = session, needs = s.phase.needsYou, quiet = s.phase == .recent
        VStack(alignment: .leading, spacing: 0) {
        Button { model.open(s.id); close() } label: {
            HStack(alignment: needs ? .top : .center, spacing: 10) {
                Identity(model: model, session: s).scaleEffect(0.8).frame(width: 28, height: 28).opacity(quiet ? 0.55 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.heading).fontWeight(needs ? .semibold : .medium).lineLimit(1).opacity(quiet ? 0.7 : 1)
                    HStack(spacing: 4) {
                    if s.isCloud { Image(systemName: "cloud.fill").font(.system(size: 9)).foregroundStyle(.secondary).accessibilityLabel("In the cloud") }
                    Text(needs ? "\(s.phase.label) · \(s.place)" : s.phase == .done ? "Your turn · \(s.place)" : s.activity.map { "\($0) · \(s.folder)" } ?? s.place)
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if needs, !s.detail.isEmpty, asks.isEmpty {
                        Text(s.detail)
                            .font(.system(size: 11, design: s.phase == .approval ? .monospaced : .default))
                            .lineLimit(3).multilineTextAlignment(.leading)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Color.wash(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .padding(.top, 5)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    if s.phase == .working { ProgressView().controlSize(.mini).accessibilityLabel("Working") }
                    else { Text(short(Date().timeIntervalSince(s.since))).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.wash(over ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        ForEach(asks) { a in Request(ask: a, model: model).padding(.leading, 48).padding(.trailing, 10).padding(.bottom, 8) }
        if let warning = model.warnings[s.id] {
            Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
            HStack {
                Button("Ask for help…") { model.mission.show(.relay, folder: s.cwd, session: s); close() }
                Button("Ignore") { model.ignored.insert(s.id); model.warnings[s.id] = nil }
            }.controlSize(.small)
        }
        // Out of room here, so offer the account with the most left.
        if s.hitLimit, !s.isCloud, let a = model.byRoom.first(where: { $0.id != s.account && model.rule(s.cwd).permits($0.id) && model.room($0.id) > 5 }) {
            Button("Continue in \(a.name)") { model.handOff(s, to: a); close() }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                .padding(.leading, 48).padding(.bottom, 8)
        }
        }
        .contextMenu {
            Button(quiet ? "Resume Chat" : "Open Chat") { model.open(s.id); close() }
            if !s.isCloud, !s.cwd.isEmpty {
                Button("Review Changes…") { model.mission.show(.changes, folder: s.cwd, session: s); close() }
            }
            if !s.isCloud { Menu("Continue With") {
                ForEach(model.eligible(s.cwd).filter { $0.id != s.account }) { a in Button(model.menuName(a)) { model.handOff(s, to: a); close() } }
            } }
            if !s.cwd.isEmpty, !s.isCloud { Button("Show Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) } }
            if !quiet { Button(needs ? "Already Handled" : "Hide") { model.dismiss(s) } }
        }
    }
}

/// Everything an agent wants to do, and the two buttons.
struct Request: View {
    var ask: Ask
    var model: Model

    var body: some View {
        let lines = ask.text.components(separatedBy: "\n").count, long = lines > 7 || ask.text.count > 260
        VStack(alignment: .leading, spacing: 7) {
            if !ask.reason.isEmpty { Text(ask.reason).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Group {
                if long { ScrollView(.vertical) { words }.frame(height: 130) } else { words }
            }
            .background(Color.wash(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            if long { Text("\(lines) line\(lines == 1 ? "" : "s"). Scroll to read it all.").font(.system(size: 11)).foregroundStyle(.orange) }
            HStack(spacing: 8) {
                Button("Approve") { model.decide(ask.id, true) }.buttonStyle(.borderedProminent)
                Button("Deny") { model.decide(ask.id, false) }.buttonStyle(.bordered)
            }
            .buttonBorderShape(.capsule).controlSize(.small)
        }
    }

    private var words: some View {
        Text(ask.text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One account's limits. Clicking it opens that account's website in its own browser.
private struct Tile: View {
    var usage: Usage
    var account: Account
    var model: Model
    var close: () -> Void
    private var out: Bool { usage.signIn == true }

    var body: some View {
        Button { out ? model.signIn(account) : Opener.website(account); close() } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Ring(agent: usage.agent, used: usage.tightest?.now())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(usage.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        if let t = usage.tightest {
                            Text("\(Int(t.now().rounded()))%").font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                        }
                    }
                    Spacer(minLength: 0)
                }
                VStack(spacing: 3) {
                    ForEach(usage.limits.prefix(4)) { l in
                        HStack(spacing: 5) {
                            Text(l.name).foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text("\(Int(l.now().rounded()))%").fontWeight(.semibold)
                            Text(l.resets.flatMap { $0 > Date() ? short($0.timeIntervalSinceNow) : nil } ?? "").foregroundStyle(.secondary).frame(minWidth: 42, alignment: .trailing)
                        }
                        .font(.system(size: 11)).monospacedDigit().lineLimit(1)
                    }
                }
                if let (l, t) = usage.limits.lazy.compactMap({ l in l.runsOut().map { (l, $0) } }).min(by: { $0.1 < $1.1 }) {
                    Text("At this pace, \(l.name.lowercased()) runs out in \(short(t.timeIntervalSinceNow))")
                        .font(.system(size: 11)).foregroundStyle(.orange).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                if let n = usage.note {
                    Text(usage.updated.map { "\(n). From \(short(Date().timeIntervalSince($0))) ago" } ?? n)
                        .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                if out {
                    Text("Sign In").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 24).background(Color.accentColor, in: Capsule())
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glass(24, press: true)
        .help(out ? "Sign in to \(usage.name)" : "Open \(usage.agent.name)\(account.browser.map { " in \($0.label)" } ?? "")")
        .contextMenu {
            Button("Open Website") { Opener.website(account); close() }
            Button("New Chat") { Opener.start(account); close() }
            Button("Sign In Again") { model.signIn(account); close() }
        }
    }
}

private struct Notice: View {
    var text: String
    var close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 18).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
        }
        .padding(14)
        .glass(20, tint: .orange.opacity(0.22))
    }
}

private struct Connect: View {
    var model: Model
    var missing: [Account]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Connect to see live chats").font(.system(size: 14, weight: .semibold))
                Text("Adds a small hook to each tool's settings, to see chats and pass on your answers. Remove it any time.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(missing) { a in
                HStack(spacing: 10) {
                    Badge(agent: a.agent)
                    Text(a.name == a.agent.name ? a.agent.tool : "\(a.agent.tool), \(a.name)").lineLimit(1)
                    Spacer()
                    Button("Connect") { model.connect(a, true) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                }
            }
        }
        .padding(16)
        .glass(24)
    }
}

private struct Settings: View {
    @ObservedObject var model: Model
    @Binding var open: String?
    var close: () -> Void

    var body: some View {
        Card {
            ForEach(model.shown) { a in
                AccountRow(model: model, account: a, open: $open, close: close)
            }
            Menu {
                ForEach(Agent.allCases, id: \.self) { a in Button(a.name) { open = model.add(a) } }
                let gone = model.accounts.filter(\.hidden)
                if !gone.isEmpty {
                    Section("Removed") { ForEach(gone) { a in Button("\(a.name) (\(a.agent.name))") { model.bringBack(a) } } }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .bold)).frame(width: 28, height: 28).background(Color.wash(0.22), in: Circle())
                    Text("Add account").fontWeight(.medium)
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        }
        VStack(spacing: 12) {
            toggle("Tell me when I'm needed", "Approvals, questions and errors", $model.notify)
            toggle("Approve from Perch", "Buttons for Claude Code and Codex", $model.answer)
            toggle("Tell me when a chat finishes", nil, $model.notifyDone)
            toggle("Tell me about limits", "Nearly used up, or ready again", $model.notifyLimits)
            toggle("Floating card", "Stays on screen while agents work", $model.strip)
            toggle("Keep the Mac awake", "Only while agents work", $model.awake)
            toggle("Open at login", nil, $model.atLogin)
            toggle("Send to my iPhone", "Through iCloud, for the Scriptable widget", $model.phone)
        }
        .padding(16)
        .glass(24)
        Text("Control + Option + P opens Perch from anywhere").font(.system(size: 11)).foregroundStyle(.secondary)
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(model.report(), forType: .string)
            model.trouble = "Copied. It says what Perch can see, without names, titles or keys. Paste it to Claude if something is missing."
        } label: { Text("Copy Report").fontWeight(.medium).frame(maxWidth: .infinity).frame(height: 38).contentShape(Capsule()) }
            .buttonStyle(.plain)
            .glass(19, press: true)
            .help("What Perch can and can't see, for fixing problems")
        Button { NSApp.terminate(nil) } label: { Text("Quit Perch").fontWeight(.medium).frame(maxWidth: .infinity).frame(height: 38).contentShape(Capsule()) }
            .buttonStyle(.plain)
            .glass(19, press: true)
    }

    private func toggle(_ name: String, _ more: String?, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                if let more { Text(more).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.mini)
    }
}

private struct AccountRow: View {
    @ObservedObject var model: Model
    var account: Account
    @Binding var open: String?
    var close: () -> Void

    var body: some View {
        let shown = open == account.id, email = model.emails[account.id]
        VStack(alignment: .leading, spacing: 0) {
            Button { open = shown ? nil : account.id } label: {
                HStack(spacing: 10) {
                    Badge(agent: account.agent, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(account.name).fontWeight(.medium).lineLimit(1)
                        Text([email ?? "Not signed in", account.browser?.label].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(shown ? 90 : 0))
                }
                .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if shown { details(email).padding(.leading, 48).padding(.trailing, 12).padding(.top, 4).padding(.bottom, 12) }
        }
        .background(Color.wash(shown ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func details(_ email: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            line("Name") {
                TextField("Name", text: Binding(get: { account.name }, set: { v in model.change(account.id) { $0.name = v } }))
                    .textFieldStyle(.plain).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.wash(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            line("Browser") {
                Picker("Browser", selection: Binding(get: { account.browser?.id ?? "" }, set: { v in
                    model.change(account.id) { a in a.browser = model.browsers.first { $0.id == v }; a.browserPicked = true }
                })) {
                    Text("Mac's default").tag("")
                    ForEach(model.browsers) { b in Text(b.email.map { "\(b.label) (\($0))" } ?? b.label).tag(b.id) }
                    if let b = account.browser, !model.browsers.contains(where: { $0.id == b.id }) { Text("\(b.label), missing").tag(b.id) }
                }
                .labelsHidden()
            }
            line("Live chats") {
                Toggle("Live chats", isOn: Binding(get: { model.connected.contains(account.id) }, set: { model.connect(account, $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini).frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: 8) {
                if email == nil {
                    Button("Sign In") { model.signIn(account); close() }.buttonStyle(.borderedProminent)
                } else {
                    Button("Website") { Opener.website(account); close() }
                    Button("Sign In Again") { model.signIn(account); close() }
                }
                Spacer()
                Button("Remove") { open = nil; model.remove(account) }.help("Takes it off this list. The sign-in and chats stay on your Mac.")
            }
            .buttonBorderShape(.capsule).controlSize(.small)
        }
    }

    private func line(_ name: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            control()
        }
    }
}
