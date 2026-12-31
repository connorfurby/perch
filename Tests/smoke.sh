#!/bin/bash
# Runs the built app for real: an agent asks for approval, and Perch has to notice.
set -euo pipefail
sw_vers -productVersion
cd "$(dirname "$0")/.."
mkdir -p ~/.claude build/pictures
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
