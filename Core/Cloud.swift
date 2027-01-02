import Foundation

/// A Claude Code chat that runs on Anthropic's computers: started on the web, on your phone or
/// with `claude --cloud`. Nothing of it is on this Mac, so AgentsAbove asks each account for its list.
struct CloudChat: Equatable {
    var id: String
    var title: String
    var phase: Phase
    var at: Date
    var detail = ""
    var activity: String?
    /// "github.com/me/site"
    var repo: String?
    var branch: String?

    static func list(_ j: [String: Any], now: Date = Date()) -> [CloudChat] {
        (j["data"] as? [[String: Any]] ?? j["sessions"] as? [[String: Any]] ?? []).compactMap { CloudChat($0, now: now) }
    }

    /// The service's words have changed before, so this reads every spelling seen so far:
    /// "running", "SESSION_STATUS_RUNNING", "SESSION_STATUS_BUCKET_WORKING".
    init?(_ j: [String: Any], now: Date = Date()) {
        guard let id = j["id"] as? String, id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        // Web addresses use this spelling.
        self.id = id.hasPrefix("cse_") ? "session_" + id.dropFirst(4) : id
        // A chat on someone's own computer that is only being shown elsewhere.
        if (j["environment_kind"] as? String ?? "").contains("bridge") { return nil }
        let meta = j["external_metadata"] as? [String: Any] ?? [:]
        func word(_ v: Any?) -> String { (v as? String ?? "").lowercased().replacingOccurrences(of: "session_status_bucket_", with: "").replacingOccurrences(of: "session_status_", with: "") }
        let words = ["worker_status", "session_status", "status", "lifecycle_status"].map { word(j[$0]) }
        if words.contains(where: { ["archived", "deleted", "expired"].contains($0) }) { return nil }
        let sum = (j["post_turn_summary"] ?? meta["post_turn_summary"]) as? [String: Any] ?? [:]
        let bucket = j["status_bucket"] != nil ? word(j["status_bucket"]) : word(sum["status_category"])
        let wants = sum["needs_action"] as? String ?? ""
        let act = (j["requires_action_details"] ?? meta["pending_action"]) as? [String: Any] ?? [:]
        title = Board.line(j["title"] as? String ?? "")
        at = ["updated_at", "last_event_at", "created_at"].lazy.compactMap { Limits.date(j[$0]) }.first ?? now
        let age = now.timeIntervalSince(at), day: TimeInterval = 86400

        if words.contains("requires_action") {
            let tool = act["tool_name"] as? String ?? ""
            phase = tool.isEmpty || tool == "AskUserQuestion" ? .question : .approval
            detail = Board.line(act["description"] as? String ?? act["action_description"] as? String ?? (wants.isEmpty ? "Waiting for your answer" : wants), 160)
        } else if words.contains("running") || words.contains("pending") || bucket == "working" {
            phase = .working
            activity = (j["task_summary"] ?? meta["task_summary"]).flatMap { $0 as? String }.map { Board.line($0, 60) }
        } else if bucket == "failed" {
            phase = .failed; detail = "Stopped on an error"
        } else if bucket == "blocked" {
            phase = .question; detail = Board.line(wants.isEmpty ? "Waiting for you" : wants, 160)
        } else { phase = .done }
        // Old ones aren't news.
        if phase != .working, age > 2 * day { return nil }
        if phase == .done ? age > 3 * 3600 : phase != .working && age > day / 2 { phase = .recent; detail = "" }

        let where_ = (j["session_context"] ?? j["config"]) as? [String: Any] ?? [:]
        repo = (where_["sources"] as? [[String: Any]] ?? []).lazy.compactMap { s -> String? in
            ((s["git_repository"] as? [String: Any])?["url"] as? String ?? s["url"] as? String).flatMap { Place.remote("[remote \"origin\"]\nurl = \($0)") }
        }.first
        branch = (meta["current_branches"] as? [String: String])?[""]
    }

    /// Stands in for a folder: its last part is the repository's name.
    var cwd: String { repo.map { "cloud://" + $0 } ?? "" }
    var place: Place? { repo.map { Place(key: $0, name: $0.components(separatedBy: "/").last ?? $0, root: "", branch: branch) } }
}

extension Board {
    /// The service knows best, so its list replaces what was known about an account's cloud chats.
    mutating func cloud(_ list: [CloudChat], account: String, now: Date = Date()) {
        let ids = Set(list.map(\.id))
        for s in sessions.values where s.isCloud && s.account == account && !ids.contains(s.id) { sessions[s.id] = nil }
        for c in list {
            let old = sessions[c.id]
            var s = old ?? Session(id: c.id, agent: .claude, since: c.at)
            s.account = account
            s.entry = "cloud"
            s.title = c.title
            s.cwd = c.cwd
            s.branch = c.branch
            s.updated = c.at
            s.activity = c.phase == .working ? c.activity : nil
            // Hidden until something new happens.
            if s.muted == true, c.at <= s.since, c.phase != .working { sessions[c.id] = s; continue }
            if s.muted == true, c.phase == .working, c.at <= s.since.addingTimeInterval(60) { sessions[c.id] = s; continue }
            if s.phase != c.phase {
                // It changed since the last look, so it is news now.
                s.since = old == nil || c.phase == .recent ? c.at : now
                s.phase = c.phase
                s.muted = nil
            }
            s.detail = c.detail
            sessions[c.id] = s
        }
    }
}
