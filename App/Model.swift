import AppKit
import ServiceManagement
import UserNotifications
import WidgetKit

@MainActor
final class Model: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var flight = FlightBook.load() {
        didSet { do { try flight.save() } catch { trouble = error.localizedDescription } }
    }
    @Published var warnings = [String:String]()
    @Published var baselines = [String:String]()
    @Published var completion: Session?
    var ignored = Set<String>()
    var checking = false
    var nextCheck = Date.distantPast
    let mission = MenuNavigation()
    var privateMode: Bool { UserDefaults.standard.bool(forKey: "streamer") }
    @Published private(set) var status = Status()
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var connected: Set<String> = []
    @Published private(set) var emails: [String: String] = [:]
    @Published private(set) var browsers: [Browser] = []
    @Published var trouble: String?
    @Published private(set) var book = Book()
    /// What you can approve or deny from here, oldest first.
    @Published private(set) var asks: [Ask] = []
    private var askedAt = Date.distantPast
    /// The project each folder belongs to.
    @Published private(set) var places: [String: Place] = [:]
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
    private let watch = Watch()
    private var codexSources = [String:String]()
    private let atlas = Atlas()
    private var eyes: Eyes?
    private var watched: [String] = []
    private var looking = false
    private var cloudPlaces: [String: Place] = [:]
    private var nextCloud: [String: Date] = [:]
    private var cloudBusy: Set<String> = []
    private var lookAgain = false
    private var counted = Date()
    private var bookSaved = Date()
    private var full: Set<String> = []
    private var warned: Set<String>?
    private var awakeNow: NSObjectProtocol?
    private var gist = ""
    private let prefs = UserDefaults.standard

    override init() {
        super.init()
        prefs.register(defaults: ["notify": true, "notifyDone": false, "notifyLimits": true, "strip": true, "answer": true, "awake": false, "phone": false])
    }

    // MARK: Settings

    var notify: Bool { get { prefs.bool(forKey: "notify") } set { objectWillChange.send(); prefs.set(newValue, forKey: "notify"); if newValue { askToNotify() } } }
    var notifyDone: Bool { get { prefs.bool(forKey: "notifyDone") } set { objectWillChange.send(); prefs.set(newValue, forKey: "notifyDone") } }
    var notifyLimits: Bool { get { prefs.bool(forKey: "notifyLimits") } set { objectWillChange.send(); prefs.set(newValue, forKey: "notifyLimits"); if newValue { askToNotify() } } }
    var strip: Bool { get { prefs.bool(forKey: "strip") } set { objectWillChange.send(); prefs.set(newValue, forKey: "strip"); changed() } }
    /// Buttons for approvals. Off means AgentsAbove only ever watches.
    var answer: Bool {
        get { prefs.bool(forKey: "answer") }
        set { objectWillChange.send(); prefs.set(newValue, forKey: "answer"); if !newValue { asks.forEach { Ask.write(.pass, $0.id) }; asks = [] } }
    }
    var awake: Bool { get { prefs.bool(forKey: "awake") } set { objectWillChange.send(); prefs.set(newValue, forKey: "awake"); stayAwake() } }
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
        watchFolders()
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
        if on, a.agent == .codex, trouble == nil { trouble = "One more step for \(a.name): type /hooks in Codex and trust AgentsAbove." }
        if on { askToNotify() }
    }

    // MARK: Running

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.events, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Paths.root.path)
        // Nobody is waiting for answers from last time.
        try? fm.removeItem(at: Paths.answers)
        try? fm.createDirectory(at: Paths.answers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Hooks.script.write(to: Paths.hook, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Paths.hook.path)
        try? "\(getpid())\n".write(to: Paths.pid, atomically: true, encoding: .utf8)
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Never from a locked screen.
        let yes = UNNotificationAction(identifier: "allow", title: "Approve", options: [.authenticationRequired])
        let no = UNNotificationAction(identifier: "deny", title: "Deny", options: [.authenticationRequired])
        let relay = UNNotificationAction(identifier: "relay", title: "Review Handoff", options: [.authenticationRequired, .foreground])
        let wait = UNNotificationAction(identifier: "wait", title: "Wait for Reset", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "ask", actions: [yes, no], intentIdentifiers: []),
            UNNotificationCategory(identifier: "limit", actions: [relay, wait], intentIdentifiers: [])
        ])
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { self?.stepAside(app) }
        }

        if let old = Status.load() {
            for s in old.sessions { board.sessions[s.id] = s }
            for u in old.usage { usage[u.account] = u }
        }
        if let d = try? Data(contentsOf: Paths.book), let b = try? JSONDecoder().decode(Book.self, from: d) { book = b; book.weed() }
        survey()
        // Hooks from an older AgentsAbove don't say whose they are.
        for a in accounts where connected.contains(a.id) {
            let moved = (try? Hooks.set(a, on: true)) ?? false
            if moved, a.agent == .codex { trouble = "AgentsAbove updated its Codex hook. Type /hooks in Codex and trust it again." }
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
        // Desktop updates the SQLite WAL in place, which can coalesce file events.
        Task { [weak self] in
            while let self {
                try? await Task.sleep(for: .seconds(2))
                if self.shown.contains(where: { $0.agent == .codex }) { self.scan() }
                else if FileManager.default.fileExists(atPath: Account.main(.codex).folder),
                        !self.accounts.contains(where: { $0.agent == .codex && $0.isMain }) { self.survey() }
            }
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
            if let d = try? Data(contentsOf: url), let e = Event(file: d, from: url.pathExtension, named: url.deletingPathExtension().lastPathComponent) { board.apply(e, at: date); take(e, at: date) }
            try? fm.removeItem(at: url)
        }
        publish()
    }

    /// Listens to the folders the tools write in.
    private func watchFolders() {
        let list = shown, folders = list.map(\.folder)
        guard folders != watched else { return }
        watched = folders
        eyes = Eyes(folders) { [weak self] paths in
            MainActor.assumeIsolated {
                guard let self else { return }
                let chats = paths.filter {
                    $0.contains("/projects/") || $0.contains("/sessions/") ||
                    ($0.contains(".sqlite") && ($0.contains("/thread_history_") || $0.contains("/state_")) && !$0.hasSuffix("-shm"))
                }
                guard !chats.isEmpty else { return }
                Task { await self.watch.touch(chats, list); self.scan() }
            }
        }
        scan()
    }

    /// Asks the tools' files what is running right now. At most one look at a time, and a
    /// short rest after each.
    private func scan() {
        guard !looking else { lookAgain = true; return }
        looking = true
        let list = shown
        Task {
            for s in await watch.look(list) { board.observe(s) }
            codexSources = await watch.diagnostics
            count()
            publish()
            try? await Task.sleep(for: .seconds(1.5))
            looking = false
            if lookAgain { lookAgain = false; scan() }
        }
        map()
    }

    /// Claude Code's cloud chats: twice a minute while one runs, otherwise about once.
    private func askCloud(now: Bool = false) {
        for a in shown where a.agent == .claude && !cloudBusy.contains(a.id) {
            if !now, let n = nextCloud[a.id], n > Date() { continue }
            cloudBusy.insert(a.id)
            Task {
                let list = await Fetch.cloud(a)
                cloudBusy.remove(a.id)
                let live = list?.contains { $0.phase == .working } ?? false
                nextCloud[a.id] = Date().addingTimeInterval(live ? 25 : list == nil ? 120 : 60)
                guard let list, shown.contains(where: { $0.id == a.id }) else { return }
                board.cloud(list, account: a.id)
                for c in list { if let p = c.place { cloudPlaces[c.cwd] = p; places[c.cwd] = p } }
                count()
                publish()
            }
        }
    }

    private func map() {
        let folders = Set(board.sessions.values.filter { !$0.isCloud }.map(\.cwd).filter { !$0.isEmpty })
        Task {
            let found = await atlas.find(folders).merging(cloudPlaces) { $1 }
            if found != places { places = found; count(); publish() }
        }
    }

    /// Adds the time since the last count to each working chat's project.
    private func count() {
        let now = Date(), gone = now.timeIntervalSince(counted)
        counted = now
        // A long gap means the Mac was asleep.
        let minutes = gone < 90 ? max(0, gone) / 60 : 0
        var b = book
        for s in board.sessions.values {
            guard let p = places[s.cwd] else { continue }
            b.note(s, p, working: s.phase == .working ? minutes : 0, at: now)
        }
        if b != book { book = b }
        if now.timeIntervalSince(bookSaved) > 60 { saveBook() }
    }

    func saveBook() {
        bookSaved = Date()
        book.tidy(bookSaved)
        try? JSONEncoder().encode(book).write(to: Paths.book, options: .atomic)
    }

    // MARK: Answering

    /// Decides whether AgentsAbove can offer buttons for this request. If not, the hook lets go at once.
    private func take(_ e: Event, at date: Date) {
        guard !e.ticket.isEmpty else { return }
        guard answer, let ask = Ask(e, at: date), Processes.alive(ask.pid) else { Ask.write(.pass, e.ticket); return }
        if ask.agent == .codex {
            // Codex can't show its own prompt while AgentsAbove waits. So only wait when you are
            // looking at something else, and AgentsAbove can tell when you come back.
            guard let home = Processes.app(of: board.sessions[ask.session]?.pid ?? 0), !home.isActive else { Ask.write(.pass, ask.id); return }
        }
        Ask.write(.hold, ask.id)
        asks.append(ask)
        askedAt = Date()
    }

    /// You went to the app a Codex chat is in, so Codex should ask you itself.
    private func stepAside(_ app: Int32?) {
        guard let app else { return }
        for a in asks where a.agent == .codex && Processes.app(of: board.sessions[a.session]?.pid ?? 0)?.processIdentifier == app { letGo(a) }
    }
    private func letGo(_ a: Ask) {
        Ask.write(.pass, a.id)
        asks.removeAll { $0.id == a.id }
    }

    func letGoOfAll() { asks.forEach(letGo) }

    func decide(_ id: String, _ yes: Bool) {
        // A request that has just appeared may have moved the buttons under your pointer.
        guard let a = asks.first(where: { $0.id == id }), Date().timeIntervalSince(askedAt) > 0.7 else { return }
        asks.removeAll { $0.id == id }
        guard Processes.alive(a.pid) else { trouble = "That request was already answered in the chat."; settle(a.session); return }
        Ask.write(yes ? .allow : .deny, id)
        settle(a.session)
    }

    /// With nothing left to approve, the chat is working again.
    private func settle(_ id: String) {
        guard !asks.contains(where: { $0.session == id }), board.sessions[id]?.phase == .approval else { publish(); return }
        board.sessions[id]?.phase = .working
        board.sessions[id]?.detail = ""
        board.sessions[id]?.since = Date()
        board.sessions[id]?.waitTool = nil
        publish()
    }

    /// A hook that has gone isn't waiting for anything.
    private func checkAsks() {
        for a in asks where !Processes.alive(a.pid) {
            asks.removeAll { $0.id == a.id }
            // It gives up after half an hour, still unanswered.
            if Date().timeIntervalSince(a.at) < 1700 { settle(a.session) }
        }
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
        checkAsks()
        board.sweep(alive: Processes.alive)
        scan()
        askCloud()
        count()
        publish()
        stayAwake()
        monitor()
        watchLimits()
        fetch(every: board.sessions.values.contains { $0.phase == .working } ? 300 : 900)
    }

    /// Opens the sign-in, then looks often for a few minutes so the numbers appear by themselves.
    func signIn(_ a: Account) {
        Opener.signIn(a)
        signingIn[a.id] = Date().addingTimeInterval(300)
    }
    private var signingIn: [String: Date] = [:]

    func refresh() { survey(); askCloud(now: true); fetch(every: 60) }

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
        // Answered in the chat itself. The agent leaves our hook waiting, so let it go.
        for a in asks where board.sessions[a.session]?.phase != .approval { letGo(a) }
        let list = shown
        let several = Set(Agent.allCases.filter { a in list.filter { $0.agent == a }.count > 1 })
        let chats = board.sessions.values.filter { s in !accounts.contains { $0.id == s.account && $0.hidden } }.map { s in
            var s = s
            s.project = places[s.cwd].map { book.key($0.key) }
            if !s.isCloud { s.branch = places[s.cwd]?.branch }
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
        transitions(old)
        changed()
        announce(from: old)
        if urgent { lastWidget = .distantPast; lastPhone = .distantPast }
        sync()
    }

    /// Widgets get changes at once when you're needed, otherwise at a gentle pace.
    private func sync() {
        // macOS only allows so many redraws a day, so small changes don't ask for one.
        let now = status.sessions.filter { $0.phase != .recent }.map { "\($0.id)\($0.phase)\($0.heading)" }.joined() + status.usage.flatMap(\.limits).map { "\(Int($0.used / 5))" }.joined(separator: ",")
        if now != gist || lastWidget == .distantPast || Date().timeIntervalSince(lastWidget) > 900, status.updated > lastWidget, Date().timeIntervalSince(lastWidget) > 60 {
            lastWidget = Date()
            gist = now
            WidgetCenter.shared.reloadAllTimelines()
        }
        if phone, status.updated > lastPhone, Date().timeIntervalSince(lastPhone) > 60 {
            lastPhone = Date()
            Phone.send(status)
        }
    }

    // MARK: Notifications

    private func askToNotify() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    func tell(_ id: String, _ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = privateMode ? "AgentsAbove" : title
        c.body = privateMode ? "Open AgentsAbove for details." : body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    /// Speaks up when a limit is nearly used, and when a full account can be used again.
    private func watchLimits() {
        var near: Set<String> = []
        for u in status.usage {
            if u.freeAt() != nil { full.insert(u.account) }
            else if full.remove(u.account) != nil, notifyLimits { tell("free-" + u.account, "\(u.name) is ready again", "Its limit has reset.") }
            for l in u.limits where l.now() >= 90 {
                let key = "\(u.account) \(l.name)"
                near.insert(key)
                if let warned, !warned.contains(key), notifyLimits {
                    let other = best(besides: u.account).map { " \($0.name) has \(Int(room($0.id)))% left." } ?? ""
                    tell("near-" + key, "\(u.name): \(Int(l.now()))% used", "\(l.name) limit\(l.resets.map { ", resets in \(short($0.timeIntervalSinceNow))" } ?? "").\(other)")
                }
            }
        }
        warned = near
    }

    /// Keeps the Mac from sleeping while agents work, if you asked for that.
    private func stayAwake() {
        let want = awake && !status.list(.working).isEmpty
        if want, awakeNow == nil { awakeNow = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Agents are working") }
        if !want, let a = awakeNow { ProcessInfo.processInfo.endActivity(a); awakeNow = nil }
    }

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
                if privateMode { c.title = "AgentsAbove · " + s.phase.label }
                if s.hitLimit && !s.isCloud && flight.relayed[s.id] != s.since { c.categoryIdentifier = "limit" }
                c.subtitle = privateMode ? "" : s.heading
                c.body = privateMode ? "Open AgentsAbove to view the details." : s.detail
                c.sound = .default
                c.threadIdentifier = s.id
                // Only when the whole request fits, and only one is waiting.
                let mine = asks.filter { $0.session == s.id }
                if !privateMode, s.phase == .approval, mine.count == 1, mine[0].brief {
                    c.body = mine[0].text
                    c.categoryIdentifier = "ask"
                    c.userInfo = ["ask": mine[0].id]
                }
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: s.id, content: c, trigger: nil))
            }
        }
    }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let id = r.notification.request.identifier, act = r.actionIdentifier
        let ask = r.notification.request.content.userInfo["ask"] as? String
        await MainActor.run {
            if act == "allow" || act == "deny" { if let ask { self.decide(ask, act == "allow") } }
            else if act == "relay", let s = self.status.sessions.first(where: { $0.id == id && $0.hitLimit }) {
                let a = self.byRoom.first { $0.id != s.account && self.rule(s.cwd).permits($0.id) }
                self.mission.show(.relay, folder: s.cwd, session: s, account: a?.id ?? "")
            } else if act == UNNotificationDefaultActionIdentifier { self.open(id) }
        }
    }

    // MARK: Things you click

    func open(_ id: String) {
        guard let s = board.sessions[id] else { return }
        for a in asks where a.session == id && a.agent == .codex { letGo(a) }
        Opener.open(s, account(s.account, s.agent))
        // An error has nothing to answer, so seeing it is enough.
        if s.phase == .failed { board.sessions[id]?.phase = .done; publish() }
    }

    func dismiss(_ s: Session) {
        let over = !s.phase.needsYou || s.isCloud
        board.sessions[s.id]?.phase = over ? .recent : .working
        board.sessions[s.id]?.muted = over ? true : nil
        board.sessions[s.id]?.since = Date()
        board.sessions[s.id]?.waitTool = nil
        publish()
    }

    // MARK: Accounts and projects together

    /// How much of an account's fullest limit is left, or -1 if AgentsAbove doesn't know.
    func room(_ account: String) -> Double { status.usage.first { $0.account == account }?.room ?? -1 }
    /// Accounts with the most left first.
    var byRoom: [Account] { shown.sorted { room($0.id) > room($1.id) } }
    func best(besides: String = "") -> Account? { byRoom.first { $0.id != besides && room($0.id) > 5 } }

    func menuName(_ a: Account) -> String {
        let r = room(a.id), n = a.name == a.agent.name ? a.agent.tool : "\(a.agent.tool), \(a.name)"
        return r < 0 ? n : "\(n) (\(Int(r.rounded()))% left)"
    }

    var projects: [Project] {
        // Waiting for you first, then working, then the latest.
        func rank(_ p: Project) -> Int { chats(p).map { $0.phase.needsYou ? 2 : $0.phase == .working ? 1 : 0 }.max() ?? 0 }
        return book.projects.values.map { (rank($0), $0) }.sorted { ($0.0, $0.1.last) > ($1.0, $1.1.last) }.map(\.1)
    }
    func chats(_ p: Project) -> [Session] { (status.needsYou + status.list(.working) + status.list(.done) + status.list(.recent)).filter { $0.project == p.id } }

    /// Agents at work in the very same folder can undo each other's changes.
    func clash(_ p: Project) -> Bool {
        let roots = chats(p).filter { $0.phase == .working }.compactMap { places[$0.cwd]?.root }.filter { !$0.isEmpty }
        return Set(roots).count < roots.count
    }

    func join(_ a: Project, to b: Project) { book.join(a.id, to: b.id); saveBook(); publish() }
    func split(_ p: Project) { book.split(p.id); count(); saveBook(); publish() }
    func joined(_ p: Project) -> Bool { book.joined.values.contains(p.id) }

    /// Starts a new chat on another account, in the same folder, already told where this one was.
    func handOff(_ s: Session, to a: Account) {
        mission.show(.relay, folder: s.cwd, session: s, account: a.id)
    }

    /// What AgentsAbove can and can't see, to paste to whoever is fixing it. No names, addresses,
    /// titles, folders or keys.
    func report() -> String {
        let fm = FileManager.default
        var out = ["AgentsAbove \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        for a in accounts {
            out.append("\(a.id)\(a.hidden ? " (removed)" : ""): signed in \(emails[a.id] == nil ? "no" : "yes"), hooks \(connected.contains(a.id) ? "on" : "off"), limits \(usage[a.id]?.note ?? (usage[a.id]?.updated == nil ? "none" : "ok")), \(a.command) open: \(Processes.running(a.command) ? "yes" : "no")")
            if let source = codexSources[a.id] { out.append("  Codex: " + source) }
            if a.agent == .claude {
                out.append("  cloud: \(Fetch.cloudNotes[a.id] ?? "not asked yet")")
                let files = ((try? fm.contentsOfDirectory(at: a.file("sessions"), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
                let states = files.compactMap { (try? Data(contentsOf: $0)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }.map { "\($0["status"] as? String ?? "no status")/\($0["entrypoint"] as? String ?? "?")" }
                out.append("  on this Mac: \(files.count) open \(states.joined(separator: ", "))")
            }
            out.append("  logs from the last 12 hours: \(Logs.recent(a.file(a.agent == .claude ? "projects" : "sessions"), 12).count)")
            let mine = board.sessions.values.filter { $0.account == a.id }
            out.append("  showing: " + (mine.isEmpty ? "nothing" : Dictionary(grouping: mine) { "\($0.phase.rawValue)\($0.isCloud ? " cloud" : "")" }.map { "\($0.value.count) \($0.key)" }.sorted().joined(separator: ", ")))
        }
        out.append("Projects \(book.projects.count), minutes today \(Int(book.days[Book.day(Date())]?.total ?? 0))")
        return out.joined(separator: "\n")
    }

    /// For pictures of the app: made-up chats, nothing saved.
    func pretend(_ s: Status) {
        status = s
        for x in s.needsYou where x.phase == .approval {
            let e = ["hook_event_name": "PermissionRequest", "session_id": x.id, "tool_name": "Bash", "tool_input": ["command": x.detail]] as [String: Any]
            if var e = Event(json: e, from: x.agent.rawValue) { e.ticket = "1-1"; asks = [Ask(e, at: Date())].compactMap { $0 } }
        }
        accounts = s.usage.map { Account(id: $0.account, agent: $0.agent, name: $0.name, folder: "/tmp") }
        connected = Set(accounts.map(\.id))
        book = .demo
        for x in s.sessions { places[x.cwd] = Place(key: x.project ?? "", name: x.folder, root: x.cwd, branch: x.branch) }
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
        guard let js = Bundle.main.url(forResource: "AgentsAbove", withExtension: "js"), let d = try? Data(contentsOf: js) else { return }
        try? d.write(to: folder.appendingPathComponent("AgentsAbove.js"), options: .atomic)
        // Existing Scriptable widgets still point at the previous filename.
        let legacy = folder.appendingPathComponent("Perch.js")
        if FileManager.default.fileExists(atPath: legacy.path) {
            try? d.write(to: legacy, options: .atomic)
        }
    }
    static func remove() { for f in ["AgentsAbove.js", "Perch.js", "perch.json"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f)) } }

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
