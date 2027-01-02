import Foundation

/// One thing an agent told us, through hook.sh.
struct Event {
    var agent: Agent
    var name: String
    var session: String
    var json: [String: Any]
    var pid: Int32 = 0
    var tty = ""
    var entry = ""
    var account = ""
    /// Set when the hook is waiting for an answer.
    var ticket = ""

    func text(_ keys: String...) -> String {
        for k in keys { if let s = json[k] as? String, !s.isEmpty { return s } }
        return ""
    }

    /// The file is one line of tab-separated facts about the process, then the agent's JSON.
    init?(file: Data, from source: String, named: String = "") {
        guard let cut = file.firstIndex(of: 10),
              let json = (try? JSONSerialization.jsonObject(with: file[(cut + 1)...])) as? [String: Any]
        else { return nil }
        let head = String(decoding: file[..<cut], as: UTF8.self).components(separatedBy: "\t")
        self.init(json: json, from: source)
        pid = Int32(head.first ?? "") ?? 0
        tty = head.count > 1 ? head[1] : ""
        entry = head.count > 2 ? head[2] : ""
        // When Grok runs Claude's hook, the account named there is Claude's.
        if agent.rawValue == source, head.count > 3 { account = head[3] }
        if head.count > 4, head[4] == "ask" { ticket = named }
    }

    init?(json: [String: Any], from source: String) {
        // Cursor runs Claude's hooks too, and it isn't an agent AgentsAbove shows.
        guard json["cursor_version"] == nil, var agent = Agent(rawValue: source) else { return nil }
        // Grok Build also runs Claude's hooks. Its own field names give it away.
        if json["hookEventName"] != nil { agent = .grok }
        self.agent = agent
        self.json = json
        name = ""
        session = ""
        name = text("hook_event_name")
        session = text("session_id", "sessionId")
        if name.isEmpty || session.isEmpty { return nil }
    }
}

/// Turns events into the list of sessions. No files, no clock of its own: easy to test.
struct Board {
    var sessions: [String: Session] = [:]

    mutating func apply(_ e: Event, at now: Date = Date()) {
        var s = sessions[e.session] ?? Session(id: e.session, agent: e.agent, since: now)
        s.agent = e.agent
        if !e.account.isEmpty { s.account = e.account } else if s.account.isEmpty { s.account = e.agent.rawValue }
        s.updated = now
        if e.pid > 0 { s.pid = e.pid; s.tty = e.tty; s.entry = e.entry }
        if s.cwd.isEmpty { s.cwd = e.text("cwd") }
        let transcript = e.text("transcript_path", "transcriptPath")
        if !transcript.isEmpty { s.transcript = transcript }
        let named = e.text("session_title")
        if !named.isEmpty { s.title = Board.line(named) }

        let tool = e.text("tool_name", "toolName")
        let sub = e.text("agent_id", "agentId")

        func move(_ p: Phase, _ detail: String = "", tool: String? = nil) {
            if s.phase != p || s.detail != detail { s.since = now }
            s.phase = p
            s.detail = detail
            s.muted = nil
            if p != .working { s.activity = nil }
            s.waitTool = tool
            s.waitAgent = tool == nil ? nil : sub
        }

        switch e.name {
        case "SessionStart":
            if s.phase == .recent { move(.done) }
        case "UserPromptSubmit":
            let prompt = e.text("prompt")
            if s.title.isEmpty, let c = prompt.first, c != "/", c != "<" { s.title = Board.line(prompt) }
            move(.working)
        case "PreToolUse", "PermissionRequest":
            let input = (e.json["tool_input"] ?? e.json["toolInput"]) as? [String: Any] ?? [:]
            if tool == "AskUserQuestion" {
                let first = (input["questions"] as? [[String: Any]])?.first?["question"] as? String
                move(.question, Board.line(first ?? "Pick an answer", 160), tool: tool)
            } else if tool == "ExitPlanMode" {
                move(.approval, "The plan is ready to review", tool: tool)
            } else if e.name == "PermissionRequest" {
                move(.approval, Board.ask(tool, input), tool: tool)
            }
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            if s.phase.needsYou, let wait = s.waitTool {
                if wait == tool, s.waitAgent == sub { move(.working) }
            } else if sub.isEmpty, s.phase != .working {
                move(.working)
            }
        case "Notification":
            let kind = e.text("notification_type", "notificationType")
            let message = Board.line(e.text("message"), 160)
            switch kind {
            case "permission_prompt": if !s.phase.needsYou { move(.approval, message) }
            case "elicitation_dialog", "elicitation_url_dialog": move(.question, message)
            case "elicitation_complete", "elicitation_response": if s.phase == .question { move(.working) }
            case "idle_prompt": if s.phase == .working { move(.done) }
            default: break
            }
        case "Stop":
            let (phase, words) = Board.finish(e.text("last_assistant_message", "lastAssistantMessage"))
            move(phase, words)
        case "StopFailure":
            let why = e.text("error").replacingOccurrences(of: "_", with: " ")
            move(.failed, why == "rate limit" ? "Hit the usage limit" : Board.line(why.isEmpty ? "Something went wrong" : why))
        case "SessionEnd":
            if e.text("reason") == "clear" || (s.title.isEmpty && s.detail.isEmpty) {
                sessions[e.session] = nil
                return
            }
            move(.recent)
            s.pid = 0
        default:
            return
        }
        sessions[e.session] = s
    }

    /// Sessions whose program has gone become "closed"; closed ones leave after half a day.
    mutating func sweep(at now: Date = Date(), alive: (Int32) -> Bool) {
        for (id, var s) in sessions {
            if s.isCloud { continue }
            if s.phase != .recent, s.pid > 0 ? !alive(s.pid) : now.timeIntervalSince(s.updated) > 3 * 3600 {
                s.phase = .recent
                s.detail = ""
                s.pid = 0
                s.since = s.updated
                sessions[id] = s
            }
            if s.phase == .recent, now.timeIntervalSince(s.updated) > 12 * 3600 { sessions[id] = nil }
        }
    }

    /// The first line of some text, cut to fit.
    static func line(_ s: String, _ limit: Int = 80) -> String {
        let first = s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " #*\t")) }
            .first { !$0.isEmpty } ?? ""
        return first.count > limit ? first.prefix(limit - 1) + "…" : first
    }

    /// What an approval is for: the command, the file, or just the tool.
    static func ask(_ tool: String, _ input: [String: Any]) -> String {
        if let c = input["command"] as? String { return line(c, 160) }
        if let c = input["command"] as? [String] { return line(c.joined(separator: " "), 160) }
        for key in ["file_path", "path", "filePath"] {
            if let p = input[key] as? String { return "\(tool) \((p as NSString).lastPathComponent)" }
        }
        if let u = input["url"] as? String { return line(u, 160) }
        return tool.hasPrefix("mcp__") ? "Use " + tool.dropFirst(5).replacingOccurrences(of: "__", with: ": ") : "Use \(tool)"
    }
}
