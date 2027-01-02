import Foundation

/// Where a chat is working. Every copy of the same repository counts as one project, whichever
/// account, tool or worktree it is in.
struct Place: Equatable {
    var key: String
    var name: String
    var root: String
    var branch: String?
    /// A folder that isn't a repository is only somewhere a chat happened to run.
    var repo = true

    static func find(_ cwd: String) -> Place {
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: cwd).standardizedFileURL
        while dir.path != "/" {
            let dot = dir.appendingPathComponent(".git")
            var folder: ObjCBool = false
            if fm.fileExists(atPath: dot.path, isDirectory: &folder) {
                var git = dot, main = dot
                if !folder.boolValue {
                    // A worktree has a file that points at its part of the main repository.
                    guard let text = try? String(contentsOf: dot, encoding: .utf8), text.hasPrefix("gitdir: ") else { break }
                    let to = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
                    git = URL(fileURLWithPath: to, relativeTo: dir.appendingPathComponent("x")).standardizedFileURL
                    main = git
                    if let r = git.path.range(of: "/.git/worktrees/") { main = URL(fileURLWithPath: String(git.path[..<r.lowerBound]) + "/.git") }
                }
                let root = main.lastPathComponent == ".git" ? main.deletingLastPathComponent().path : dir.path
                let head = (try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let branch = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst(16)) : nil
                let address = (try? String(contentsOf: main.appendingPathComponent("config"), encoding: .utf8)).flatMap(remote)
                return Place(key: address ?? root, name: address?.components(separatedBy: "/").last ?? (root as NSString).lastPathComponent, root: dir.path, branch: branch)
            }
            dir.deleteLastPathComponent()
        }
        return Place(key: cwd, name: (cwd as NSString).lastPathComponent, root: cwd, repo: false)
    }

    /// "github.com/me/site" from any way of writing origin's address, without any password in it.
    static func remote(_ config: String) -> String? {
        var origin = false
        for raw in config.components(separatedBy: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("[") { origin = l == "[remote \"origin\"]"; continue }
            guard origin, l.hasPrefix("url"), let eq = l.firstIndex(of: "=") else { continue }
            var u = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let r = u.range(of: "://") { u = String(u[r.upperBound...]) } else if !u.hasPrefix("/") { u = u.replacingOccurrences(of: ":", with: "/") }
            if let at = u.firstIndex(of: "@") { u = String(u[u.index(after: at)...]) }
            if u.hasSuffix("/") { u.removeLast() }
            if u.hasSuffix(".git") { u.removeLast(4) }
            return u.isEmpty ? nil : u.lowercased()
        }
        return nil
    }
}

extension Book {
    /// Made-up days for pictures.
    static var demo: Book {
        var b = Book()
        for (k, n, a, m) in [("site", "website", ["claude", "grok"], 840.0), ("api", "api", ["codex"], 410), ("app", "mobile", ["claude-2"], 260), ("notes", "notes", ["claude"], 45)] {
            b.projects[k] = Project(id: k, name: n, root: "/Users/me/" + n, last: Date(), minutes: m, accounts: a)
        }
        for back in 0..<7 {
            var d = Day()
            for h in 8..<(back == 0 ? 18 : 22) { d.hours[h] = Double((h * 37 + back * 53) % 95) }
            d.agents = ["claude": d.total * 0.6, "codex": d.total * 0.3, "grok": d.total * 0.1]
            d.projects = ["site": d.total * 0.5, "api": d.total * 0.3, "app": d.total * 0.2]
            d.chats = (0..<14).map(String.init)
            b.days[Book.day(Date().addingTimeInterval(Double(-back) * 86400))] = d
        }
        return b
    }
}

struct Project: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var root: String
    var last: Date
    var minutes = 0.0
    var accounts: [String] = []
}

struct Day: Codable, Equatable {
    /// Minutes of agent work in each hour. Two agents working for an hour make two hours.
    var hours = [Double](repeating: 0, count: 24)
    var agents: [String: Double] = [:]
    var projects: [String: Double] = [:]
    var chats: [String] = []
    var total: Double { hours.reduce(0, +) }
}

/// What AgentsAbove remembers: your projects, and how much your agents worked each day.
struct Book: Codable, Equatable {
    var projects: [String: Project] = [:]
    var days: [String: Day] = [:]
    /// Projects you joined by hand, each pointing at the one it joined.
    var joined: [String: String] = [:]

    static func day(_ d: Date, _ c: Calendar = .current) -> String {
        let p = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }

    func key(_ k: String) -> String {
        var k = k, n = 0
        while let to = joined[k], n < 20 { k = to; n += 1 }
        return k
    }

    mutating func join(_ a: String, to b: String) {
        let from = key(a), into = key(b)
        guard from != into, var p = projects[into] else { return }
        if let old = projects.removeValue(forKey: from) {
            p.minutes += old.minutes
            p.last = max(p.last, old.last)
            p.accounts += old.accounts.filter { !p.accounts.contains($0) }
        }
        projects[into] = p
        joined[from] = into
    }
    /// Undoes every join into a project. Each comes back the next time it is used.
    mutating func split(_ k: String) { joined = joined.filter { key($0.key) != k } }

    mutating func note(_ s: Session, _ place: Place, working minutes: Double, at now: Date, _ c: Calendar = .current) {
        let k = key(place.key), real = place.repo || joined[place.key] != nil
        if real {
        var p = projects[k] ?? Project(id: k, name: place.name, root: place.root, last: s.updated)
        p.last = max(p.last, s.updated)
        if !p.accounts.contains(s.account) { p.accounts.append(s.account) }
        if p.root.isEmpty { p.root = place.root }
        p.minutes += minutes
        projects[k] = p
        }
        guard minutes > 0 else { return }
        var d = days[Book.day(now, c)] ?? Day()
        d.hours[c.component(.hour, from: now)] += minutes
        d.agents[s.agent.rawValue, default: 0] += minutes
        if real { d.projects[k, default: 0] += minutes }
        if !d.chats.contains(s.id) { d.chats.append(s.id) }
        days[Book.day(now, c)] = d
    }

    /// Older versions called every folder a project. Real ones come back when they are used.
    mutating func weed() { projects = projects.filter { !$0.key.hasPrefix("/") || joined.values.contains($0.key) } }

    mutating func tidy(_ now: Date) {
        projects = projects.filter { now.timeIntervalSince($0.value.last) < 30 * 86400 }
        let old = Book.day(now.addingTimeInterval(-60 * 86400))
        days = days.filter { $0.key > old }
    }
}

extension Limit {
    var span: TimeInterval? {
        if name == "Session" { return 5 * 3600 }
        if name.lowercased().hasSuffix("week") { return 7 * 86400 }
        return ["Day": 86400, "Month": 30.0 * 86400][name]
    }
    /// When it runs out at the pace so far, if that is before it resets.
    func runsOut(_ now: Date = Date()) -> Date? {
        guard let span, let resets, resets > now, used > 3, used < 100 else { return nil }
        let gone = span - resets.timeIntervalSince(now)
        // Too early in the window to judge.
        guard gone > span * 0.08 else { return nil }
        let end = now.addingTimeInterval((100 - used) * gone / used)
        return end < resets ? end : nil
    }
}

extension Usage {
    /// When every full limit has reset. Nil if none is full.
    func freeAt(_ now: Date = Date()) -> Date? { limits.filter { $0.now(now) >= 99.5 }.compactMap(\.resets).max() }
    var room: Double { limits.isEmpty ? -1 : 100 - (tightest?.now() ?? 0) }
}

/// "3h 12m" from minutes.
func worked(_ minutes: Double) -> String {
    let m = Int(minutes.rounded())
    return m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m"
}
