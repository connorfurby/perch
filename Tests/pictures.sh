#!/bin/bash
# Takes pictures of the panel and widgets with made-up chats, into build/pictures.
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/AgentsAbove.app/Contents/MacOS/AgentsAbove
mkdir -p build/pictures
"$app" --pictures build/pictures
for look in main main-dark mission mission-dark island usage usage-dark projects projects-dark today today-dark compose strip strip-dark settings settings-dark; do
  "$app" --stage $look & pid=$!
  sleep 2.5
  kill -0 $pid
  screencapture -x "build/pictures/$look.png"
  kill $pid; wait $pid 2>/dev/null || true
done
ls build/pictures
