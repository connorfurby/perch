import Foundation

enum Route: String, CaseIterable, Codable {
    case capacity = "Most remaining"
    case quick = "Quick fix"
    case plan = "Planning"
    case build = "Implementation"
    case review = "Review"

    func pick(_ accounts: [Account], usage: [Usage], preferences: [String: String], now: Date = Date()) -> Account? {
        func score(_ a: Account) -> Double {
            guard let u = usage.first(where: { $0.account == a.id }) else { return -1 }
            guard u.signIn != true else { return -100 }
            guard let peak = u.limits.max(by: { $0.now(now) < $1.now(now) }) else { return -1 }
            let left = 100 - peak.now(now)
            guard left > 5 else { return -50 }
            let soon = peak.resets?.timeIntervalSince(now) ?? .infinity
            let bonus = self == .quick && left >= 15 && soon > 0 && soon <= 1800 ? 100.0 : 0
            return left + bonus + (preferences[rawValue] == a.id ? 250 : 0)
        }
        return accounts.filter { score($0) >= -1 }.max { score($0) < score($1) }
    }
}

struct Policy: Codable {
    var memory = ""
    var restricted = false
    var allowed = Set<String>()
    var routes = [String: String]()
    var relayFrom = ""
    var relayTo = ""
    func permits(_ id: String) -> Bool { !restricted || allowed.contains(id) }
    func prompt(_ task: String) -> String { memory.isEmpty ? task : "Project instructions:\n\(memory)\n\nTask:\n\(task)" }
}

struct Probe {
    var activity = [String]()
    var errors = [String]()
    var edits = [String]()
    var tests = [String]()
    var notes = [String]()

    init(_ lines: [Live.Line]) {
        for row in lines.suffix(300) {
            if let update = (row["params"] as? Live.Line)?["update"] as? Live.Line,
                update["sessionUpdate"] as? String == "tool_call", let title = update["title"] as? String
            {
                activity.append(Board.line(title))
            }
            let payload = (row["payload"] ?? row["message"] ?? row) as? Live.Line ?? row
            if payload["type"] as? String == "task_started" || payload["type"] as? String == "turn_started" {
                activity.removeAll()
                edits.removeAll()
                errors.removeAll()
            }
            if let message = payload["message"] as? String, payload["type"] as? String == "agent_message" {
                notes.append(Board.line(message, 280))
            }
            for block in payload["content"] as? [Live.Line] ?? [payload] {
                let args = (block["arguments"] as? String).flatMap { Live.lines($0).first } ?? block["input"] as? Live.Line ?? [:]
                let name = block["name"] as? String ?? ""
                if !name.isEmpty, let a = Live.doing(name, args) { activity.append(a) }
                if let file = args["file_path"] as? String, ["Write", "Edit", "MultiEdit"].contains(name) { edits.append(file) }
                if name == "apply_patch", let patch = block["input"] as? String {
                    edits += patch.components(separatedBy: "\n").filter { $0.contains(" File: ") }.compactMap {
                        $0.components(separatedBy: " File: ").last
                    }
                }
                if block["type"] as? String == "text", payload["role"] as? String == "assistant", let t = block["text"] as? String {
                    notes.append(Board.line(t, 280))
                }
                guard let output = (block["output"] ?? block["content"]) as? String else { continue }
                let rows = output.prefix(16000).split(separator: "\n").map(String.init)
                if let err = rows.first(where: {
                    $0.range(of: #"(?i)(error:|failed:|exit(?:ed with)? code [1-9])"#, options: .regularExpression) != nil
                }) {
                    errors.append(Board.line(err, 180))
                } else if block["is_error"] as? Bool == true {
                    errors.append(Board.line(output, 180))
                }
                tests += rows.filter {
                    $0.range(of: #"(?i)(\d+ (tests? )?(passed|failed|failures)|test suite .*(passed|failed))"#, options: .regularExpression)
                        != nil
                }.map { Board.line($0, 180) }
            }
        }
    }
    var warning: String? {
        if let e = errors.last, errors.suffix(6).filter({ $0 == e }).count >= 3 { return "Repeated failure · " + e }
        if let a = activity.last, activity.suffix(6).filter({ $0 == a }).count >= 5 { return "Repeated action · " + a }
        if let f = edits.last, edits.suffix(8).filter({ $0 == f }).count >= 6 {
            return "Repeated edits · " + (f as NSString).lastPathComponent
        }
        return nil
    }
    var summary: String {
        func section(_ title: String, _ list: [String]) -> String {
            "\n\n\(title)\n" + (list.isEmpty ? "No evidence recorded." : list.suffix(5).joined(separator: "\n"))
        }
        return section("Progress and decisions (agent excerpts)", notes) + section("Recent actions", activity)
            + section("Test output", tests) + section("Possible problems", errors)
            + "\n\nRemaining work\nVerify the current state against the original request and finish any outstanding steps."
    }
}

struct Reading: Codable, Hashable {
    var date: Date
    var account: String
    var percent: Double
    var window: String
    var reset: Date?
    var projects: [String]
}

struct Pending: Codable, Identifiable {
    var id = UUID()
    var folder: String
    var account: String
    var task: String
    var date: Date
}

struct Checkout: Codable, Identifiable {
    var id: String { path }
    var path: String
    var branch: String
    var base: String
    var origin: String
    var account: String
    var started = Date()
    var group: String
    var archived = false
    var winner = false
    var finished: Date?
    var testResult: String?
}

struct Recipe: Codable, Identifiable {
    var id = UUID()
    var name: String
    var planner: String
    var builder: String
    var reviewer: String
    var test: String
}

struct FlightBook: Codable {
    var rules = [String: Policy]()
    var prompts = [String: String]()
    var queue = [Pending]()
    var history = [Reading]()
    var trees = [Checkout]()
    var recipes = [Recipe]()
    var colors = [String: String]()
    var avatars = [String: String]()
    var chimes = [String: String]()
    var relayed = [String: Date]()
    static let url = Paths.root.appendingPathComponent("mission.json")
    static func load() -> FlightBook {
        guard let d = try? Data(contentsOf: url) else { return FlightBook() }
        return (try? JSONDecoder().decode(FlightBook.self, from: d)) ?? FlightBook()
    }
    func save() throws {
        try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.url.path)
    }
}
