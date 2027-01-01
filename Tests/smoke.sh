#!/bin/bash
# Runs the built app for real: an agent asks for approval, and Perch has to notice.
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
[ "$*" = "usage --json" ] || exit 1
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
# And a Claude Code whose sign-in has run out. Perch has to ask it to renew.
echo '{"claudeAiOauth":{"accessToken":"old","expiresAt":1000}}' > ~/.claude/.credentials.json
printf '#!/bin/sh\necho "$PERCH_QUIET $*" > ~/fake/asked\n' > ~/fake/claude
chmod +x ~/fake/claude
echo 'export PATH="$HOME/fake:$PATH"' >> ~/.zshrc
open build/Perch.app
for _ in $(seq 20); do [ -f ~/.perch/pid ] && break; sleep 1; done
sleep 3
say() { echo "$1" | ~/.perch/hook.sh claude; }
say '{"hook_event_name":"UserPromptSubmit","session_id":"smoke-1","cwd":"/tmp","prompt":"Say hello"}'
sleep 1
say '{"hook_event_name":"PermissionRequest","session_id":"smoke-1","cwd":"/tmp","tool_name":"Bash","tool_input":{"command":"echo hello"}}'
sleep 3
cat ~/.perch/status.json; echo
grep -q '"phase":"approval"' ~/.perch/status.json
grep -q '"title":"Say hello"' ~/.perch/status.json
[ -z "$(ls ~/.perch/events)" ]
ps -o rss=,%cpu=,time= -p "$(cat ~/.perch/pid)" | awk '{print "Memory " int($1/1024) " MB, CPU " $2 "%, total " $3}'
screencapture -x build/pictures/real.png || true
echo "Widget: $(pluginkit -m -i com.connorfurby.perch.widget -v || true)"
for _ in $(seq 20); do grep -q '"used":37' ~/.perch/status.json && break; sleep 1; done
grep -q '"used":37' ~/.perch/status.json && echo "Clicked: Grok answered for itself"
[ "$(cat ~/fake/asked)" = "1 -p /usage --no-session-persistence" ] && echo "Clicked: Claude was asked to renew"
grep -q "Signed out" ~/.perch/status.json
screencapture -x build/pictures/signedout.png
# Press the real buttons: Connect has to reach Claude Code's settings, then open settings.
cat > build/click.swift <<'S'
import CoreGraphics
import Foundation
let p = CGPoint(x: Double(CommandLine.arguments[1])!, y: Double(CommandLine.arguments[2])!)
for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(120_000)
}
S
swiftc build/click.swift -o build/click
build/click 893 173; sleep 1
screencapture -x build/pictures/connected.png
grep -q '/.perch/hook.sh claude claude' ~/.claude/settings.json && echo "Clicked: Connect works"
build/click 923 55; sleep 1
screencapture -x build/pictures/clicked.png
# The widget runs locked down. A tiny app with the same limits must read Perch's file and
# nothing else, or the widget would be blank.
box=build/Box.app/Contents
mkdir -p $box/MacOS build/box
cat > build/box/main.swift <<'S'
import Foundation
let other = try? Data(contentsOf: Paths.home.appendingPathComponent(".claude/perch-secret"))
print("Locked-down read: \(Status.load()?.needsYou.first?.heading ?? "nothing"), other files: \(other == nil ? "blocked" : "OPEN")")
S
echo hidden > ~/.claude/perch-secret
swiftc -swift-version 5 Core/Models.swift build/box/main.swift -o $box/MacOS/Box
sed 's/PerchWidget/Box/; s/com.connorfurby.perch.widget/com.connorfurby.perch.box/; s/XPC!/APPL/' build/Perch.app/Contents/PlugIns/PerchWidget.appex/Contents/Info.plist > $box/Info.plist
codesign --force --sign - --entitlements Widget/Widget.entitlements build/Box.app
got=$($box/MacOS/Box); echo "$got"
rm ~/.claude/perch-secret
[ "$got" = "Locked-down read: Say hello, other files: blocked" ]
du -sh build/Perch.app
kill "$(cat ~/.perch/pid)"
