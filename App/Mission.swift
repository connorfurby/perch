import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case launch = "Launch"
    case changes = "Changes"
    case relay = "Relay"
    case race = "Worktrees & races"
    case workflow = "Workflows"
    case queue = "Queue"
    case insights = "Insights"
    case rules = "Project rules"
    case tools = "Integrations"
    case look = "Appearance"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .launch: return "paperplane"
        case .changes: return "plusminus.square"
        case .relay: return "arrow.left.arrow.right"
        case .race: return "flag.checkered"
        case .workflow: return "point.3.connected.trianglepath.dotted"
        case .queue: return "clock"
        case .insights: return "chart.bar"
        case .rules: return "lock.shield"
        case .tools: return "puzzlepiece.extension"
        case .look: return "paintpalette"
        }
    }
}

@MainActor
final class MissionWindow {
    unowned let model: Model
    private var window: NSWindow?
    let draft = Draft()
    init(model: Model) { self.model = model }
    func show(_ page: Page = .overview, folder: String = "", session: Session? = nil, account: String = "") {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Perch"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = .fullScreenPrimary
            w.minSize = NSSize(width: 840, height: 540)
            w.contentView = NSHostingView(rootView: Dashboard(model: model, draft: draft))
            w.center()
            w.setFrameAutosaveName("Mission")
            window = w
        }
        draft.page = page
        if !folder.isEmpty { draft.select(folder) }
        if let session { draft.session = session }
        if page == .relay, let session {
            draft.destination = account
            draft.brief = ""
            draft.prepare(session)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class Draft: ObservableObject {
    @Published var page: Page = .overview
    @Published var folder = ""
    @Published var isolate = false
    @Published var task = ""
    @Published var session: Session?
    @Published var destination = ""
    @Published var brief = ""
    @Published var progress = ""
    @Published var error = ""
    @Published var report = ""
    @Published var busy = false
    private var request = UUID()
    func select(_ path: String) {
        guard path != folder else { return }
        folder = path
        session = nil
        brief = ""
        destination = ""
        task = ""
        report = ""
        error = ""
        request = UUID()
    }
    func prepare(_ s: Session) {
        let token = UUID()
        request = token
        Task {
            let text = await relayText(s)
            if request == token { brief = text }
        }
    }
    func run(_ label: String, work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = ""
        progress = label
        Task {
            defer {
                busy = false
                progress = ""
            }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

func probe(_ session: Session) -> Probe {
    guard !session.transcript.isEmpty else { return Probe([]) }
    return Probe(Live.lines(Logs.tail(URL(fileURLWithPath: session.transcript), 600_000)))
}

func relayText(_ s: Session) async -> String {
    await Task.detached {
        let story = Logs.story(s.transcript, s.agent)
        let base = Live.brief(s, asked: story.asked, said: story.said.isEmpty ? s.detail : story.said)
        return base + probe(s).summary
    }.value
}

extension Model {
    func policyKey(_ folder: String) -> String {
        let root = places[folder]?.root ?? folder
        let parent = flight.trees.first { $0.path == root || root.hasPrefix($0.path + "/") }?.origin ?? root
        if flight.rules[parent] != nil { return parent }
        return flight.rules.keys.filter { !$0.isEmpty && parent.hasPrefix($0 + "/") }.max { $0.count < $1.count } ?? parent
    }
    func rule(_ folder: String) -> Policy { flight.rules[policyKey(folder)] ?? Policy() }
    func eligible(_ folder: String) -> [Account] { shown.filter { rule(folder).permits($0.id) } }
    func routed(_ folder: String, _ route: Route = .capacity) -> Account? {
        route.pick(eligible(folder), usage: status.usage, preferences: rule(folder).routes)
    }
    func launch(_ id: String, _ folder: String, _ prompt: String) throws {
        if !folder.isEmpty {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &directory), directory.boolValue else {
                throw FlightError("The selected folder is unavailable.")
            }
        }
        guard let a = eligible(folder).first(where: { $0.id == id }) else {
            throw FlightError("Choose an allowed account in Project rules.")
        }
        let text = rule(folder).prompt(prompt)
        guard text.utf8.count < 100_000 else { throw FlightError("Shorten the prompt or patch to under 100 KB.") }
        guard Opener.start(a, folder: folder, prompt: text) else { throw FlightError("Could not open Terminal.") }
    }
    func transitions(_ old: Status) {
        let ids = Set(status.sessions.map(\.id))
        if baselines.keys.contains(where: { !ids.contains($0) }) { baselines = baselines.filter { ids.contains($0.key) } }
        for s in status.sessions where !s.isCloud {
            let previous = old.sessions.first { $0.id == s.id }
            if s.phase == .working, previous?.phase != .working {
                ignored.remove(s.id)
                if !s.cwd.isEmpty, baselines[s.id] == nil {
                    Task {
                        let hash = await Task.detached { try? Repository(folder: s.cwd).head() }.value
                        baselines[s.id] = hash
                    }
                }
            }
            if s.phase == .done, previous?.phase == .working {
                if let i = flight.trees.firstIndex(where: { $0.path == s.cwd && $0.account == s.account && $0.finished == nil }) {
                    flight.trees[i].finished = Date()
                }
                completion = s
                if let sound = flight.chimes[s.agent.rawValue], !sound.isEmpty { NSSound(named: NSSound.Name(sound))?.play() }
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    if completion == s {
                        completion = nil
                        changed()
                    }
                }
            }
            if s.hitLimit, previous?.phase == .working, !s.cwd.isEmpty {
                let policy = rule(s.cwd)
                guard !s.account.isEmpty, policy.relayFrom == s.account, policy.relayTo != s.account,
                    !policy.relayTo.isEmpty, policy.permits(s.account), policy.permits(policy.relayTo),
                    flight.relayed[s.id] != s.since, ready(policy.relayTo)
                else { continue }
                flight.relayed[s.id] = s.since
                Task {
                    let text = await relayText(s)
                    guard status.sessions.contains(where: { $0.id == s.id && $0.hitLimit && $0.since == s.since }),
                        rule(s.cwd).relayTo == policy.relayTo, rule(s.cwd).relayFrom == s.account
                    else { return }
                    do { try launch(policy.relayTo, s.cwd, text) } catch { trouble = error.localizedDescription }
                }
            }
        }
    }
    func ready(_ account: String) -> Bool {
        status.usage.contains {
            $0.account == account && $0.signIn != true && $0.note == nil && $0.room > 5
                && Date().timeIntervalSince($0.updated ?? .distantPast) < 900
        }
    }
    func monitor() {
        let now = Date()
        guard !checking, now >= nextCheck else { return }
        nextCheck = now.addingTimeInterval(25)
        checking = true
        let live = status.list(.working)
        var history = flight.history
        var alerts = [String: String]()
        for u in status.usage {
            guard let date = u.updated, date > now.addingTimeInterval(-1800) else { continue }
            let sessions = live.filter { $0.account == u.id }
            for l in u.limits {
                let last = history.last { $0.account == u.id && $0.window == l.name }
                guard last?.date != date else { continue }
                if let last, last.reset == l.resets, date.timeIntervalSince(last.date) < 610,
                    l.used - last.percent >= 15, sessions.count == 1
                {
                    alerts[sessions[0].id] = "Account usage jumped \(Int(l.used - last.percent)) points in under 11 minutes"
                }
                history.append(
                    Reading(
                        date: date, account: u.id, percent: l.used, window: l.name, reset: l.resets,
                        projects: Array(Set(sessions.compactMap(\.project)))))
            }
        }
        if history.count != flight.history.count { flight.history = history.filter { now.timeIntervalSince($0.date) < 60 * 86400 } }
        let active = live + status.list(.approval, .question)
        for item in flight.queue
        where item.date <= now && ready(item.account)
            && !active.contains(where: {
                (places[$0.cwd]?.root ?? $0.cwd) == (places[item.folder]?.root ?? item.folder) || $0.account == item.account
            })
        {
            do {
                try launch(item.account, item.folder, item.task)
                flight.queue.removeAll { $0.id == item.id }
            } catch { trouble = error.localizedDescription }
            break
        }
        Task {
            for s in live where !s.isCloud && !ignored.contains(s.id) {
                if now.timeIntervalSince(s.updated) > 480 {
                    alerts[s.id] = "No recorded activity for \(short(now.timeIntervalSince(s.updated)))"
                } else if let issue = await Task.detached(operation: { probe(s).warning }).value {
                    alerts[s.id] = issue
                }
            }
            alerts = alerts.filter { key, _ in !ignored.contains(key) && status.list(.working).contains { $0.id == key } }
            if notify {
                for (id, message) in alerts where warnings[id] == nil {
                    tell(id, "An agent may be stuck", privateMode ? "Open Perch to check." : message)
                }
            }
            warnings = alerts
            checking = false
        }
    }
}
