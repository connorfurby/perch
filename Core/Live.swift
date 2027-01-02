import Foundation

/// What a tool's own files say about a chat right now. Hooks tell AgentsAbove the moment something
/// happens; this fills in chats that were already open, and everything no hook covers.
struct Seen: Equatable {
    var id: String
    var agent: Agent
    var account: String
    var phase: Phase
    var at: Date
    var cwd = ""
    var title = ""
    var detail = ""
    var activity: String?
    var pid: Int32 = 0
    var transcript = ""
    /// From a live status file, not worked out from a log.
    var sure = false
    var turn: String?
}

enum Live {
    typealias Line = [String: Any]

    static func lines(_ text: String) -> [Line] {
        text.components(separatedBy: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? Line }
    }

    /// Claude Code keeps one small file for every open chat.
    static func claude(_ j: Line, account: String) -> Seen? {
        guard let id = j["sessionId"] as? String, let pid = Limits.number(j["pid"]), let status = j["status"] as? String else { return nil }
        let ms = Limits.number(j["statusUpdatedAt"]) ?? Limits.number(j["updatedAt"]) ?? 0
        var s = Seen(id: id, agent: .claude, account: account, phase: .done, at: Date(timeIntervalSince1970: ms / 1000), cwd: j["cwd"] as? String ?? "", pid: Int32(pid), sure: true)
        switch status {
        case "busy": s.phase = .working
        case "waiting":
            let why = j["waitingFor"] as? String ?? ""
            s.phase = why.contains("permission") || why.contains("sandbox") || why.contains("worker") ? .approval : .question
            s.detail = why.isEmpty ? "" : why.prefix(1).uppercased() + why.dropFirst()
        default: break
        }
        return s
    }

    struct Tail: Equatable {
        /// Nil when the end of the log doesn't say.
        var busy: Bool?
        var activity: String?
        var said = ""
        var failed = false
        var turn: String?
    }

    static func claudeTail(_ all: [Line]) -> Tail {
        var t = Tail()
        for l in all.reversed() where l["isSidechain"] as? Bool != true {
            guard let type = l["type"] as? String, type == "assistant" || type == "user", let m = l["message"] as? Line else { continue }
            let blocks = m["content"] as? [Line] ?? []
            if t.busy == nil {
                let stopped = (m["content"] as? String ?? blocks.first?["text"] as? String ?? "").hasPrefix("[Request interrupted")
                t.busy = type == "user" ? !stopped : m["stop_reason"] as? String != "end_turn"
            }
            guard type == "assistant" else { continue }
            if t.said.isEmpty, let text = blocks.last(where: { $0["type"] as? String == "text" })?["text"] as? String { t.said = text }
            if t.activity == nil, let use = blocks.last(where: { $0["type"] as? String == "tool_use" }) {
                t.activity = doing(use["name"] as? String ?? "", use["input"] as? Line ?? [:])
            }
            if t.activity != nil, !t.said.isEmpty { break }
        }
        return t
    }

    static func codexTail(_ all: [Line]) -> Tail {
        var t = Tail()
        for l in all.reversed() {
            guard let p = l["payload"] as? Line, let type = p["type"] as? String else { continue }
            if t.turn == nil { t.turn = p["turn_id"] as? String }
            switch type {
            case "user_message", "task_started", "turn_started": if t.busy == nil { t.busy = true }; return t
            case "task_complete", "turn_complete", "turn_completed": if t.busy == nil { t.busy = false; t.said = p["last_agent_message"] as? String ?? "" }
            case "message":
                if p["role"] as? String == "user" { t.busy = t.busy ?? true; return t }
                if p["phase"] as? String == "final_answer", t.busy == nil {
                    t.busy = false
                    t.said = (p["content"] as? [Line])?.last?["text"] as? String ?? ""
                }
            case "item_started", "item_completed", "agent_reasoning", "exec_command_output_delta", "patch_apply_begin", "patch_apply_end":
                t.busy = t.busy ?? true
            case "agent_message":
                if p["phase"] as? String == "final_answer", t.busy == nil {
                    t.busy = false
                    t.said = p["message"] as? String ?? ""
                } else if p["phase"] as? String == "commentary" { t.busy = t.busy ?? true }
            case "reasoning", "function_call_output", "custom_tool_call_output", "exec_command_begin", "exec_command_end":
                t.busy = t.busy ?? true
            case "turn_aborted": if t.busy == nil { t.busy = false; t.said = "You stopped it" }
            case "turn_failed", "error":
                if t.busy == nil {
                    let message = p["message"] as? String ?? "Turn failed"
                    let limited = message.range(of: #"(?i)(usage.limit|rate.limit|quota.exceeded)"#, options: .regularExpression) != nil
                    if limited || type == "turn_failed" {
                        t.busy = false; t.failed = true; t.said = limited ? "Hit the usage limit" : Board.line(message)
                    }
                }
            case "function_call", "custom_tool_call", "local_shell_call":
                t.busy = t.busy ?? true
                guard t.activity == nil else { continue }
                var input = (p["arguments"] as? String).flatMap { lines($0).first } ?? (p["action"] as? Line) ?? [:]
                if let patch = p["input"] as? String { input["patch"] = patch }
                t.activity = doing(p["name"] as? String ?? "shell", input)
            default: break
            }
        }
        return t
    }

    static func grokTail(_ all: [Line]) -> Tail {
        var t = Tail()
        for l in all.reversed() {
            guard let p = l["params"] as? Line, let u = p["update"] as? Line, let kind = u["sessionUpdate"] as? String else { continue }
            if kind == "turn_completed" { t.busy = t.busy ?? false; return t }
            if ["user_message_chunk", "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update"].contains(kind) { t.busy = true }
            if kind == "tool_call", t.activity == nil, let title = u["title"] as? String { t.activity = Board.line(title, 60) }
            if t.activity != nil { return t }
        }
        return t
    }

    /// A tool and what it was given, in plain words.
    static func doing(_ tool: String, _ input: Line) -> String? {
        func name(_ key: String) -> String? { (input[key] as? String).map { ($0 as NSString).lastPathComponent } }
        switch tool {
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return "Editing \(name("file_path") ?? name("notebook_path") ?? "a file")"
        case "Read": return "Reading \(name("file_path") ?? "a file")"
        case "Grep", "Glob", "ToolSearch": return "Searching"
        case "WebFetch", "WebSearch", "web_search": return "Looking on the web"
        case "Task", "Agent": return "Directing helpers"
        case "TodoWrite", "TaskCreate", "TaskUpdate", "update_plan": return "Planning"
        case "AskUserQuestion", "ExitPlanMode": return nil
        case "apply_patch":
            let file = (input["patch"] as? String)?.components(separatedBy: "\n").first { $0.contains(" File: ") }?.components(separatedBy: " File: ").last
            return "Editing \(file.map { ($0 as NSString).lastPathComponent } ?? "files")"
        default: break
        }
        if let d = input["description"] as? String, tool == "Bash" { return Board.line(d, 60) }
        let command = input["cmd"] as? String ?? input["command"] as? String ?? (input["command"] as? [String])?.last
        if let command { return "Running \(Board.line(command, 50))" }
        if tool.hasPrefix("mcp__") { return "Using \(tool.components(separatedBy: "__").dropFirst().first?.replacingOccurrences(of: "_", with: " ") ?? "a connector")" }
        return tool.isEmpty ? nil : "Using \(tool)"
    }

    /// What you asked and what it last said, for handing a chat to another account.
    static func story(_ all: [Line], _ agent: Agent) -> (asked: [String], said: String) {
        var asked: [String] = [], said = ""
        if agent == .grok {
            // Grok writes a message in pieces.
            var last = ""
            for l in all {
                guard let u = (l["params"] as? Line)?["update"] as? Line, let kind = u["sessionUpdate"] as? String else { continue }
                let piece = (u["content"] as? Line)?["text"] as? String ?? ""
                if kind == "user_message_chunk" { if last == kind { asked[asked.count - 1] += piece } else { asked.append(piece) } }
                if kind == "agent_message_chunk" { said = last == kind ? said + piece : piece }
                last = kind
            }
            return (asked.filter { !$0.hasPrefix("<") }, said)
        }
        for l in all {
            let m = (agent == .codex ? l["payload"] : l["message"]) as? Line ?? [:]
            guard l["isSidechain"] as? Bool != true, l["isMeta"] as? Bool != true, let role = m["role"] as? String else { continue }
            let text = m["content"] as? String ?? (m["content"] as? [Line] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty || clean.hasPrefix("<") || clean.hasPrefix("[Request interrupted") || clean.hasPrefix("# AGENTS.md") { continue }
            if role == "user" { asked.append(clean) } else if role == "assistant" { said = clean }
        }
        if agent == .codex {
            let records = all.compactMap { $0["payload"] as? Line }
            if asked.isEmpty {
                asked = records.filter { $0["type"] as? String == "user_message" }.compactMap { $0["message"] as? String }
                    .filter { !$0.hasPrefix("<") && !$0.hasPrefix("# AGENTS.md") }
            }
            if said.isEmpty {
                said = records.last(where: { $0["type"] as? String == "agent_message" })?["message"] as? String ?? ""
            }
        }
        return (asked, said)
    }

    static func brief(_ s: Session, asked: [String], said: String) -> String {
        func cut(_ t: String, _ n: Int) -> String { t.count > n ? String(t.prefix(n)) + "…" : t }
        var out = "Carry on with work that was started in another chat (\(s.agent.tool)). The files are in this folder as that chat left them. Look at the recent changes first, tell me in a few lines where things stand, then continue.\n"
        if !s.title.isEmpty { out += "\nThe chat was called: \(s.title)\n" }
        if let first = asked.first { out += "\nWhat I asked at the start:\n\(cut(first, 1500))\n" }
        let later = asked.dropFirst().suffix(3)
        if !later.isEmpty { out += "\nWhat I asked most recently:\n" + later.map { "- \(cut($0, 700))" }.joined(separator: "\n") + "\n" }
        if !said.isEmpty { out += "\nThe last thing it told me:\n\(cut(said, 2000))\n" }
        return out
    }
}

extension Board {
    /// Ending on a question means it is waiting for an answer.
    static func finish(_ said: String) -> (Phase, String) {
        let end = said.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *_\t")) }
            .last { !$0.isEmpty } ?? ""
        return end.hasSuffix("?") ? (.question, line(end, 160)) : (.done, line(said, 160))
    }

    mutating func observe(_ x: Seen) {
        let known = sessions[x.id]
        var s = known ?? Session(id: x.id, agent: x.agent, since: x.at, updated: x.at)
        s.account = x.account
        if s.cwd.isEmpty { s.cwd = x.cwd }
        if s.title.isEmpty { s.title = x.title }
        if !x.transcript.isEmpty { s.transcript = x.transcript }
        if x.pid > 0 { s.pid = x.pid }
        if x.at > s.updated { s.updated = x.at }
        s.activity = x.phase == .working ? x.activity : nil

        func move(_ p: Phase, _ detail: String) {
            s.phase = p; s.detail = detail; s.since = x.at; s.waitTool = nil; s.waitAgent = nil
        }
        // A log is still being written for a moment after its hook has said "done".
        let nextTurn = x.agent == .codex && x.turn != nil && x.turn != s.codexTurn && x.at >= s.since
        if let turn = x.turn, x.at >= s.since { s.codexTurn = turn }
        let newer = nextTurn || x.at > s.since.addingTimeInterval(x.sure ? 0.5 : 3)
        let fresh = known == nil || (s.phase == .recent && s.muted != true)
        switch x.phase {
        case .working:
            // A log can lag behind a request for approval, so only a live status clears one.
            let held = s.phase.needsYou && s.waitTool != nil && !x.sure
            if s.phase != .working, fresh || (newer && !held) { move(.working, ""); s.muted = nil }
        case .approval, .question, .failed:
            if !s.phase.needsYou, fresh || newer || (x.agent == .codex && x.at >= s.since) { move(x.phase, x.detail) }
        case .done:
            let (phase, words) = Board.finish(x.detail)
            if fresh { move(.done, words) }
            else if s.phase == .working, newer || (x.agent == .codex && x.at >= s.since) { move(phase, words) }
            else if s.phase.needsYou, s.waitTool != nil, x.sure, newer { move(.done, "") }
        case .recent:
            if s.pid == 0, s.phase == .working || s.phase == .done { move(.recent, "") }
        }
        sessions[x.id] = s
    }
}
