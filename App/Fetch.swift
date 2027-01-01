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
        if expires.map({ $0 > Date() }) ?? true,
           let found = try? Limits.grok(await get("https://cli-chat-proxy.grok.com/v1/billing?format=credits", key, .grok, ["x-xai-token-auth": "xai-grok-cli"])), !found.isEmpty { return found }
        // Grok Build answers the same question itself, and renews its sign-in on the way.
        let talk = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false}}}"# + "\n"
            + #"{"jsonrpc":"2.0","id":2,"method":"_x.ai/billing","params":{}}"# + "\n"
        func answer(_ line: String) -> [String: Any]? {
            guard let j = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], (j["id"] as? Int) == 2, j["result"] != nil || j["error"] != nil else { return nil }
            return j
        }
        guard let d = await Processes.tool("grok agent stdio", a, seconds: 30, input: talk, done: { answer($0) != nil }),
              let reply = String(decoding: d, as: UTF8.self).components(separatedBy: "\n").lazy.compactMap(answer).first else {
            throw Failure(note: "Grok Build didn't answer. Is it up to date?", wait: 900)
        }
        if let e = reply["error"] as? [String: Any] {
            let why = "\(e["message"] ?? "") \(e["data"] ?? "")"
            throw why.lowercased().contains("auth") ? Failure(note: "Signed out", wait: 900, signIn: true) : Failure(note: Board.line(e["message"] as? String ?? "Grok had a problem"), wait: 900)
        }
        return Limits.grok(reply["result"] as? [String: Any] ?? [:])
    }
}

/// Reads the logs Claude Code and Codex keep, for chats from before Perch was connected.
enum Logs {
    private static func recent(_ root: URL, _ hours: Double) -> [(URL, Date)] {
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

    static func sessions(_ a: Account) -> [Session] {
        var out: [Session] = []
        switch a.agent {
        case .grok: break
        case .claude:
            for (url, date) in recent(a.file("projects"), 12).prefix(12) where !url.path.contains("/subagents/") && !url.lastPathComponent.hasPrefix("agent-") {
                let lines = head(url)
                var s = Session(id: url.deletingPathExtension().lastPathComponent, agent: .claude, account: a.id, since: date, updated: date, transcript: url.path)
                s.cwd = lines.lazy.compactMap { $0["cwd"] as? String }.first ?? ""
                s.title = lines.lazy.compactMap { l -> String? in
                    guard l["type"] as? String == "user", l["isMeta"] as? Bool != true, let m = l["message"] as? [String: Any] else { return nil }
                    let t = m["content"] as? String ?? (m["content"] as? [[String: Any]])?.lazy.compactMap { $0["text"] as? String }.first ?? ""
                    return t.isEmpty || t.hasPrefix("<") || t.hasPrefix("/") ? nil : Board.line(t)
                }.first ?? ""
                if !s.cwd.isEmpty, !s.title.isEmpty { out.append(s) }
            }
        case .codex:
            for (url, date) in recent(a.file("sessions"), 12).prefix(8) {
                let lines = head(url).compactMap { l in (l["payload"] as? [String: Any]).map { (l["type"] as? String ?? "", $0) } }
                guard let meta = lines.first(where: { $0.0 == "session_meta" })?.1, let id = meta["id"] as? String else { continue }
                var s = Session(id: id, agent: .codex, account: a.id, cwd: meta["cwd"] as? String ?? "", since: date, updated: date, transcript: url.path)
                let said = lines.compactMap { _, p -> String? in
                    if p["type"] as? String == "user_message" { return p["message"] as? String }
                    guard p["type"] as? String == "message", p["role"] as? String == "user" else { return nil }
                    return (p["content"] as? [[String: Any]])?.lazy.compactMap { $0["text"] as? String }.first
                }
                // The first few are often instructions Codex adds by itself.
                s.title = Board.line(said.first { !$0.hasPrefix("<") && !$0.hasPrefix("#") && !$0.isEmpty } ?? "")
                if !said.isEmpty { out.append(s) }
            }
        }
        return out
    }

    /// Pressing Esc fires no hook, but Claude Code notes it in the chat's log.
    static func interrupted(_ path: String) -> Bool {
        let lines = tail(URL(fileURLWithPath: path), 16_000).components(separatedBy: "\n")
        guard let last = lines.last(where: { $0.contains("\"type\":\"user\"") || $0.contains("\"type\":\"assistant\"") }) else { return false }
        return last.contains("\"text\":\"[Request interrupted by user") || last.contains("\"content\":\"[Request interrupted by user")
    }
}
