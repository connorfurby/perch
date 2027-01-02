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
        r.setValue("AgentsAbove/1.0", forHTTPHeaderField: "User-Agent")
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
        r.setValue("AgentsAbove/1.0", forHTTPHeaderField: "User-Agent")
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
