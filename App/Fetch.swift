import Foundation

/// Asks each company how much of your plan is used, with the sign-in its own tool already
/// keeps on this Mac. Keys are read when needed, sent only to that company, and never stored or
/// logged here. When one runs out, the tool itself is asked to renew it.
enum Fetch {
    struct Failure: Error {
        var note: String
        var wait: TimeInterval = 0
        var signIn = false
    }

    private static let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// A key must never follow a redirect to another address.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    static func limits(_ a: Account) async throws -> [Limit] {
        switch a.agent {
        case .claude: return try await claude(a)
        case .codex: return try await codex(a)
        case .grok: return try await grok(a)
        }
    }

    private static func json(_ file: URL) -> [String: Any]? {
        guard let d = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private static func get(_ url: String, _ key: String, _ a: Agent, _ headers: [String: String] = [:]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: url)!)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Perch/1.0", forHTTPHeaderField: "User-Agent")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        guard let (data, response) = try? await web.data(for: r), let http = response as? HTTPURLResponse else { throw Failure(note: "Offline") }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw Failure(note: "Signed out", signIn: true)
        case 429: throw Failure(note: "Asked too often, will retry", wait: max(900, Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
        default: throw Failure(note: "\(a.name) isn't answering (\(http.statusCode))")
        }
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Failure(note: "\(a.name) sent something new") }
        return j
    }

    private static func claudeKey(_ a: Account) async -> (key: String, expires: Date?)? {
        var all: [[String: Any]] = []
        for who in [["-a", NSUserName()], []] {
            if let d = await Processes.run("/usr/bin/security", ["find-generic-password", "-s", a.keychain] + who + ["-w"]),
               let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { all.append(j) }
        }
        if let j = json(a.file(".credentials.json")) { all.append(j) }
        return Limits.newest(all)
    }

    /// What the last look at an account's cloud chats found, for the report. No names or keys.
    @MainActor private(set) static var cloudNotes: [String: String] = [:]
    @MainActor private static var keys: [String: (key: String, until: Date)] = [:]
    @MainActor private static func note(_ id: String, _ text: String) { cloudNotes[id] = text }

    /// The account's chats in Claude Code's cloud, from the same list `claude --teleport` shows.
    /// Nil if they can't be read just now. Only reads.
    @MainActor static func cloud(_ a: Account) async -> [CloudChat]? {
        var key = keys[a.id].flatMap { $0.until > Date() ? $0.key : nil }
        if key == nil, let k = await claudeKey(a), k.expires.map({ $0 > Date() }) ?? true {
            key = k.key
            keys[a.id] = (k.key, min(k.expires ?? .distantFuture, Date().addingTimeInterval(1800)))
        }
        guard let key else { note(a.id, "no current sign-in"); return nil }
        var r = URLRequest(url: URL(string: "https://api.anthropic.com/v1/code/sessions?limit=50")!)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Perch/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await web.data(for: r), let code = (response as? HTTPURLResponse)?.statusCode else { note(a.id, "offline"); return nil }
        guard code == 200, let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            if code == 401 { keys[a.id] = nil }
            let why = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
            note(a.id, "answered \(code) \(why?["type"] as? String ?? "")")
            return nil
        }
        let rows = j["data"] as? [[String: Any]] ?? [], chats = CloudChat.list(j)
        let words = ["status", "session_status", "worker_status", "lifecycle_status", "status_bucket", "environment_kind"].map { k in "\(k)=" + Set(rows.compactMap { $0[k] as? String }).sorted().joined(separator: "/") }
        note(a.id, "\(rows.count) listed, \(chats.count) recent; \(words.joined(separator: " ")); answer has \(j.keys.sorted().joined(separator: ",")); each has \((rows.first?.keys.sorted() ?? []).joined(separator: ","))")
        return chats
    }

    private static func claude(_ a: Account) async throws -> [Limit] {
        func ask(_ key: String) async throws -> [Limit] {
            Limits.claude(try await get("https://api.anthropic.com/api/oauth/usage", key, .claude, ["anthropic-beta": "oauth-2025-04-20"]))
        }
        guard let now = await claudeKey(a) else { throw Failure(note: "Not signed in", signIn: true) }
        if now.expires.map({ $0 > Date() }) ?? true {
            do { return try await ask(now.key) } catch let f as Failure where f.signIn {}
        }
        // Claude Code renews an old sign-in when it starts. Asking for /usage starts it without
        // using any of the plan.
        _ = await Processes.tool("claude -p /usage --no-session-persistence", a, seconds: 45)
        guard let new = await claudeKey(a), new.key != now.key else { throw Failure(note: "Signed out", wait: 1800, signIn: true) }
        return try await ask(new.key)
    }

    private static func codex(_ a: Account) async throws -> [Limit] {
        guard let t = json(a.file("auth.json"))?["tokens"] as? [String: Any], let key = t["access_token"] as? String else { throw Failure(note: "Not signed in", signIn: true) }
        var headers: [String: String] = [:]
        if let id = t["account_id"] as? String { headers["chatgpt-account-id"] = id }
        do { return Limits.codex(try await get("https://chatgpt.com/backend-api/wham/usage", key, .codex, headers)) }
        catch {
            // Codex writes the same numbers in its own log each time it answers.
            let found = Logs.latestCodex(a).map { Limits.codexLog(Logs.tail($0, 400_000)) } ?? []
            if found.isEmpty { throw error }
            return found
        }
    }

    private static func grok(_ a: Account) async throws -> [Limit] {
        guard let j = json(a.file("auth.json")), let (key, expires) = Limits.grokKey(j) else { throw Failure(note: "Not signed in", signIn: true) }
        // Grok Build's own command for this. It renews the sign-in when it has to.
        if let d = await Processes.tool("grok usage --json", a, seconds: 45) {
            switch Limits.grokUsage(String(decoding: d, as: UTF8.self)) {
            case .limits(let l): return l
            case .none(let why): throw Failure(note: why)
            case .unknown: break
            }
        }
        if let expires, expires < Date() { throw Failure(note: "Signed out", wait: 900, signIn: true) }
        // Versions without that command.
        if let found = try? Limits.grok(await get("https://cli-chat-proxy.grok.com/v1/billing?format=credits", key, .grok, ["x-xai-token-auth": "xai-grok-cli"])), !found.isEmpty { return found }
        throw Failure(note: "Grok Build isn't answering. Try updating it", wait: 900)
    }
}

/// Reads the logs Claude Code and Codex keep, for chats from before Perch was connected.
enum Logs {
    static func recent(_ root: URL, _ hours: Double) -> [(URL, Date)] {
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        let from = Date().addingTimeInterval(-hours * 3600)
        return all.compactMap { $0 as? URL }.compactMap { u in
            guard u.pathExtension == "jsonl", let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d > from else { return nil }
            return (u, d)
        }.sorted { $0.1 > $1.1 }
    }

    static func latestCodex(_ a: Account) -> URL? { recent(a.file("sessions"), 24).first?.0 }

    static func tail(_ url: URL, _ bytes: UInt64) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > bytes ? end - bytes : 0)
        return String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    }

    private static func head(_ url: URL) -> [[String: Any]] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        return String(decoding: (try? h.read(upToCount: 300_000)) ?? Data(), as: UTF8.self).components(separatedBy: "\n").prefix(60)
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    /// Which chat a log is, where it works, and what you first asked.
    static func about(_ url: URL, _ agent: Agent) -> (cwd: String, title: String, id: String) {
        switch agent {
        case .claude:
            let lines = head(url)
            let title = lines.lazy.compactMap { l -> String? in
                guard l["type"] as? String == "user", l["isMeta"] as? Bool != true, let m = l["message"] as? [String: Any] else { return nil }
                let t = m["content"] as? String ?? (m["content"] as? [[String: Any]])?.lazy.compactMap { $0["text"] as? String }.first ?? ""
                return t.isEmpty || t.hasPrefix("<") || t.hasPrefix("/") ? nil : Board.line(t)
            }.first ?? ""
            return (lines.lazy.compactMap { $0["cwd"] as? String }.first ?? "", title, url.deletingPathExtension().lastPathComponent)
        case .codex:
            let lines = head(url).compactMap { l in (l["payload"] as? [String: Any]).map { (l["type"] as? String ?? "", $0) } }
            guard let meta = lines.first(where: { $0.0 == "session_meta" })?.1, let id = meta["id"] as? String else { return ("", "", "") }
            // Helpers have logs of their own.
            if meta["thread_source"] as? String == "subagent" || (meta["source"] as? [String: Any])?["subagent"] != nil { return ("", "", "") }
            let said = lines.compactMap { _, p -> String? in
                if p["type"] as? String == "user_message" { return p["message"] as? String }
                guard p["type"] as? String == "message", p["role"] as? String == "user" else { return nil }
                return (p["content"] as? [[String: Any]])?.lazy.compactMap { $0["text"] as? String }.first
            }
            let cwd = meta["cwd"] as? String ?? "", folder = (cwd as NSString).lastPathComponent
            // The name ChatGPT gave it. The newest line wins.
            var root = url
            while root.path != "/", root.lastPathComponent != "sessions" { root.deleteLastPathComponent() }
            if let name = Live.lines(tail(root.deletingLastPathComponent().appendingPathComponent("session_index.jsonl"), 200_000)).last(where: { $0["id"] as? String == id })?["thread_name"] as? String, !name.isEmpty { return (cwd, Board.line(name), id) }
            // The first few messages are often instructions Codex adds by itself.
            if let first = said.first(where: { !$0.hasPrefix("<") && !$0.hasPrefix("#") && !$0.isEmpty }) { return (cwd, Board.line(first), id) }
            // ChatGPT names the folder of a loose chat after what you asked.
            let words = folder.components(separatedBy: "-")
            return (cwd, words.count > 3 ? words.joined(separator: " ").prefix(1).uppercased() + words.joined(separator: " ").dropFirst() : "", id)
        case .grok:
            let dir = url.deletingLastPathComponent()
            let j = (try? Data(contentsOf: dir.appendingPathComponent("summary.json"))).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            let info = j["info"] as? [String: Any] ?? [:]
            let cwd = info["cwd"] as? String ?? dir.deletingLastPathComponent().lastPathComponent.removingPercentEncoding ?? ""
            return (cwd, Board.line(j["generated_title"] as? String ?? j["session_summary"] as? String ?? ""), dir.lastPathComponent)
        }
    }

    static func sessions(_ a: Account) -> [Session] {
        recent(a.file(a.agent == .claude ? "projects" : "sessions"), 12).filter { u, _ in
            a.agent == .grok ? u.lastPathComponent == "updates.jsonl" : !u.path.contains("/subagents/") && !u.lastPathComponent.hasPrefix("agent-")
        }.prefix(12).compactMap { url, date in
            let h = about(url, a.agent)
            guard !h.id.isEmpty, !h.cwd.isEmpty, h.cwd != Paths.root.path, !h.title.isEmpty || a.agent != .claude else { return nil }
            return Session(id: h.id, agent: a.agent, account: a.id, cwd: h.cwd, title: h.title, since: date, updated: date, transcript: url.path)
        }
    }

    /// Enough of a chat to tell its story: the beginning and the end.
    static func story(_ path: String, _ agent: Agent) -> (asked: [String], said: String) {
        let url = URL(fileURLWithPath: path)
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? 0
        let end = Live.lines(tail(url, 3_000_000))
        return Live.story(size > 3_000_000 ? head(url) + end : end, agent)
    }

    /// Pressing Esc fires no hook, but Claude Code notes it in the chat's log.
    static func interrupted(_ path: String) -> Bool {
        let lines = tail(URL(fileURLWithPath: path), 16_000).components(separatedBy: "\n")
        guard let last = lines.last(where: { $0.contains("\"type\":\"user\"") || $0.contains("\"type\":\"assistant\"") }) else { return false }
        return last.contains("\"text\":\"[Request interrupted by user") || last.contains("\"content\":\"[Request interrupted by user")
    }
}
