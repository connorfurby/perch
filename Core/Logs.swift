import Foundation

/// Reads the logs Claude Code and Codex keep, for chats from before AgentsAbove was connected.
enum Logs {
    static func recent(_ root: URL, _ hours: Double) -> [(URL, Date)] {
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        let from = Date().addingTimeInterval(-hours * 3600)
        return all.compactMap { $0 as? URL }.compactMap { u in
            guard u.pathExtension == "jsonl", let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d > from else { return nil }
            return (u, d)
        }.sorted { $0.1 > $1.1 }
    }

    static func codexState(_ url: URL, previous: Live.Tail? = nil) -> Live.Tail {
        for size: UInt64 in [200_000, 4_000_000] {
            let state = Live.codexTail(Live.lines(tail(url, size)))
            if state.busy != nil { return state }
        }
        return previous ?? Live.Tail()
    }

    static func latestCodex(_ a: Account) -> URL? { recent(a.file("sessions"), 24).first?.0 }

    static func tail(_ url: URL, _ bytes: UInt64) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > bytes ? end - bytes : 0)
        return String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    }

    private static func head(_ url: URL, bytes: Int = 300_000) -> [[String: Any]] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        return String(decoding: (try? h.read(upToCount: bytes)) ?? Data(), as: UTF8.self).components(separatedBy: "\n").prefix(60)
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
            var records = head(url)
            // Desktop sessions can embed a long instruction block in the very first line.
            if !records.contains(where: { $0["type"] as? String == "session_meta" }) {
                records = head(url, bytes: 4_000_000)
            }
            let lines = records.compactMap { l in (l["payload"] as? [String: Any]).map { (l["type"] as? String ?? "", $0) } }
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
