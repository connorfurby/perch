import SQLite3
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok  \(what)" : "FAIL  \(what)"); if !ok { failures += 1 } }
func obj(_ s: String) -> [String: Any] { (try! JSONSerialization.jsonObject(with: Data(s.utf8))) as! [String: Any] }
func ev(_ name: String, _ more: [String: Any] = [:], _ a: String = "claude") -> Event {
    Event(json: ["hook_event_name": name, "session_id": "s", "cwd": "/x/site"].merging(more) { $1 }, from: a)!
}

// Sessions
var b = Board()
var s: Session { b.sessions["s"]! }
b.apply(ev("SessionStart")); check(s.phase == .done, "a new chat is your turn")
b.apply(ev("UserPromptSubmit", ["prompt": "Fix the header\nplease"])); check(s.phase == .working && s.title == "Fix the header", "a prompt starts work and names the chat")
b.apply(ev("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "npm test"]])); check(s.phase == .approval && s.detail == "npm test", "an approval says what for")
b.apply(ev("Notification", ["notification_type": "permission_prompt", "message": "Claude needs your permission"])); check(s.detail == "npm test", "the later notice doesn't replace it")
b.apply(ev("PostToolUse", ["tool_name": "Read"])); check(s.phase == .approval, "another tool finishing doesn't clear it")
b.apply(ev("PostToolUse", ["tool_name": "Bash", "agent_id": "a1"])); check(s.phase == .approval, "nor does a helper's")
b.apply(ev("PostToolUse", ["tool_name": "Bash"])); check(s.phase == .working, "the tool running does")
b.apply(ev("PreToolUse", ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "Red or blue?"]]]])); check(s.phase == .question && s.detail == "Red or blue?", "a question shows its words")
b.apply(ev("PostToolUse", ["tool_name": "AskUserQuestion"])); check(s.phase == .working, "answering clears it")
b.apply(ev("Stop", ["last_assistant_message": "Done.\n\nShall I push it?"])); check(s.phase == .question, "ending on a question counts as one")
b.apply(ev("PostToolUse", ["tool_name": "Read"])); check(s.phase == .working, "work picking up again clears it")
b.apply(ev("Stop", ["last_assistant_message": "All done."])); check(s.phase == .done, "otherwise it is your turn")
b.apply(ev("StopFailure", ["error": "rate_limit"])); check(s.phase == .failed && s.detail == "Hit the usage limit", "limits are explained")
b.sweep { _ in false }; check(s.phase == .failed, "a chat with no known program isn't called dead")
b.sessions["s"]!.pid = 5; b.sweep { _ in false }; check(s.phase == .recent, "a chat whose program has gone is closed")
b.sweep(at: Date().addingTimeInterval(13 * 3600)) { _ in false }; check(b.sessions.isEmpty, "and leaves after half a day")
let g = Event(json: ["hookEventName": "stop", "hook_event_name": "Stop", "sessionId": "g"], from: "claude")
check(g?.agent == .grok && g?.session == "g", "Grok running Claude's hooks is still Grok")
check(Event(json: ["hook_event_name": "Stop", "session_id": "c", "cursor_version": "2"], from: "claude") == nil, "Cursor is ignored")
let f = Event(file: Data("42\tttys003\tcli\n{\"hook_event_name\":\"Stop\",\"session_id\":\"z\"}".utf8), from: "codex")
check(f?.pid == 42 && f?.tty == "ttys003" && f?.agent == .codex, "hook files read back")

// Live files
func at(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + s) }
let reg = Live.claude(obj(#"{"pid":77,"sessionId":"r","cwd":"/x/site","status":"busy","statusUpdatedAt":1800000000000}"#), account: "claude-2")!
check(reg.phase == .working && reg.pid == 77 && reg.at == at(0), "Claude Code's live file")
check(Live.claude(obj(#"{"pid":7,"sessionId":"r","status":"waiting","waitingFor":"permission prompt"}"#), account: "c")?.phase == .approval, "and when it waits")
b = Board(); b.observe(reg); check(b.sessions["r"]?.phase == .working && b.sessions["r"]?.account == "claude-2", "a chat AgentsAbove never heard from shows up working")
func seen(_ p: Phase, _ t: Double, _ d: String = "", sure: Bool = true) -> Seen { Seen(id: "r", agent: .claude, account: "c", phase: p, at: at(t), detail: d, sure: sure) }
func hook(_ n: String, _ t: Double, _ m: [String: Any] = [:]) { b.apply(Event(json: ["hook_event_name": n, "session_id": "r"].merging(m) { $1 }, from: "claude")!, at: at(t)) }
hook("PermissionRequest", 5, ["tool_name": "Write", "tool_input": ["file_path": "/a/b.txt"]])
b.observe(seen(.working, 4)); check(b.sessions["r"]?.phase == .approval, "an older status doesn't clear an approval")
b.observe(seen(.working, 9, sure: false)); check(b.sessions["r"]?.phase == .approval, "nor does a log")
b.observe(seen(.working, 9)); check(b.sessions["r"]?.phase == .working, "saying yes does, whatever it was for")
b.observe(seen(.done, 12, "Ready.\nDeploy it?")); check(b.sessions["r"]?.phase == .question, "stopping on a question, without a hook")
b.sessions["r"]!.phase = .recent; b.sessions["r"]!.muted = true; b.sessions["r"]!.since = at(13)
b.observe(seen(.done, 13)); check(b.sessions["r"]?.phase == .recent, "a hidden chat stays hidden")
b.observe(seen(.working, 14)); check(b.sessions["r"]?.phase == .working, "until it works again")
let cl = Live.claudeTail(Live.lines(#"{"type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/a/Panel.swift"}}]}}"# + "\n" + #"{"type":"mode"}"#))
check(cl.busy == true && cl.activity == "Editing Panel.swift", "what Claude is doing")
check(Live.claudeTail(Live.lines(#"{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Done"}]}}"#)).busy == false, "when Claude is done")
let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"#, call = #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\": \"npm test\"}"}}"#
let ended = #"{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"All done."}}"#
check(Live.codexTail(Live.lines([started, call].joined(separator: "\n"))) == Live.Tail(busy: true, activity: "Running npm test"), "what Codex is doing")
check(Live.codexTail(Live.lines([started, call, ended].joined(separator: "\n"))).busy == false, "when Codex is done")
check(Live.grokTail(Live.lines(#"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","title":"Read a.ts"}}}"#)).activity == "Read a.ts", "what Grok is doing")
let tale = Live.story(Live.lines(#"{"type":"user","message":{"role":"user","content":"Build a shop"}}"# + "\n" + #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Cart works."}]}}"#), .claude)
let note1 = Live.brief(Session(id: "1", agent: .claude, title: "Shop"), asked: tale.asked, said: tale.said)
check(note1.contains("Build a shop") && note1.contains("Cart works."), "a handover carries the story")

let gs = Live.story(Live.lines(["user_message_chunk|Fix", "user_message_chunk| it", "agent_message_chunk|Fixed."].map { l in let p = l.components(separatedBy: "|"); return "{\"params\":{\"update\":{\"sessionUpdate\":\"\(p[0])\",\"content\":{\"text\":\"\(p[1])\"}}}}" }.joined(separator: "\n")), .grok)
check(gs.asked == ["Fix it"] && gs.said == "Fixed.", "Grok's story, from its pieces")
b.observe(Seen(id: "c", agent: .codex, account: "codex", phase: .working, at: at(0))); b.sessions["c"]!.phase = .done; b.sessions["c"]!.since = at(10)
b.observe(Seen(id: "c", agent: .codex, account: "codex", phase: .working, at: at(11))); check(b.sessions["c"]?.phase == .done, "a log finishing its last lines isn't new work")

// Projects
let ground = FileManager.default.temporaryDirectory.appendingPathComponent("agentsabove-git-\(getpid())").resolvingSymlinksInPath()
func put(_ p: String, _ t: String) { let u = ground.appendingPathComponent(p); try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try! t.write(to: u, atomically: true, encoding: .utf8) }
put("one/.git/HEAD", "ref: refs/heads/main\n"); put("one/.git/config", "[core]\n[remote \"origin\"]\n\turl = git@github.com:Me/Site.git\n"); put("one/src/a", "")
put("two/.git/HEAD", "ref: refs/heads/feature/x\n"); put("two/.git/config", "[remote \"origin\"]\n\turl = https://token@github.com/me/site\n")
put("one/.git/worktrees/w/HEAD", "ref: refs/heads/fix\n"); put("tree/.git", "gitdir: \(ground.path)/one/.git/worktrees/w\n")
put("bare/file", "")
let p1 = Place.find(ground.path + "/one/src"), p2 = Place.find(ground.path + "/two"), p3 = Place.find(ground.path + "/tree")
check(p1.key == "github.com/me/site" && p1.key == p2.key && p2.key == p3.key, "two copies and a worktree are one project")
check(p1.branch == "main" && p2.branch == "feature/x" && p3.branch == "fix" && p1.name == "site", "each on its own branch")
check(Place.find(ground.path + "/bare").name == "bare", "a plain folder is a project too")
try? FileManager.default.removeItem(at: ground)
var book = Book(), utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
let w1 = Session(id: "a", agent: .claude, account: "claude", updated: at(0)), w2 = Session(id: "b", agent: .codex, account: "codex", updated: at(0))
book.note(w1, p1, working: 2, at: at(0), utc); book.note(w2, p2, working: 3, at: at(0), utc)
check(book.projects.count == 1 && book.projects[p1.key]!.accounts == ["claude", "codex"] && book.days.values.first!.total == 5, "work adds up across accounts")
book.note(w1, Place(key: "/other", name: "other", root: "/other"), working: 1, at: at(0), utc); book.join("/other", to: p1.key)
check(book.projects.count == 1 && book.projects[p1.key]!.minutes == 6 && book.key("/other") == p1.key, "projects joined by hand")
book.split(p1.key); check(book.key("/other") == "/other", "and separated")

var loose = Book(); loose.note(w1, Place(key: "/x/create-a-task", name: "create-a-task", root: "/x/create-a-task", repo: false), working: 2, at: at(0), utc)
check(loose.projects.isEmpty && loose.days.values.first?.total == 2, "a loose folder isn't a project, but its time counts")

// Cloud chats
let noon = ISO8601DateFormatter().date(from: "2027-01-01T20:50:00Z")!
func cloud(_ s: String) -> CloudChat? { CloudChat(obj(s), now: noon) }
let run = cloud(#"{"id":"session_1","title":"Tracker","session_status":"SESSION_STATUS_RUNNING","updated_at":"2027-01-01T20:48:15.141025Z","task_summary":"Reading","environment_kind":"anthropic_cloud","status_bucket":"SESSION_STATUS_BUCKET_WORKING","session_context":{"sources":[{"git_repository":{"url":"https://github.com/Me/Site"}}]},"external_metadata":{"current_branches":{"":"claude/x"}}}"#)!
check(run.phase == .working && run.activity == "Reading" && run.repo == "github.com/me/site" && run.branch == "claude/x", "a running cloud chat")
check(run.place?.key == p1.key, "belongs to the same project as the copy on this Mac")
check(cloud(#"{"id":"cse_2","worker_status":"requires_action","updated_at":"2027-01-01T20:48:15Z","config":{"sources":[{"type":"git_repository","url":"https://github.com/me/site"}]}}"#).map { $0.phase == .question && $0.id == "session_2" && $0.repo == p1.key } == true, "the other spelling, waiting for you")
check(cloud(#"{"id":"s3","session_status":"SESSION_STATUS_IDLE","status_bucket":"SESSION_STATUS_BUCKET_BLOCKED","updated_at":"2027-01-01T20:00:00Z","post_turn_summary":{"needs_action":"Run the migration"}}"#)?.detail == "Run the migration", "what it needs from you")
check(cloud(#"{"id":"s4","session_status":"SESSION_STATUS_IDLE","updated_at":"2026-12-20T20:00:00Z"}"#) == nil && cloud(#"{"id":"s5","status":"archived"}"#) == nil && cloud(#"{"id":"../x","status":"running"}"#) == nil, "old, archived and odd ones are left out")
b = Board(); b.cloud([run], account: "claude-2", now: noon)
check(b.sessions["session_1"]?.isCloud == true && b.sessions["session_1"]?.folder == "site", "it reaches the list")
b.sweep(at: noon.addingTimeInterval(86400)) { _ in false }; check(b.sessions["session_1"]?.phase == .working, "having no program here doesn't close it")
var ends2 = run; ends2.phase = .done; ends2.at = noon.addingTimeInterval(-50); b.cloud([ends2], account: "claude-2", now: noon)
check(b.sessions["session_1"]?.phase == .done && b.sessions["session_1"]?.since == noon, "finishing counts as news")
b.cloud([], account: "claude-2", now: noon); check(b.sessions.isEmpty, "and it leaves when the list drops it")

var odd = Session(id: "o", agent: .codex, since: Date()); odd.cwd = "/x/create-a-scheduled-task-called-weekday"
check(odd.heading == "Create a scheduled task called weekday" && odd.folder == Agent.codex.tool, "a loose ChatGPT chat reads as words")
odd.cwd = "/x/my-app"; check(odd.heading == "my-app", "a real folder keeps its name")

// Forecasts
let fast = Limit(name: "Session", used: 80, resets: at(3 * 3600)), slow = Limit(name: "Session", used: 20, resets: at(3600))
check(abs(fast.runsOut(at(0))!.timeIntervalSince(at(1800))) < 1 && slow.runsOut(at(0)) == nil, "warns only when it will run out early")
check(Usage(account: "a", agent: .claude, name: "A", limits: [Limit(name: "Session", used: 100, resets: at(10)), Limit(name: "Week", used: 100, resets: at(90))]).freeAt(at(0)) == at(90), "an account is free when its last full limit resets")

// Limits
let c = Limits.claude(obj(#"{"five_hour":{"utilization":6.5,"resets_at":"2026-11-04T04:59:59.943648+00:00"},"seven_day":{"utilization":35,"resets_at":null},"seven_day_opus":null,"limits":[{"percent":12,"resets_at":"2026-11-04T04:59:59Z","scope":{"model":{"display_name":"Fable"}}}]}"#))
check(c.map(\.name) == ["Session", "Week", "Fable week"] && c[0].used == 6.5 && c[0].resets != nil, "Claude limits")
let x = Limits.codex(obj(#"{"rate_limit":{"primary_window":{"used_percent":20,"limit_window_seconds":18000,"reset_at":1800000000},"secondary_window":{"used_percent":40,"limit_window_seconds":604800,"reset_at":1800000000}}}"#))
check(x.map(\.name) == ["Session", "Week"] && x[1].used == 40, "Codex limits")
let l = Limits.codexLog("x\n" + #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":9.5,"window_minutes":300,"resets_at":1800000000},"secondary":null}}}"# + "\n")
check(l.count == 1 && l[0].used == 9.5, "Codex limits from its log")
let k = Limits.grok(obj(#"{"config":{"creditUsagePercent":12.5,"currentPeriod":{"start":"2026-10-01T00:00:00Z","end":"2026-10-08T00:00:00Z"}}}"#))
check(k.first?.name == "Week" && k.first?.used == 12.5, "Grok limits")
check(Limits.grok(obj(#"{"monthlyLimit":{"val":2000},"usage":{"totalUsed":{"val":500}}}"#)).first?.used == 25, "Grok's older answer")
let gu = "Welcome!\n{\n  \"status\": \"ok\", \"period\": \"weekly\", \"usedPercent\": 100, \"resetsAt\": \"2099-01-02T00:17:00Z\", \"partialFailure\": null\n}\n"
if case .limits(let w) = Limits.grokUsage(gu) { check(w.first?.name == "Week" && w.first?.now() == 100 && w.first?.resets != nil, "Grok's usage command") } else { check(false, "Grok's usage command") }
check(Limits.grokUsage("{\"status\":\"apiKey\"}") != .unknown && Limits.grokUsage("command not found") == .unknown, "and when it has nothing to say")
check(Limits.newest([obj(#"{"claudeAiOauth":{"accessToken":"old","expiresAt":1000}}"#), obj(#"{"mcpOAuth":{}}"#), obj(#"{"claudeAiOauth":{"accessToken":"new","expiresAt":9000}}"#)])?.key == "new", "the newest Claude sign-in wins")
check(Limits.grokKey(obj(#"{"https://accounts.x.ai/sign-in":{"key":"old"},"https://auth.x.ai::1":{"key":"new"}}"#))?.key == "new", "Grok's newer sign-in wins")
check(Limits.claude([:]).isEmpty && Limits.codex([:]).isEmpty && Limits.grok([:]).isEmpty, "surprises show nothing")
check(Limit(name: "a", used: 90, resets: Date(timeIntervalSinceNow: -5)).now() == 0, "a window that has reset is empty")

// Settings files
let home = FileManager.default.temporaryDirectory.appendingPathComponent("agentsabove-test-\(getpid())")
let me = Account.main(.claude, home: home)
let file = home.appendingPathComponent(".claude/settings.json")
try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
let before = #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
try! before.write(to: file, atomically: true, encoding: .utf8)
try! Hooks.set(me, on: true, home: home); try! Hooks.set(me, on: true, home: home)
let on = try! Hooks.read(file)
check(Hooks.installed(me) && ((on["hooks"] as! [String: Any])["Stop"] as! [Any]).count == 2, "connecting twice adds one hook and keeps yours")
let ends = ((on["hooks"] as! [String: Any])["SessionEnd"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]]
check(ends[0]["timeout"] as? Int == 3, "the goodbye hook keeps to the 3 seconds Codex allows")
check(try! !Hooks.set(me, on: true, home: home), "a file that is already right isn't touched")
try! Hooks.set(me, on: false, home: home)
check(NSDictionary(dictionary: try! Hooks.read(file)).isEqual(to: obj(before)), "disconnecting puts the file back")
try! "{ // broken".write(to: file, atomically: true, encoding: .utf8)
check((try? Hooks.set(me, on: true, home: home)) == nil && (try! String(contentsOf: file, encoding: .utf8)) == "{ // broken", "a file it can't read is left alone")

// Accounts
let fm = FileManager.default
for d in [".claude-work", ".claude-plugin-junk", ".codex-side"] { try! fm.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true) }
try! #"{"oauthAccount":{"emailAddress":"Me@Work.com"}}"#.write(to: home.appendingPathComponent(".claude-work/.claude.json"), atomically: true, encoding: .utf8)
let middle = Data(#"{"email":"side@x.com"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
try! "{\"tokens\":{\"id_token\":\"a.\(middle).c\"}}".write(to: home.appendingPathComponent(".codex-side/auth.json"), atomically: true, encoding: .utf8)
var all = Account.find([], home: home)
check(all.map(\.id) == ["claude", "claude-work", "codex-side"], "finds the accounts already on this Mac, and nothing else")
check(all[1].name == "Work" && all[1].email(home: home) == "Me@Work.com" && all[2].email(home: home) == "side@x.com", "and who they belong to")
all[1].hidden = true
check(Account.find(all, home: home) == all, "a removed account stays removed")
let extra = Account.fresh(.claude, among: all, home: home)
check(extra.id == "claude-2" && Account.fresh(.grok, among: all, home: home).isMain, "a new account gets its own folder")
check(extra.prefix == "CLAUDE_CONFIG_DIR=\(home.path)/.claude-2 " && me.prefix.isEmpty, "and its own setting")
check(quoted("a b'c") == "'a b'\\''c'", "odd names are safe in a shell")
check(me.keychain == "Claude Code-credentials" && Account(id: "x", agent: .claude, name: "", folder: "abc").keychain == "Claude Code-credentials-ba7816bf", "and its own Keychain entry")
let found = Browser.profiles(obj(#"{"profile":{"info_cache":{"Profile 1":{"name":"Work","user_name":"me@work.com"},"Default":{"name":"Me","user_name":""}}}}"#))
check(found.map(\.folder) == ["Default", "Profile 1"] && found[0].email == nil, "browser profiles")
let browsers = found.map { Browser(app: "/Applications/Google Chrome.app", name: "Chrome", profile: $0.folder, profileName: $0.name, email: $0.email) }
check(Account.match("Me@Work.com", browsers)?.profile == "Profile 1" && Account.match(nil, browsers) == nil, "the matching profile is chosen by its address")
check(browsers[1].arguments("https://claude.ai") == ["-n", "-a", "/Applications/Google Chrome.app", "--args", "--profile-directory=Profile 1", "https://claude.ai"], "and links open in it")
try? FileManager.default.removeItem(at: home)

// The hook itself, run the way an agent runs it
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentsabove hook \(getpid())")
try! FileManager.default.createDirectory(at: dir.appendingPathComponent("events"), withIntermediateDirectories: true)
try! Hooks.script.write(to: dir.appendingPathComponent("hook.sh"), atomically: true, encoding: .utf8)
func runHook(_ more: [String] = [], _ meanwhile: () -> Void = {}) -> (String, Int32) {
    let p = Process(), i = Pipe(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [dir.appendingPathComponent("hook.sh").path, "claude", "claude-2"] + more
    p.standardInput = i; p.standardOutput = o
    try! p.run()
    i.fileHandleForWriting.write(Data(#"{"hook_event_name":"Stop","session_id":"h","last_assistant_message":"a\nb"}"#.utf8)); try! i.fileHandleForWriting.close()
    meanwhile()
    let out = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return (out, p.terminationStatus)
}
func notes() -> [URL] { try! FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("events"), includingPropertiesForKeys: nil) }
var r = runHook(); check(r.0 == "" && r.1 == 0 && notes().isEmpty, "with AgentsAbove closed the hook does nothing")
try! "\(getpid())\n".write(to: dir.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
r = runHook(); check(r.0 == "" && r.1 == 0 && notes().count == 1, "with AgentsAbove open it leaves one note and prints nothing")
let note = notes().first.flatMap { Event(file: try! Data(contentsOf: $0), from: $0.pathExtension) }
check(note?.session == "h" && note?.account == "claude-2", "which the app can read, account and all")
let answers = dir.appendingPathComponent("answers")
try! FileManager.default.createDirectory(at: answers, withIntermediateDirectories: true)
func asked(_ say: Ask.Answer?) -> String {
    for n in notes() { try! FileManager.default.removeItem(at: n) }
    return runHook(["ask"]) {
        while notes().filter({ $0.pathExtension == "claude" }).isEmpty { usleep(20_000) }
        guard let say else { return }
        let n = notes()[0], id = n.deletingPathExtension().lastPathComponent
        check(Event(file: try! Data(contentsOf: n), from: "claude", named: id)?.ticket == id, "the note says someone is waiting")
        Ask.write(.hold, id, in: answers); usleep(600_000); Ask.write(say, id, in: answers)
    }.0
}
check(asked(.allow).contains(#""behavior":"allow""#), "Approve reaches the agent")
check(asked(.deny).contains(#""behavior":"deny""#), "so does Deny")
check(asked(.pass) == "", "leaving it to the agent says nothing")
check(asked(nil) == "", "and if AgentsAbove doesn't reply, the agent asks by itself")
check(try! FileManager.default.contentsOfDirectory(atPath: answers.path).isEmpty, "no answers are left lying around")
try? FileManager.default.removeItem(at: dir)

// What you are asked to approve
check(Ask.full("Bash", ["command": "echo hi\nrm -rf ~/x", "description": "Say hi"]) == "echo hi\nrm -rf ~/x", "every line of a command shows")
check(Ask.full("Bash", ["command": "ls", "dangerouslyDisableSandbox": true, "run_in_background": false]) == "ls\ndangerouslyDisableSandbox: yes", "so does leave to skip the sandbox")
check(Ask.full("Edit", ["file_path": "/a/b.txt", "old_string": "1", "new_string": "2\n3"]) == "Edit\n/a/b.txt\n- 1\n+ 2\n+ 3", "and what an edit changes")
check(Ask.plain("a\u{202E}b\u{1B}c") == "a⟨U+202E⟩b⟨U+1B⟩c", "hidden characters are spelled out")
func ask(_ tool: String, _ text: String = "ls") -> Ask? {
    var e = Event(json: ["hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": tool, "tool_input": ["command": text]], from: "claude")!
    e.ticket = "4321-9"
    return Ask(e, at: Date())
}
check(ask("Bash")?.pid == 4321 && ask("Bash")?.brief == true && ask("Bash", "a\nb")?.brief == false, "a notification only offers buttons when all of it fits")
check(ask("ExitPlanMode") == nil && ask("AskUserQuestion") == nil, "plans and questions are answered in the chat")
check(ask("Bash", String(repeating: "x", count: 30_000)) == nil, "and so is anything too long to read")
let rules = (on["hooks"] as! [String: Any])["PermissionRequest"] as! [[String: Any]], rule = (rules.last!["hooks"] as! [[String: Any]])[0]
check((rule["command"] as! String).hasSuffix(" ask") && rule["timeout"] as? Int == 1800, "only approvals wait")

let round = Status.demo
// A desktop turn can be in the SQLite WAL before a transcript exists.
do {
    let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: home) }
    let account = Account(id: "desktop", agent: .codex, name: "Codex", folder: home.path)
    func database(_ name: String) throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open(account.file(name).path, &db) == SQLITE_OK, let db else { throw FlightError("Temporary SQLite database") }
        return db
    }
    let state = try database("state_5.sqlite")
    defer { sqlite3_close(state) }
    let history = try database("thread_history_1.sqlite")
    defer { sqlite3_close(history) }
    check(sqlite3_exec(state, """
        CREATE TABLE threads(id, cwd, title, rollout_path, source, archived, updated_at);
        INSERT INTO threads VALUES('a','/tmp','Desktop test','','vscode',0,100);
        INSERT INTO threads VALUES('b','/tmp','Helper','','subagent',0,100);
        """,nil,nil,nil) == SQLITE_OK, "Codex thread fixtures")
    check(sqlite3_exec(history, """
        PRAGMA journal_mode=WAL;
        CREATE TABLE thread_turns(thread_id,status,started_at,completed_at,turn_id,rollout_ordinal);
        INSERT INTO thread_turns VALUES('a','completed',95,99,'first',0);
        INSERT INTO thread_turns VALUES('a','inProgress',100,NULL,'second',2);
        INSERT INTO thread_turns VALUES('b','inProgress',100,NULL,'helper',1);
        """,nil,nil,nil) == SQLITE_OK, "Codex turn fixtures")
    let index = CodexIndex(account, at: Date(timeIntervalSince1970: 101))
    var current = [Seen]()
    index.reconcile(&current)
    check(current.count == 1 && current.first?.phase == .working && current.first?.title == "Desktop test", "desktop-only turn is live, helpers are excluded")
    var board = Board()
    board.observe(Seen(id:"a",agent:.codex,account:"desktop",phase:.done,at:Date(timeIntervalSince1970:99),turn:"first"))
    if let turn = current.first { board.observe(turn) }
    check(board.sessions["a"]?.phase == .working, "new turn IDs bypass completion grace period")
    sqlite3_exec(history, "UPDATE thread_turns SET status='completed',completed_at=101 WHERE turn_id='second'", nil,nil,nil)
    CodexIndex(account, at: Date(timeIntervalSince1970: 102)).reconcile(&current)
    if let turn = current.first { board.observe(turn) }
    check(board.sessions["a"]?.phase == .done, "SQLite completion clears active desktop turn")
} catch { check(false, error.localizedDescription) }
// Desktop Codex records can arrive without hooks or the beginning of a turn.
check(Live.codexTail(Live.lines(call)).busy == true, "a tool call alone is live")
let reply = #"{"type":"response_item","payload":{"type":"function_call_output","output":"done"}}"#
check(Live.codexTail(Live.lines(reply)).busy == true, "tool output means the turn is still in progress")
check(Live.codexTail(Live.lines(ended + "\n" + call)).busy == true, "a newer call takes precedence over old completion")
let aborted = #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#
check(Live.codexTail(Live.lines(call + "\n" + aborted)).busy == false, "an aborted turn ends activity")
let limited = #"{"type":"event_msg","payload":{"type":"error","message":"You have hit your usage limit"}}"#
check(Live.codexTail(Live.lines(started + "\n" + limited)).failed, "Codex usage failures enable relay")
var shortTurn = Board()
shortTurn.observe(Seen(id: "short",agent: .codex,account: "codex",phase: .working,at: at(0)))
shortTurn.observe(Seen(id: "short",agent: .codex,account: "codex",phase: .done,at: at(1)))
check(shortTurn.sessions["short"]?.phase == .done, "a one-second Codex turn ends without another write")

// Git and Foundation can report different paths for the same temporary directory on macOS.
func sameFile(_ first: String, _ second: String) -> Bool {
    var a = stat(), b = stat()
    return stat(first, &a) == 0 && stat(second, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
}
let folder = fm.temporaryDirectory.appendingPathComponent("agentsabove test " + UUID().uuidString).resolvingSymlinksInPath()
do {
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    let logs = folder.appendingPathComponent("sessions/2026/11/01")
    try fm.createDirectory(at: logs, withIntermediateDirectories: true)
    check(Logs.recent(folder, 12).isEmpty, "no sessions on first scan")
    let url = logs.appendingPathComponent("rollout.jsonl")
    let huge = String(repeating: "x", count: 340_000)
    let meta = #"{"type":"session_meta","payload":{"id":"desktop","cwd":"/app","instructions":"\#(huge)"}}"#
    let giant = #"{"type":"response_item","payload":{"type":"function_call_output","output":"\#(huge)"}}"#
    try [meta,started,call,giant].joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    check(Logs.recent(folder, 12).contains { sameFile($0.0.path, url.path) }, "a rescan finds a new log without a file event")
    check(Logs.about(url,.codex).id == "desktop", "large desktop metadata still identifies the thread")
    check(Logs.codexState(url).activity == "Running npm test", "large output cannot hide active command")
    let root = folder.appendingPathComponent("example repo")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let repo = Repository(folder: root.path)
    _ = try repo.git(["init","-q"])
    _ = try repo.git(["config","user.name","Test"])
    _ = try repo.git(["config","user.email","test@example.invalid"])
    let path = root.appendingPathComponent("file with spaces")
    try "before\n".write(to: path, atomically: true, encoding: .utf8)
    _ = try repo.git(["add","."])
    _ = try repo.git(["commit","-qm","initial"])
    let hash = try repo.head()
    let tree = try repo.create("codex", group: "test", base: hash, parent: folder.appendingPathComponent("trees"))
    let other = Repository(folder: tree.path)
    check(try repo.trees().contains { sameFile($0, tree.path) }, "creates an isolated checkout")
    try "after\n".write(toFile: tree.path + "/file with spaces", atomically: true, encoding: .utf8)
    try "new\n".write(toFile: tree.path + "/-new", atomically: true, encoding: .utf8)
    let delta = try other.changes()
    check(delta.files.count == 2 && delta.patch.contains("+after"), "diff includes tracked changes and lists new files")
    check(try other.changes(file: "-new").patch.contains("+new"), "previews untracked files safely")
    check(try repo.changes().files.isEmpty, "original remains untouched")
    check((try? repo.merge(tree)) == nil, "refuses to merge dirty worktrees")
    _ = try other.git(["add","."])
    _ = try other.git(["commit","-qm","finished"])
    try repo.merge(tree)
    check(try repo.head() == other.head(), "clean fast-forward merge")
} catch { check(false, "Workspace integration: \(error)") }

let options = [Account.main(.claude),Account.main(.codex)]
let limits = [Usage(account: "claude",agent: .claude,name: "A",limits: [Limit(name: "Session",used: 75,resets: at(900))]),
              Usage(account: "codex",agent: .codex,name: "B",limits: [Limit(name: "Session",used: 20,resets: at(14400))])]
check(Route.quick.pick(options, usage: limits, preferences: [:], now: at(0))?.id == "claude", "quick fixes use a soon-resetting account")
check(Route.capacity.pick(options, usage: limits, preferences: [:], now: at(0))?.id == "codex", "capacity routing preserves the old default")
check(Route.build.pick(options, usage: limits, preferences: ["Implementation":"claude"], now: at(0))?.id == "claude", "project preference wins")
check(!Policy(restricted: true).permits("codex"), "empty restricted project fails closed")
check(Probe(Live.lines(Array(repeating: call,count: 5).joined(separator: "\n"))).warning != nil, "repeated commands trigger a warning")
check(Probe(Live.lines(call)).warning == nil, "one command is not a loop")
let eventStory = Live.story(Live.lines(#"{"payload":{"type":"user_message","message":"Fix the tests"}}"#), .codex)
check(eventStory.asked == ["Fix the tests"], "event-only Codex threads retain their original objective")
check(Probe(Live.lines((Array(repeating: call,count: 5) + [started,call]).joined(separator: "\n"))).warning == nil, "previous turns cannot trigger repeat warnings")
let saved = FlightBook(queue: [Pending(folder: "/tmp", account: "codex", task: "test", date: Date())])
check((try? JSONDecoder().decode(FlightBook.self, from: JSONEncoder().encode(saved)))?.queue.first?.task == "test", "queue persists")
check(Status.load(URL(fileURLWithPath: "/nope")) == nil && !round.encoded().isEmpty, "status encodes")
print(failures == 0 ? "All good" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
