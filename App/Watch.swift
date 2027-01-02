import CoreServices
import Foundation

/// Says which files changed under some folders, about a second after they do.
final class Eyes {
    private var stream: FSEventStreamRef?
    private let tell: ([String]) -> Void

    init?(_ folders: [String], _ tell: @escaping ([String]) -> Void) {
        self.tell = tell
        guard !folders.isEmpty else { return nil }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let heard: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            Unmanaged<Eyes>.fromOpaque(info).takeUnretainedValue().tell(list)
        }
        stream = FSEventStreamCreate(nil, heard, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// Reads what the tools write as they work, so a chat shows up however and whenever it began.
actor Watch {
    private struct Note { var at: Date; var tail: Live.Tail }
    /// Chat logs that changed lately, and whose they are.
    private var logs: [String: String] = [:]
    private var notes: [String: Note] = [:]
    private var heads: [String: (cwd: String, title: String, id: String)] = [:]
    private struct Snapshot {
        let signature: [Date]
        let readAt: Date
        let index: CodexIndex
    }
    private var snapshots = [String: Snapshot]()
    private var activeTurns = [String: Seen]()
    private func codexIndex(_ a: Account, _ now: Date) -> CodexIndex {
        // SQLite commits can land in the WAL without touching the main file.
        let signature = ["state_5.sqlite", "thread_history_1.sqlite"].flatMap { name in
            [name, name + "-wal"].map { file in
                ((try? FileManager.default.attributesOfItem(atPath: a.file(file).path))?[.modificationDate] as? Date) ?? .distantPast
            }
        }
        if let prior = snapshots[a.folder], prior.signature == signature, now.timeIntervalSince(prior.readAt) < 10 {
            return prior.index
        }
        let index = CodexIndex(a, at: now)
        snapshots[a.folder] = Snapshot(signature: signature, readAt: now, index: index)
        return index
    }
    private(set) var diagnostics = [String:String]()
    private var looked: [String: Date] = [:]

    /// Files that just changed.
    func touch(_ paths: [String], _ accounts: [Account]) {
        for p in paths where p.hasSuffix(".jsonl") {
            guard let a = accounts.first(where: { p.hasPrefix(URL(fileURLWithPath: $0.folder).resolvingSymlinksInPath().path + "/") }), Watch.chat(p, a.agent) else { continue }
            logs[p] = a.id
        }
    }

    private static func chat(_ p: String, _ agent: Agent) -> Bool {
        switch agent {
        case .claude: return p.contains("/projects/") && !p.contains("/subagents/") && !(p as NSString).lastPathComponent.hasPrefix("agent-")
        case .codex: return p.contains("/sessions/")
        case .grok: return p.contains("/sessions/") && p.hasSuffix("/updates.jsonl")
        }
    }

    func look(_ accounts: [Account], _ now: Date = Date()) -> [Seen] {
        // FSEvents may coalesce writes or miss a newly created sessions directory.
        for a in accounts where now.timeIntervalSince(looked[a.folder] ?? .distantPast) >= (a.agent == .codex ? 45 : 600) {
            looked[a.folder] = now
            for (u, _) in Logs.recent(a.file(a.agent == .claude ? "projects" : "sessions"), 12).prefix(40) where Watch.chat(u.path, a.agent) { logs[u.path] = a.id }
        }
        var indexes = [String:CodexIndex]()
        for a in accounts where a.agent == .codex {
            let index = codexIndex(a, now)
            indexes[a.id] = index
            for path in index.files { logs[path] = a.id }
            diagnostics[a.id] = "index \(index.stateAvailable ? "readable" : "unavailable"), history \(index.historyAvailable ? "readable" : "unavailable"), \(index.files.count) indexed logs, \(index.turns.count) recent turns"
        }
        var out: [Seen] = [], sure = Set<String>()
        for a in accounts where a.agent == .claude {
            let dir = a.file("sessions")
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                guard let d = try? Data(contentsOf: f), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                      var s = Live.claude(j, account: a.id), s.cwd != Paths.root.path, Processes.alive(s.pid) else { continue }
                // After a restart another program can have the same number.
                if let began = Limits.number(j["startedAt"]), let i = Processes.info(s.pid), i.started > began / 1000 + 5 { continue }
                sure.insert(s.id)
                let slug = s.cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined()
                let path = logs.first { $0.value == a.id && $0.key.hasSuffix("/\(s.id).jsonl") }?.key ?? a.file("projects/\(slug)/\(s.id).jsonl").path
                if let (_, t) = tail(path, .claude) {
                    s.transcript = path
                    s.title = head(path, .claude).title
                    if s.phase == .working { s.activity = t.activity }
                    if s.phase == .done { s.detail = t.said }
                }
                out.append(s)
            }
        }
        var open: [Agent: Bool] = [:]
        for (path, id) in logs {
            guard let a = accounts.first(where: { $0.id == id }), let (at, t) = tail(path, a.agent, since: now.addingTimeInterval(-43200)) else { logs[path] = nil; notes[path] = nil; heads[path] = nil; continue }
            // Claude Code's own list is better. Older versions don't keep one.
            if a.agent == .claude, FileManager.default.fileExists(atPath: a.file("sessions").path) { continue }
            let h = indexes[id]?.metadata[path] ?? head(path, a.agent), age = now.timeIntervalSince(at)
            guard !h.id.isEmpty, !sure.contains(h.id), h.cwd != Paths.root.path else { continue }
            if a.agent != .codex, open[a.agent] == nil { open[a.agent] = Processes.running(a.command) }
            var s = Seen(id: h.id, agent: a.agent, account: a.id, phase: .recent, at: at, cwd: h.cwd, title: h.title, transcript: path)
            s.turn = t.turn
            if open[a.agent] == true || (a.agent == .codex && age < 900) {
                if t.busy == true, age < 900 { s.phase = .working; s.activity = t.activity }
                if t.busy == false, age < 3600 { s.phase = t.failed ? .failed : .done; s.detail = t.said }
            }
            out.append(s)
        }
        for index in indexes.values { index.reconcile(&out) }
        // A database-only turn has no file whose age can move it to Recent.
        let reported = Set(out.map(\.id))
        for (id, var old) in activeTurns where !reported.contains(id) && now.timeIntervalSince(old.at) >= 900 {
            old.phase = .recent
            old.activity = nil
            out.append(old)
            activeTurns[id] = nil
        }
        for s in out where s.agent == .codex {
            activeTurns[s.id] = s.phase == .working ? s : nil
        }
        return out
    }

    /// The end of a log, read again only when it has grown.
    private func tail(_ path: String, _ agent: Agent, since: Date = .distantPast) -> (Date, Live.Tail)? {
        guard let at = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date, at >= since else { return nil }
        if let n = notes[path], n.at == at { return (at, n.tail) }
        let url = URL(fileURLWithPath: path)
        let t: Live.Tail
        if agent == .codex { t = Logs.codexState(url, previous: notes[path]?.tail) }
        else {
            let lines = Live.lines(Logs.tail(url, 200_000))
            t = agent == .claude ? Live.claudeTail(lines) : Live.grokTail(lines)
        }
        notes[path] = Note(at: at, tail: t)
        return (at, t)
    }

    private func head(_ path: String, _ agent: Agent) -> (cwd: String, title: String, id: String) {
        if let h = heads[path], !h.title.isEmpty { return h }
        let h = Logs.about(URL(fileURLWithPath: path), agent)
        heads[path] = h
        return h
    }
}

/// Remembers which project each folder is in. Apart from Watch, because macOS may stop to ask
/// you before it lets AgentsAbove look inside Documents or the Desktop.
actor Atlas {
    private var known: [String: (Place, Date)] = [:]
    func find(_ folders: Set<String>) -> [String: Place] {
        var out: [String: Place] = [:]
        for f in folders {
            if let k = known[f], Date().timeIntervalSince(k.1) < 45 { out[f] = k.0; continue }
            let p = Place.find(f)
            known[f] = (p, Date())
            out[f] = p
        }
        return out
    }
}
