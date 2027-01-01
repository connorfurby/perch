import Foundation
import SQLite3

/// Codex desktop may update its turn database before the session file is flushed.
/// Read only public thread metadata and status, never item JSON or credentials.
struct CodexIndex {
    var files: [String] = []
    var turns: [Seen] = []
    var metadata: [String: (cwd: String, title: String, id: String)] = [:]
    var stateAvailable = false
    var historyAvailable = false

    private final class Reader {
        let db: OpaquePointer
        init?(_ url: URL) {
            var handle: OpaquePointer?
            guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let handle else {
                sqlite3_close(handle)
                return nil
            }
            db = handle
            sqlite3_busy_timeout(db, 30)
            sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        }
        deinit { sqlite3_close(db) }
        func rows(_ sql: String) -> [[String]]? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
            defer { sqlite3_finalize(statement) }
            var result: [[String]] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    result.append((0..<sqlite3_column_count(statement)).map { index in
                        guard let p = sqlite3_column_text(statement, index) else { return "" }
                        return String(cString: p)
                    })
                case SQLITE_DONE: return result
                default: return nil
                }
            }
        }
    }

    init(_ account: Account, at now: Date) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: account.folder)) ?? []
        func reader(_ prefix: String) -> Reader? {
            let versions = names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".sqlite") }
                .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            for name in versions {
                if let db = Reader(account.file(name)) { return db }
            }
            return nil
        }
        let sessions = account.file("sessions").resolvingSymlinksInPath().path + "/"
        var byID: [String:(String, String, String)] = [:]
        var excluded = Set<String>()
        if let state = reader("state_") {
            let query = "SELECT id, cwd, title, rollout_path, source, archived FROM threads ORDER BY updated_at DESC LIMIT 128"
            if let rows = state.rows(query) {
                stateAvailable = true
                for row in rows {
                    let id = row[0]
                    if row[5] != "0" || row[4].lowercased().contains("subagent") { excluded.insert(id); continue }
                    var path = ""
                    if row[3].hasSuffix(".jsonl"), row[3].hasPrefix("/") {
                        let url = URL(fileURLWithPath: row[3]).resolvingSymlinksInPath()
                        if url.path.hasPrefix(sessions) {
                            path = url.path
                            files.append(path)
                            metadata[path] = (row[1], Board.line(row[2]), id)
                        }
                    }
                    byID[id] = (row[1], Board.line(row[2]), path)
                }
            }
        }
        guard let db = reader("thread_history_") else { return }
        // Bound the read to recent turns, ordered by their position in the conversation.
        let recent = "SELECT thread_id, status, started_at, completed_at, turn_id, rollout_ordinal FROM thread_turns"
        let sql = recent + " WHERE rowid IN (SELECT rowid FROM thread_turns ORDER BY rowid DESC LIMIT 256) ORDER BY rollout_ordinal DESC"
        guard let rows = db.rows(sql) else { return }
        historyAvailable = true
        var seen = Set<String>()
        for row in rows {
            let id = row[0]
            guard !id.isEmpty, !excluded.contains(id), seen.insert(id).inserted else { continue }
            let phase: Phase
            switch row[1] {
            case "inProgress", "in_progress": phase = .working
            case "completed", "interrupted": phase = .done
            case "failed": phase = .failed
            default: continue
            }
            guard let time = Double(row[3].isEmpty ? row[2] : row[3]) else { continue }
            let at = Date(timeIntervalSince1970: time > 1e11 ? time / 1000 : time)
            guard at <= now.addingTimeInterval(10), now.timeIntervalSince(at) < (phase == .working ? 900 : 3600) else { continue }
            let info = byID[id]
            if stateAvailable && info == nil { continue }
            var s = Seen(id: id, agent: .codex, account: account.id, phase: phase, at: at, cwd: info?.0 ?? "", title: info?.1 ?? "")
            s.transcript = info?.2 ?? ""
            s.turn = row[4]
            if row[1] == "interrupted" { s.detail = "You stopped it" }
            if phase == .failed { s.detail = "Turn failed" }
            turns.append(s)
        }
    }

    /// Reconcile the two sources once per thread. A buffered JSONL write can lag
    /// the database. Preserve richer activity and final responses from the log.
    func reconcile(_ sessions: inout [Seen]) {
        for turn in turns {
            guard let i = sessions.firstIndex(where: { $0.id == turn.id && $0.account == turn.account }) else {
                sessions.append(turn)
                continue
            }
            let log = sessions[i]
            if !turn.title.isEmpty { sessions[i].title = turn.title }
            if log.cwd.isEmpty { sessions[i].cwd = turn.cwd }
            if let current = log.turn, current != turn.turn, log.at > turn.at { continue }
            let same = log.turn != nil && log.turn == turn.turn
            if log.phase == .recent || turn.at > log.at || (same && log.phase == .working && turn.phase != .working) {
                sessions[i].phase = turn.phase
                sessions[i].at = max(turn.at, log.at)
                if !turn.detail.isEmpty || log.phase != turn.phase { sessions[i].detail = turn.detail }
                if turn.phase != .working { sessions[i].activity = nil }
            }
            sessions[i].turn = turn.turn
        }
    }
}
