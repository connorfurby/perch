import Foundation

/// Adds AgentsAbove to each agent's own settings, and takes it out again. Everything else in the
/// file stays, and the first change leaves a copy beside it.
enum Hooks {
    static let files: [Agent: String] = [.claude: "settings.json", .codex: "hooks.json", .grok: "hooks/perch.json"]

    static func events(_ a: Agent) -> [(String, String?)] {
        var list: [(String, String?)] = [("SessionStart", nil), ("UserPromptSubmit", nil), ("PostToolUse", nil), ("Stop", nil), ("SessionEnd", nil)]
        if a != .grok { list.append(("PermissionRequest", nil)) }
        if a == .claude { list.append(("PreToolUse", "AskUserQuestion|ExitPlanMode")) }
        if a != .codex { list += [("PostToolUseFailure", nil), ("Notification", nil), ("StopFailure", nil)] }
        if a == .grok { list.append(("PermissionDenied", nil)) }
        return list
    }

    static func isOurs(_ command: String) -> Bool { command.contains("/.perch/hook.sh") }

    static func without(_ settings: [String: Any]) -> [String: Any] {
        var out = settings
        guard var hooks = settings["hooks"] as? [String: Any] else { return out }
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept: [[String: Any]] = groups.compactMap { group in
                guard let list = group["hooks"] as? [[String: Any]] else { return group }
                let rest = list.filter { !isOurs($0["command"] as? String ?? "") }
                if rest.count == list.count { return group }
                if rest.isEmpty { return nil }
                var g = group
                g["hooks"] = rest
                return g
            }
            if kept.count == groups.count { hooks[event] = kept } else { hooks[event] = kept.isEmpty ? nil : kept }
        }
        out["hooks"] = hooks.isEmpty ? nil : hooks
        return out
    }

    static func with(_ settings: [String: Any], _ a: Account, command: String) -> [String: Any] {
        var out = without(settings)
        var hooks = out["hooks"] as? [String: Any] ?? [:]
        for (event, matcher) in events(a.agent) {
            var group: [String: Any] = ["hooks": [["type": "command", "command": "\(command) \(a.agent.rawValue) \(quoted(a.id))\(event == "PermissionRequest" ? " ask" : "")", "timeout": event == "SessionEnd" ? 3 : event == "PermissionRequest" ? 1800 : 5] as [String: Any]]]
            if let matcher { group["matcher"] = matcher }
            hooks[event] = (hooks[event] as? [Any] ?? []) + [group]
        }
        out["hooks"] = hooks
        return out
    }

    struct Trouble: LocalizedError { var errorDescription: String? }

    static func read(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 32 || $0 == 10 || $0 == 13 || $0 == 9 }) { return [:] }
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Trouble(errorDescription: "\(url.lastPathComponent) isn't valid JSON, so AgentsAbove left it alone.")
        }
        if let h = j["hooks"], !(h is [String: Any]) {
            throw Trouble(errorDescription: "The hooks in \(url.lastPathComponent) aren't in a shape AgentsAbove knows, so it left them alone.")
        }
        return j
    }

    static func installed(_ a: Account) -> Bool {
        guard let j = try? read(a.file(files[a.agent]!)), let hooks = j["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { value in
            (value as? [[String: Any]] ?? []).contains { g in
                (g["hooks"] as? [[String: Any]] ?? []).contains { isOurs($0["command"] as? String ?? "") }
            }
        }
    }

    /// Returns whether the file had to change.
    @discardableResult static func set(_ a: Account, on: Bool, home: URL = Paths.home) throws -> Bool {
        let fm = FileManager.default
        // Follow a link, so dotfiles kept in another folder stay linked.
        let url = a.file(files[a.agent]!).resolvingSymlinksInPath()
        if !on, !fm.fileExists(atPath: url.path) { return false }
        let old = try read(url)
        let new = on ? with(old, a, command: quoted(home.appendingPathComponent(".perch/hook.sh").path)) : without(old)
        if a.agent == .grok, new.isEmpty { try? fm.removeItem(at: url); return true }
        if NSDictionary(dictionary: new).isEqual(to: old) { return false }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = url.appendingPathExtension("before-perch")
        if fm.fileExists(atPath: url.path), !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: url, to: backup) }
        let mode = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions]
        try JSONSerialization.data(withJSONObject: new, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: url, options: .atomic)
        if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        return true
    }

    /// What the agents run. It leaves a note for the app and prints nothing, except when an agent
    /// asks for approval: then it waits, and passes on the button you press. If AgentsAbove isn't
    /// running, stops, or doesn't reply, it says nothing and the agent asks you itself.
    static let script = """
    #!/bin/sh
    # AgentsAbove: tells the menu bar app what an agent is doing, and passes on your answer
    # when you press Approve or Deny there. Safe to delete.
    set -f
    umask 077
    d="${0%/*}"
    agent=$1
    account=$2
    ask=$3
    app=
    [ -f "$d/pid" ] && read -r app < "$d/pid"
    if [ -n "$PERCH_QUIET" ] || [ -z "$app" ] || ! kill -0 "$app" 2>/dev/null; then cat > /dev/null; exit 0; fi
    p=$PPID; pid=0; tty=; i=0
    while [ "$i" -lt 6 ] && [ "${p:-0}" -gt 1 ]; do
      set -- $(ps -o ppid= -o tty= -o comm= -p "$p" 2>/dev/null)
      [ $# -ge 3 ] || break
      up=$1; on=$2; shift 2
      case "$*" in *claude*|*codex*|*grok*|node|*/node) pid=$p; tty=$on; break ;; esac
      p=$up; i=$((i + 1))
    done
    id="$$-$(date +%s)"
    f="$d/events/$id"
    { printf '%s\\t%s\\t%s\\t%s\\t%s\\n' "$pid" "$tty" "$CLAUDE_CODE_ENTRYPOINT" "$account" "$ask"; cat; } > "$f.tmp" 2>/dev/null && mv "$f.tmp" "$f.$agent"
    [ "$ask" = ask ] || exit 0
    a="$d/answers/$id"
    trap 'rm -f "$a"; exit 0' TERM INT HUP
    i=0
    while [ "$i" -lt 4400 ]; do
      said=
      [ -f "$a" ] && read -r said < "$a"
      case "$said" in
        allow) rm -f "$a"; echo '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'; exit 0 ;;
        deny) rm -f "$a"; echo '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from AgentsAbove"}}}'; exit 0 ;;
        hold) ;;
        "") [ "$i" -ge 8 ] && exit 0 ;;
        *) break ;;
      esac
      kill -0 "$app" 2>/dev/null && kill -0 "$PPID" 2>/dev/null || break
      sleep 0.4
      i=$((i + 1))
    done
    rm -f "$a"
    exit 0

    """
}
