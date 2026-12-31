#!/bin/bash
# Takes pictures of the panel and widgets with made-up chats, into build/pictures.
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/Perch.app/Contents/MacOS/Perch
mkdir -p build/pictures
"$app" --pictures build/pictures
for look in main main-dark settings settings-dark; do
  "$app" --stage $look & pid=$!
  sleep 4
  kill -0 $pid
  screencapture -x "build/pictures/$look.png"
  kill $pid; wait $pid 2>/dev/null || true
done
ls build/pictures
