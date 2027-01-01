import Foundation

/// Everything the app, the desktop widget and the phone widget show.
enum Agent: String, Codable, CaseIterable {
    case claude, codex, grok
    var name: String { ["claude": "Claude", "codex": "ChatGPT", "grok": "Grok"][rawValue]! }
    var order: Int { Agent.allCases.firstIndex(of: self)! }
    var tool: String { ["claude": "Claude Code", "codex": "Codex", "grok": "Grok Build"][rawValue]! }
}

enum Phase: String, Codable {
    case approval, question, failed, working, done, recent
    /// The agent is stuck until you act.
    var needsYou: Bool { self == .approval || self == .question || self == .failed }
    var label: String {
        switch self {
        case .approval: return "Needs approval"
        case .question: return "Has a question"
        case .failed: return "Stopped on an error"
        case .working: return "Working"
        case .done: return "Your turn"
        case .recent: return "Closed"
        }
    }
}

struct Session: Codable, Identifiable, Equatable {
    var id: String
    var agent: Agent
    /// Which sign-in it belongs to, and that sign-in's name when there is more than one.
    var account = ""
    var label = ""
    var cwd = ""
    var title = ""
    var detail = ""
    var phase = Phase.recent
    /// When this phase began.
    var since = Date()
    var updated = Date()
    var pid: Int32 = 0
    var tty = ""
    var entry = ""
    var transcript = ""
    /// What an approval is waiting on, so another tool finishing doesn't clear it.
    var waitTool: String?
    var waitAgent: String?
    /// What it is doing this moment: "Editing index.html".
    var activity: String?
    var project: String?
    var branch: String?
    /// You hid it. It comes back when it starts working again.
    var muted: Bool?
    var codexTurn: String?

    /// Runs on Anthropic's computers, not on this Mac.
    var isCloud: Bool { entry == "cloud" }
    var hitLimit: Bool { phase == .failed && detail.contains("usage limit") }
    /// ChatGPT puts a loose chat in a folder named after what you asked, which isn't a place.
    private var loose: [String]? {
        let words = (cwd as NSString).lastPathComponent.components(separatedBy: "-")
        return agent == .codex && words.count > 4 ? words : nil
    }
    var folder: String { cwd.isEmpty || loose != nil ? agent.tool : (cwd as NSString).lastPathComponent }
    var place: String { label.isEmpty ? folder : "\(folder) · \(label)" }
    var heading: String {
        if let words = loose, title.isEmpty || title == words.joined(separator: "-") {
            let s = words.joined(separator: " ")
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        return title.isEmpty ? folder : title
    }
}

struct Limit: Codable, Identifiable, Equatable {
    var name: String
    /// 0 to 100.
    var used: Double
    var resets: Date?
    var id: String { name }
    /// A window that has reset since we last looked is empty again.
    func now(_ date: Date = Date()) -> Double { (resets.map { $0 <= date } ?? false) ? 0 : used }
}

struct Usage: Codable, Identifiable, Equatable {
    var account: String
    var agent: Agent
    var name: String
    var limits: [Limit] = []
    var updated: Date?
    /// Why the numbers are missing or old, in words.
    var note: String?
    /// Only signing in again will bring the numbers back.
    var signIn: Bool?
    var id: String { account }
    /// The window that is closest to running out.
    var tightest: Limit? { limits.max { $0.now() < $1.now() } }
}

struct Status: Codable, Equatable {
    var sessions: [Session] = []
    var usage: [Usage] = []
    var updated = Date()

    func list(_ phases: Phase...) -> [Session] {
        sessions.filter { phases.contains($0.phase) }.sorted { $0.since > $1.since }
    }
    var needsYou: [Session] { list(.approval, .question, .failed) }
    var summary: String {
        let n = needsYou.count, w = list(.working).count
        return n > 0 ? (n == 1 ? "1 needs you" : "\(n) need you") : w > 0 ? "\(w) working" : "All quiet"
    }
    var peak: Double? { usage.flatMap(\.limits).map { $0.now() }.max() }

    static func load(_ url: URL = Paths.status) -> Status? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(Status.self, from: data)
    }
    func encoded() -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }

    static var demo: Status {
        func ago(_ m: Double) -> Date { Date().addingTimeInterval(-m * 60) }
        func s(_ id: String, _ a: Agent, _ label: String, _ dir: String, _ t: String, _ d: String, _ p: Phase, _ m: Double) -> Session {
            Session(id: id, agent: a, account: a.rawValue, label: label, cwd: "/Users/me/" + dir, title: t, detail: d, phase: p, since: ago(m), updated: ago(m))
        }
        let keys = ["website": "site", "api": "api", "mobile": "app", "notes": "notes"]
        func live(_ s: Session, _ doing: String) -> Session { var s = s; s.activity = doing; return s }
        let all = [
            s("1", .claude, "Work", "website", "Add a contact form to the site", "npm install zod", .approval, 1),
            s("2", .codex, "", "api", "Speed up the search endpoint", "Should I keep the old index as a fallback?", .question, 6),
            live(s("3", .claude, "Personal", "mobile", "Fix the login crash on iOS", "", .working, 12), "Editing LoginView.swift"),
            live(s("4", .grok, "", "website", "Write a backup script", "", .working, 3), "Running npm test"),
            s("5", .claude, "Work", "notes", "Tidy up the README", "All done. The README now opens with a quick start.", .done, 25),
            s("6", .codex, "", "api", "Upgrade the test runner", "", .recent, 140),
        ]
        return Status(sessions: all.map { var s = $0; s.project = keys[s.folder]; s.branch = s.agent == .grok ? "backups" : "main"; if s.id == "3" { s.entry = "cloud" }; return s }, usage: [
            Usage(account: "claude", agent: .claude, name: "Work", limits: [Limit(name: "Session", used: 62, resets: ago(-134)), Limit(name: "Week", used: 38, resets: ago(-5000))], updated: Date()),
            Usage(account: "claude-2", agent: .claude, name: "Personal", limits: [Limit(name: "Session", used: 8, resets: ago(-250)), Limit(name: "Week", used: 21, resets: ago(-6200))], updated: Date()),
            Usage(account: "codex", agent: .codex, name: "ChatGPT", limits: [Limit(name: "Session", used: 81, resets: ago(-48)), Limit(name: "Week", used: 44, resets: ago(-3000))], updated: Date()),
            Usage(account: "grok", agent: .grok, name: "Grok", limits: [Limit(name: "Week", used: 17, resets: ago(-7000))], updated: Date()),
        ])
    }
}

enum Paths {
    /// The real home folder. NSHomeDirectory() is the sandbox's own one inside the widget.
    static let home: URL = {
        if let dir = getpwuid(getuid())?.pointee.pw_dir { return URL(fileURLWithPath: String(cString: dir)) }
        return URL(fileURLWithPath: NSHomeDirectory())
    }()
    static let root = home.appendingPathComponent(".perch")
    static let status = root.appendingPathComponent("status.json")
    static let events = root.appendingPathComponent("events")
    static let answers = root.appendingPathComponent("answers")
    static let hook = root.appendingPathComponent("hook.sh")
    static let book = root.appendingPathComponent("book.json")
    static let accounts = root.appendingPathComponent("accounts.json")
    static let pid = root.appendingPathComponent("pid")
}

/// "4m", "2h", "3d".
func short(_ seconds: TimeInterval) -> String {
    let m = Int(max(0, seconds) / 60)
    if m < 1 { return "now" }
    if m < 60 { return "\(m)m" }
    if m < 48 * 60 { return m % 60 == 0 || m >= 600 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m" }
    return "\(m / 1440)d"
}
