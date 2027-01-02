#!/bin/bash
# Runs the built app for real: an agent asks for approval, and AgentsAbove has to notice.
set -euo pipefail
sw_vers -productVersion
cd "$(dirname "$0")/.."
# It makes stand-in tools and sign-ins in the home folder, so never on a real person's Mac.
[ -n "${CI:-}" ] || { echo "This only runs on GitHub."; exit 1; }
mkdir -p ~/.claude build/pictures
# A stand-in Grok Build, which greets you, answers, and leaves its helper running.
mkdir -p ~/.grok ~/fake
echo '{"https://auth.x.ai::1":{"key":"k","expires_at":"2025-01-01T00:00:00Z","email":"a@b.c"}}' > ~/.grok/auth.json
cat > ~/fake/grok <<'S'
#!/bin/sh
echo "welcome"
[ "$*" = "usage --json" ] || { echo "$PWD|$*" >> ~/fake/started; exit 1; }
sleep 300 & # the background service a real Grok leaves running
cat <<'J'
{
  "status": "ok",
  "plan": "Premium",
  "period": "weekly",
  "usedPercent": 37,
  "resetsAt": "2099-01-02T00:17:00Z",
  "partialFailure": null
}
J
S
chmod +x ~/fake/grok
# And a Claude Code whose sign-in has run out. AgentsAbove has to ask it to renew.
echo '{"claudeAiOauth":{"accessToken":"old","expiresAt":1000}}' > ~/.claude/.credentials.json
printf '#!/bin/sh\necho "$PERCH_QUIET $*" > ~/fake/asked\n' > ~/fake/claude
chmod +x ~/fake/claude
echo 'export PATH="$HOME/fake:$PATH"' >> ~/.zshrc
# A chat that was open before AgentsAbove, in a project, and that no hook ever mentions.
mkdir -p ~/site/.git ~/.claude/sessions ~/.claude/projects/-Users-x-site
echo 'ref: refs/heads/main' > ~/site/.git/HEAD
printf '[remote "origin"]\n\turl = git@github.com:me/site.git\n' > ~/site/.git/config
sleep 300 & old=$!
echo '{"type":"user","cwd":"'$HOME'/site","message":{"role":"user","content":"Paint the door"}}
{"type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/a/door.css"}}]}}' > ~/.claude/projects/-Users-x-site/quiet-1.jsonl
quiet() { echo '{"pid":'$old',"sessionId":"quiet-1","cwd":"'$HOME'/site","startedAt":'$(date +%s)'000,"status":"'$1'","statusUpdatedAt":'$(date +%s)'000}' > ~/.claude/sessions/$old.json; }
quiet busy
open build/AgentsAbove.app
for _ in $(seq 20); do [ -f ~/.perch/pid ] && break; sleep 1; done
sleep 3
say() { echo "$1" | ~/.perch/hook.sh claude; }
say '{"hook_event_name":"UserPromptSubmit","session_id":"smoke-1","cwd":"/tmp","prompt":"Say hello"}'
sleep 1
say '{"hook_event_name":"PermissionRequest","session_id":"smoke-1","cwd":"/tmp","tool_name":"Bash","tool_input":{"command":"echo hello"}}'
sleep 3
cat ~/.perch/status.json; echo
grep -q '"activity":"Editing door.css"' ~/.perch/status.json && echo "Clicked: saw a chat no hook mentioned" || { echo "FAIL before ""Clicked: saw a chat no hook mentioned"; exit 1; }
grep -q '"project":"github.com/me/site"' ~/.perch/status.json || grep -q 'github.com\\/me\\/site' ~/.perch/status.json && echo "Clicked: knows its project" || { echo "FAIL before ""Clicked: knows its project"; exit 1; }
grep -q '"phase":"approval"' ~/.perch/status.json
grep -q '"title":"Say hello"' ~/.perch/status.json
[ -z "$(ls ~/.perch/events)" ]
ps -o rss=,%cpu=,time= -p "$(cat ~/.perch/pid)" | awk '{print "Memory " int($1/1024) " MB, CPU " $2 "%, total " $3}'
screencapture -x build/pictures/real.png || true
echo "Widget: $(pluginkit -m -i com.connorfurby.perch.widget -v || true)"
for _ in $(seq 20); do grep -q '"used":37' ~/.perch/status.json && break; sleep 1; done
grep -q '"used":37' ~/.perch/status.json && echo "Clicked: Grok answered for itself" || { echo "FAIL before ""Clicked: Grok answered for itself"; exit 1; }
[ "$(cat ~/fake/asked)" = "1 -p /usage --no-session-persistence" ] && echo "Clicked: Claude was asked to renew" || { echo "FAIL before ""Clicked: Claude was asked to renew"; exit 1; }
grep -q "Signed out" ~/.perch/status.json
# Press the real buttons: Connect has to reach Claude Code's settings, then open settings.
cat > build/click.swift <<'S'
import CoreGraphics
import Foundation
// The panel hangs under the menu bar icon, which isn't in the same place on every Mac. The
// numbers are for a panel whose right edge is at 955.
let all = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
let panel = all.filter { $0["kCGWindowOwnerName"] as? String == "AgentsAbove" }.compactMap { $0["kCGWindowBounds"] as? [String: Double] }.first { $0["Width"] == 368 }
guard let panel else { print("The panel isn't open"); exit(1) }
let p = CGPoint(x: Double(CommandLine.arguments[1])! + panel["X"]! + 368 - 955, y: Double(CommandLine.arguments[2])!)
for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(120_000)
}
S
cat > build/type.swift <<'S'
import CoreGraphics
import Foundation
if CommandLine.arguments[1] == "--send-relay" {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down)!
        e.flags = .maskCommand
        e.post(tap: .cghidEventTap); usleep(50_000)
    }
    exit(0)
}
for c in CommandLine.arguments[1].utf16 {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: c == 10 ? 36 : 0, keyDown: down)!
        if c != 10 { var u = c; e.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u) }
        e.post(tap: .cghidEventTap); usleep(25_000)
    }
}
S
swiftc build/click.swift -o build/click & swiftc build/type.swift -o build/type; wait $!
build/click 893 217; sleep 1
screencapture -x build/pictures/connected.png
grep -q '/.perch/hook.sh claude claude' ~/.claude/settings.json && echo "Clicked: Connect works" || { echo "FAIL before ""Clicked: Connect works"; exit 1; }
for spot in "729 97 usage" "813 97 projects" "897 97 today"; do set -- $spot; build/click $1 $2; sleep 1; screencapture -x build/pictures/real-$3.png; done
build/click 923 55; sleep 1
screencapture -x build/pictures/clicked.png
# The widget runs locked down. A tiny app with the same limits must read AgentsAbove's file and
# nothing else, or the widget would be blank.
box=build/Box.app/Contents
mkdir -p $box/MacOS build/box
cat > build/box/main.swift <<'S'
import Foundation
let other = try? Data(contentsOf: Paths.home.appendingPathComponent(".claude/agentsabove-secret"))
print("Locked-down read: \(Status.load()?.needsYou.first?.heading ?? "nothing"), other files: \(other == nil ? "blocked" : "OPEN")")
S
echo hidden > ~/.claude/agentsabove-secret
swiftc -swift-version 5 Core/Models.swift build/box/main.swift -o $box/MacOS/Box
sed 's/AgentsAboveWidget/Box/; s/com.connorfurby.perch.widget/com.connorfurby.perch.box/; s/XPC!/APPL/' build/AgentsAbove.app/Contents/PlugIns/AgentsAboveWidget.appex/Contents/Info.plist > $box/Info.plist
codesign --force --sign - --entitlements Widget/Widget.entitlements build/Box.app
got=$($box/MacOS/Box); echo "$got"
rm ~/.claude/agentsabove-secret
[ "$got" = "Locked-down read: Say hello, other files: blocked" ]
du -sh build/AgentsAbove.app
quiet idle; sleep 5
grep -o '"id":"quiet-1"[^}]*"phase":"done"' ~/.perch/status.json >/dev/null && echo "Clicked: and saw it finish" || { echo "FAIL before ""Clicked: and saw it finish"; exit 1; }
build/click 923 55; sleep 1; build/click 877 55; sleep 1; screencapture -x build/pictures/real-plus.png
build/type "Say \"hi\" \$HOME"; sleep 1; screencapture -x build/pictures/real-compose.png
build/type $'\n'
for _ in $(seq 15); do [ -f ~/fake/started ] && break; sleep 1; done
grep -qF '|Say "hi" $HOME' ~/fake/started && echo "Clicked: a typed task reached an agent" || { echo "FAIL before ""Clicked: a typed task reached an agent"; exit 1; }
osascript -e 'quit app "Terminal"' || pkill Terminal || true
quiet busy; sleep 5
screencapture -x build/pictures/real-strip.png
echo '{"hook_event_name":"StopFailure","session_id":"quiet-1","error":"rate_limit"}' | ~/.perch/hook.sh claude; sleep 1
open build/AgentsAbove.app; sleep 2; screencapture -x build/pictures/real-full.png
# Before handing it over, a real request: the Approve button has to answer the waiting hook.
echo '{"hook_event_name":"PermissionRequest","session_id":"smoke-1","cwd":"/tmp","tool_name":"Bash","tool_input":{"command":"echo one\necho two","description":"Count"}}' | ~/.perch/hook.sh claude claude ask > build/answer.txt & hook=$!
sleep 2; screencapture -x build/pictures/real-ask.png
build/click 690 382
for _ in $(seq 6); do kill -0 $hook 2>/dev/null || break; sleep 0.5; done
grep -q '"behavior":"allow"' build/answer.txt && echo "Clicked: Approve answers the agent" || { echo "FAIL Approve"; exit 1; }
# Answered in the chat instead: the step finishing has to take the buttons away.
echo '{"hook_event_name":"PermissionRequest","session_id":"smoke-1","cwd":"/tmp","tool_name":"Bash","tool_input":{"command":"echo three"}}' | ~/.perch/hook.sh claude claude ask > build/answer.txt & hook=$!
sleep 2; kill -0 $hook
say '{"hook_event_name":"PostToolUse","session_id":"smoke-1","cwd":"/tmp","tool_name":"Bash"}'; sleep 2
! kill -0 $hook 2>/dev/null && [ ! -s build/answer.txt ] && echo "Clicked: answering in the chat clears the buttons" || { echo "FAIL stale"; exit 1; }
build/click 709 348
sleep 2
! grep -q "Carry on" ~/fake/started || { echo "Unexpected automatic handoff"; exit 1; }
screencapture -x build/pictures/real-relay.png
build/type --send-relay
for _ in $(seq 10); do grep -q "Carry on" ~/fake/started && break; sleep 1; done
grep -q "$HOME/site|Carry on" ~/fake/started && grep -q "Paint the door" ~/fake/started && echo "Clicked: Continue hands the chat over" || { echo "FAIL before ""Clicked: Continue hands the chat over"; exit 1; }
# Create a Codex home AFTER launch. No hook, signin or process-name match.
mkdir -p ~/.codex/sessions/2026/04/01
log=~/.codex/sessions/2026/04/01/rollout-desktop.jsonl
cat > "$log" <<'JSON'
{"type":"session_meta","payload":{"id":"desktop-live","cwd":"/tmp"}}
{"type":"event_msg","payload":{"type":"user_message","message":"Check the build"}}
{"type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"npm test\"}"}}
JSON
open build/AgentsAbove.app
for _ in $(seq 20); do grep -q '"activity":"Running npm test"' ~/.perch/status.json && break; sleep 1; done
grep -q '"activity":"Running npm test"' ~/.perch/status.json
echo '{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"Desktop finished"}}' >> "$log"
for _ in $(seq 30); do grep -q '"detail":"Desktop finished"' ~/.perch/status.json && break; sleep 1; done
grep -q '"detail":"Desktop finished"' ~/.perch/status.json
# A desktop turn that never writes a JSONL file must also appear and finish.
sqlite3 ~/.codex/state_5.sqlite <<'SQL'
CREATE TABLE threads (id, cwd, title, rollout_path, source, archived, updated_at);
INSERT INTO threads VALUES ('db-only','/tmp','Database only','','vscode',0,unixepoch());
SQL
sqlite3 ~/.codex/thread_history_1.sqlite <<'SQL'
CREATE TABLE thread_turns(thread_id,status,started_at,completed_at,turn_id,rollout_ordinal);
INSERT INTO thread_turns VALUES('db-only','inProgress',unixepoch(),NULL,'new',1);
SQL
for _ in $(seq 10); do grep -q '"id":"db-only"[^}]*"phase":"working"' ~/.perch/status.json && break; sleep 1; done
grep -q '"id":"db-only"[^}]*"phase":"working"' ~/.perch/status.json
sqlite3 ~/.codex/thread_history_1.sqlite "UPDATE thread_turns SET status='completed',completed_at=unixepoch()"
for _ in $(seq 10); do grep -q '"id":"db-only"[^}]*"phase":"done"' ~/.perch/status.json && break; sleep 1; done
grep -q '"id":"db-only"[^}]*"phase":"done"' ~/.perch/status.json
kill "$(cat ~/.perch/pid)"
