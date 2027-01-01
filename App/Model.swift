import AppKit
import ServiceManagement
import UserNotifications
import WidgetKit

@MainActor
final class Model: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var status = Status()
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var connected: Set<String> = []
    @Published private(set) var emails: [String: String] = [:]
    @Published private(set) var browsers: [Browser] = []
    @Published var trouble: String?
    @Published private(set) var refreshing = false
    var changed: () -> Void = {}

    private var board = Board()
    private var usage: [String: Usage] = [:]
    private var nextFetch: [String: Date] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var busy: [String: Set<Int32>] = [:]
    private var told: [String: Date] = [:]
    private var lastWidget = Date.distantPast
    private var lastPhone = Date.distantPast
    private var lastFile = Data()
    private let prefs = UserDefaults.standard

    override init() {
        super.init()
        prefs.register(defaults: ["notify": true, "notifyDone": false, "phone": false])
    }

    // MARK: Settings

    var notify: Bool { get { prefs.bool(forKey: "notify") } set { objectWillChange.send(); prefs.set(newValue, forKey: "notify"); if newValue { askToNotify() } } }
    var notifyDone: Bool { get { prefs.bool(forKey: "notifyDone") } set { objectWillChange.send(); prefs.set(newValue, forKey: "notifyDone") } }
    var phone: Bool {
        get { prefs.bool(forKey: "phone") }
        set {
            objectWillChange.send()
            if newValue, !Phone.ready { trouble = "Install Scriptable on your iPhone and turn on iCloud for it, then try again."; return }
            prefs.set(newValue, forKey: "phone")
            if newValue { Phone.install(); lastPhone = .distantPast; publish() } else { Phone.remove() }
        }
    }
    var atLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { trouble = "macOS wouldn't change that: \(error.localizedDescription)" }
        }
    }

    // MARK: Accounts

    var shown: [Account] { accounts.filter { !$0.hidden } }
    func account(_ id: String, _ agent: Agent) -> Account { accounts.first { $0.id == id } ?? .main(agent) }

    /// Reads the accounts again, along with who they are and which browsers there are.
    func survey() {
        let saved = (try? Data(contentsOf: Paths.accounts)).flatMap { try? JSONDecoder().decode([Account].self, from: $0) } ?? []
        var list = Account.find(accounts.isEmpty ? saved : accounts)
        let found = Browsers.all()
        var who: [String: String] = [:]
        for i in list.indices {
            who[list[i].id] = list[i].email()
            if !list[i].browserPicked, let b = Account.match(who[list[i].id], found) { list[i].browser = b }
        }
        if browsers != found { browsers = found }
        if emails != who { emails = who }
        let on = Set(list.filter { Hooks.installed($0) }.map(\.id))
        if connected != on { connected = on }
        if accounts != list { accounts = list; save() }
    }

    private func save() {
        try? JSONEncoder().encode(accounts).write(to: Paths.accounts, options: .atomic)
        publish()
    }

    func change(_ id: String, _ edit: (inout Account) -> Void) {
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        edit(&accounts[i])
        save()
    }

    /// Makes the account's folder and starts listening to it. Signing in comes next.
    @discardableResult func add(_ agent: Agent) -> String {
        let a = Account.fresh(agent, among: accounts)
        do { try FileManager.default.createDirectory(atPath: a.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { trouble = error.localizedDescription }
        accounts = Account.find(accounts + [a])
        save()
        connect(a, true)
        return a.id
    }

    /// Takes an account off the list. Its folder, sign-in and chats stay where they are.
    func remove(_ a: Account) {
        connect(a, false)
        guard trouble == nil else { return }
        usage[a.id] = nil
        for s in board.sessions.values where s.account == a.id { board.sessions[s.id] = nil }
        change(a.id) { $0.hidden = true }
    }

    func bringBack(_ a: Account) { change(a.id) { $0.hidden = false }; connect(a, true) }

    func connect(_ a: Account, _ on: Bool) {
        do { try Hooks.set(a, on: on); trouble = nil } catch { trouble = error.localizedDescription }
        connected = Set(accounts.filter { Hooks.installed($0) }.map(\.id))
        if on, a.agent == .codex, trouble == nil { trouble = "One more step for \(a.name): type /hooks in Codex and trust Perch." }
        if on { askToNotify() }
    }

    // MARK: Running

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.events, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Paths.root.path)
        try? Hooks.script.write(to: Paths.hook, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Paths.hook.path)
        try? "\(getpid())\n".write(to: Paths.pid, atomically: true, encoding: .utf8)
        UNUserNotificationCenter.current().delegate = self

        if let old = Status.load() {
            for s in old.sessions { board.sessions[s.id] = s }
            for u in old.usage { usage[u.account] = u }
        }
        survey()
        // Hooks from an older Perch don't say whose they are.
        for a in accounts where connected.contains(a.id) {
            let moved = (try? Hooks.set(a, on: true)) ?? false
            if moved, a.agent == .codex { trouble = "Perch updated its Codex hook. Type /hooks in Codex and trust it again." }
        }
        drain()
        look()
        if phone, Phone.ready { Phone.install() }

        let fd = Darwin.open(Paths.events.path, O_EVTONLY)
        if fd >= 0 {
            let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            w.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.drain() } }
            w.setCancelHandler { close(fd) }
            w.resume()
            watcher = w
        }
        Task { [weak self] in
            var n = 0
            while let self {
                self.tick()
                if n % 60 == 59 { self.look() }
                n += 1
                // Quick while something is running, nearly asleep otherwise.
                let live = self.board.sessions.values.contains { $0.phase == .working || $0.phase.needsYou }
                try? await Task.sleep(for: .seconds(live ? 4 : 20), tolerance: .seconds(live ? 1 : 10))
            }
        }
    }

    /// Takes in the notes hook.sh left, oldest first.
    private func drain() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Paths.events, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let dated = files.filter { $0.pathExtension != "tmp" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()) }
            .sorted { $0.1 < $1.1 }
        guard !dated.isEmpty else { return }
        for (url, date) in dated {
            if let d = try? Data(contentsOf: url), let e = Event(file: d, from: url.pathExtension) { board.apply(e, at: date) }
            try? fm.removeItem(at: url)
        }
        publish()
    }

    private func look() {
        let list = shown
        Task.detached(priority: .utility) {
            let found = list.flatMap { Logs.sessions($0) }
            await MainActor.run {
                for s in found where self.board.sessions[s.id] == nil { self.board.sessions[s.id] = s }
                self.publish()
            }
        }
    }

    private func tick() {
        for (id, s) in board.sessions where s.pid > 0 {
            // No hook says "you approved it", but the command starting does.
            if s.phase == .approval, let t = s.waitTool, ["Bash", "shell", "exec_command", "run_terminal_command"].contains(t) {
                let kids = Processes.children(of: s.pid, since: s.since)
                if !kids.isDisjoint(with: busy[id] ?? []) { board.sessions[id]?.phase = .working; board.sessions[id]?.detail = ""; board.sessions[id]?.waitTool = nil }
                busy[id] = kids
            } else { busy[id] = nil }
            if s.agent == .claude, s.phase == .working || s.phase == .approval || s.phase == .question, !s.transcript.isEmpty,
               let m = (try? FileManager.default.attributesOfItem(atPath: s.transcript))?[.modificationDate] as? Date, m > s.since, Logs.interrupted(s.transcript) {
                board.sessions[id]?.phase = .done
                board.sessions[id]?.detail = "You stopped it"
                board.sessions[id]?.since = m
                board.sessions[id]?.waitTool = nil
            }
        }
        board.sweep(alive: Processes.alive)
        publish()
        fetch(every: board.sessions.values.contains { $0.phase == .working } ? 300 : 900)
    }

    /// Opens the sign-in, then looks often for a few minutes so the numbers appear by themselves.
    func signIn(_ a: Account) {
        Opener.signIn(a)
        signingIn[a.id] = Date().addingTimeInterval(300)
    }
    private var signingIn: [String: Date] = [:]

    func refresh() { survey(); fetch(every: 60) }

    private func fetch(every gap: TimeInterval) {
        let due = shown.filter { a in
            // While you're signing in, earlier failures don't count.
            if let until = signingIn[a.id], until > Date() { return Date().timeIntervalSince(lastTry[a.id] ?? .distantPast) >= 20 }
            if let n = nextFetch[a.id], n > Date() { return false }
            return Date().timeIntervalSince(lastTry[a.id] ?? .distantPast) >= gap
        }
        guard !due.isEmpty, !refreshing else { return }
        refreshing = true
        due.forEach { lastTry[$0.id] = Date() }
        Task {
            for a in due {
                var u = usage[a.id] ?? Usage(account: a.id, agent: a.agent, name: a.name)
                do {
                    let l = try await Fetch.limits(a)
                    if l.isEmpty { u.note = "No plan limits to show" } else { u = Usage(account: a.id, agent: a.agent, name: a.name, limits: l, updated: Date()); nextFetch[a.id] = nil; signingIn[a.id] = nil }
                } catch let f as Fetch.Failure {
                    u.note = f.note
                    u.signIn = f.signIn
                    if f.wait > 0 { nextFetch[a.id] = Date().addingTimeInterval(f.wait) }
                } catch { u.note = "Couldn't check" }
                usage[a.id] = u
            }
            refreshing = false
            publish()
        }
    }
    private var lastTry: [String: Date] = [:]

    private func publish() {
        let list = shown
        let several = Set(Agent.allCases.filter { a in list.filter { $0.agent == a }.count > 1 })
        let chats = board.sessions.values.filter { s in !accounts.contains { $0.id == s.account && $0.hidden } }.map { s in
            var s = s
            s.label = several.contains(s.agent) ? account(s.account, s.agent).name : ""
            return s
        }
        var next = Status(sessions: chats.sorted { $0.since > $1.since }, usage: list.compactMap { a in
            var u = usage[a.id]
            u?.name = a.name
            return u
        }, updated: status.updated)
        guard next != status || lastFile.isEmpty else { sync(); return }
        let urgent = next.needsYou.map(\.id) != status.needsYou.map(\.id)
        let old = status
        next.updated = Date()
        status = next
        lastFile = next.encoded()
        try? lastFile.write(to: Paths.status, options: .atomic)
        changed()
        announce(from: old)
        if urgent { lastWidget = .distantPast; lastPhone = .distantPast }
        sync()
    }

    /// Widgets get changes at once when you're needed, otherwise at a gentle pace.
    private func sync() {
        if status.updated > lastWidget, Date().timeIntervalSince(lastWidget) > 60 {
            lastWidget = Date()
            WidgetCenter.shared.reloadAllTimelines()
        }
        if phone, status.updated > lastPhone, Date().timeIntervalSince(lastPhone) > 60 {
            lastPhone = Date()
            Phone.send(status)
        }
    }

    // MARK: Notifications

    private func askToNotify() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    private func announce(from old: Status) {
        for s in status.sessions {
            let before = old.sessions.first { $0.id == s.id }
            if let before, before.phase.needsYou, !s.phase.needsYou { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [s.id]) }
            let news = s.phase.needsYou ? notify : (s.phase == .done && before?.phase == .working && s.detail != "You stopped it" && notifyDone)
            guard news, told[s.id] != s.since, before?.phase != s.phase || before?.since != s.since, Date().timeIntervalSince(s.since) < 60 else { continue }
            told[s.id] = s.since
            // A moment's grace: what you answer straight away needn't be announced.
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard let now = board.sessions[s.id], now.phase == s.phase, now.since == s.since else { return }
                let c = UNMutableNotificationContent()
                c.title = "\(s.label.isEmpty ? s.agent.tool : "\(s.agent.tool), \(s.label)"): \(s.phase.label.lowercased())"
                c.subtitle = s.heading
                c.body = s.detail
                c.sound = .default
                c.threadIdentifier = s.id
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: s.id, content: c, trigger: nil))
            }
        }
    }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let id = r.notification.request.identifier
        await MainActor.run { self.open(id) }
    }

    // MARK: Things you click

    func open(_ id: String) {
        guard let s = board.sessions[id] else { return }
        Opener.open(s, account(s.account, s.agent))
        // An error has nothing to answer, so seeing it is enough.
        if s.phase == .failed { board.sessions[id]?.phase = .done; publish() }
    }

    func dismiss(_ s: Session) {
        board.sessions[s.id]?.phase = s.phase.needsYou ? .working : .recent
        board.sessions[s.id]?.waitTool = nil
        publish()
    }

    /// For pictures of the app: made-up chats, nothing saved.
    func pretend(_ s: Status) {
        status = s
        accounts = s.usage.map { Account(id: $0.account, agent: $0.agent, name: $0.name, folder: "/tmp") }
        connected = Set(accounts.map(\.id))
        let chrome = "/Applications/Google Chrome.app"
        browsers = [Browser(app: chrome, name: "Chrome", profile: "Default", profileName: "Personal"), Browser(app: chrome, name: "Chrome", profile: "Profile 1", profileName: "Work"), Browser(app: "/Applications/Safari.app", name: "Safari")]
        emails = ["claude": "me@work.com", "claude-2": "me@home.com", "codex": "me@home.com"]
        for i in accounts.indices { accounts[i].browser = accounts[i].id == "claude" ? browsers[1] : accounts[i].agent == .grok ? browsers[2] : browsers[0] }
    }
}

/// The phone widget is a small script in the free Scriptable app. iCloud carries both the
/// script and the numbers, so there is no server and no account to make.
enum Phone {
    static let folder = Paths.home.appendingPathComponent("Library/Mobile Documents/iCloud~dk~simonbs~Scriptable/Documents")
    static var ready: Bool { FileManager.default.fileExists(atPath: folder.path) }
    static func install() {
        guard let js = Bundle.main.url(forResource: "Perch", withExtension: "js"), let d = try? Data(contentsOf: js) else { return }
        try? d.write(to: folder.appendingPathComponent("Perch.js"), options: .atomic)
    }
    static func remove() { for f in ["Perch.js", "perch.json"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f)) } }

    /// Only what the widget draws. Folder paths, commands and process details stay on the Mac.
    static func send(_ s: Status) {
        let iso = ISO8601DateFormatter()
        let j: [String: Any] = [
            "updated": iso.string(from: Date()),
            "sessions": s.sessions.filter { $0.phase != .recent }.prefix(12).map { ["agent": $0.agent.rawValue, "title": $0.heading, "phase": $0.phase.rawValue, "label": $0.phase.label, "since": iso.string(from: $0.since)] },
            "usage": s.usage.prefix(5).map { u in ["agent": u.agent.rawValue, "name": u.name, "limits": u.limits.prefix(2).map { l in
                ["name": l.name, "used": l.used, "resets": l.resets.map { iso.string(from: $0) } ?? ""] as [String: Any] }] as [String: Any] },
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys]) else { return }
        DispatchQueue.global(qos: .utility).async { try? d.write(to: folder.appendingPathComponent("perch.json"), options: .atomic) }
    }
}
