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
let home = FileManager.default.temporaryDirectory.appendingPathComponent("perch-test-\(getpid())")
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
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("perch hook \(getpid())")
try! FileManager.default.createDirectory(at: dir.appendingPathComponent("events"), withIntermediateDirectories: true)
try! Hooks.script.write(to: dir.appendingPathComponent("hook.sh"), atomically: true, encoding: .utf8)
func hook() -> (String, Int32) {
    let p = Process(), i = Pipe(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [dir.appendingPathComponent("hook.sh").path, "claude", "claude-2"]
    p.standardInput = i; p.standardOutput = o
    try! p.run()
    i.fileHandleForWriting.write(Data(#"{"hook_event_name":"Stop","session_id":"h","last_assistant_message":"a\nb"}"#.utf8)); try! i.fileHandleForWriting.close()
    let out = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return (out, p.terminationStatus)
}
func notes() -> [URL] { try! FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("events"), includingPropertiesForKeys: nil) }
var r = hook(); check(r.0 == "" && r.1 == 0 && notes().isEmpty, "with Perch closed the hook does nothing")
try! "\(getpid())\n".write(to: dir.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
r = hook(); check(r.0 == "" && r.1 == 0 && notes().count == 1, "with Perch open it leaves one note and prints nothing")
let note = notes().first.flatMap { Event(file: try! Data(contentsOf: $0), from: $0.pathExtension) }
check(note?.session == "h" && note?.account == "claude-2", "which the app can read, account and all")
try? FileManager.default.removeItem(at: dir)

let round = Status.demo
check(Status.load(URL(fileURLWithPath: "/nope")) == nil && !round.encoded().isEmpty, "status encodes")
print(failures == 0 ? "All good" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
