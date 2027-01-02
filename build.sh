#!/bin/bash
# Builds Perch.app into build/. Needs a Mac with Xcode or its Command Line Tools:
#   bash build.sh            build it
#   bash build.sh test       run the tests
#   bash build.sh install    build it, put it in Applications and open it
set -euo pipefail
cd "$(dirname "$0")"
out=build
app=$out/Perch.app
ext=$app/Contents/PlugIns/PerchWidget.appex
id=com.connorfurby.perch
version=${VERSION:-1.0}
min=14.0
mkdir -p "$out"

if [ "${1:-}" = test ]; then
  swiftc -swift-version 5 Core/Models.swift Core/Accounts.swift Core/Board.swift Core/Asks.swift Core/Cloud.swift Core/Live.swift Core/Projects.swift Core/Limits.swift Core/Hooks.swift Core/CodexIndex.swift Core/Logs.swift Core/Flight.swift Core/Repository.swift Tests/main.swift -o "$out/tests"
  exec "$out/tests"
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$ext/Contents/MacOS"

# One build for Apple silicon and one for Intel, joined into a single file. All four compile
# at the same time.
jobs=()
compile() { # name, then swiftc's arguments
  local name=$1 arch; shift
  for arch in arm64 x86_64; do
    swiftc -swift-version 5 -O -whole-module-optimization -target "$arch-apple-macos$min" "$@" -o "$out/$name-$arch" &
    jobs+=($!)
  done
}
compile Perch -module-name Perch Core/*.swift App/*.swift
compile PerchWidget -module-name PerchWidget -parse-as-library -application-extension \
  -Xlinker -e -Xlinker _NSExtensionMain Core/Models.swift Core/Look.swift Core/Logo.swift Core/WidgetBody.swift Widget/PerchWidget.swift
ok=1
for job in "${jobs[@]}"; do wait "$job" || ok=0; done
[ $ok = 1 ] || { echo "It didn't compile"; exit 1; }
for name in Perch PerchWidget; do
  lipo -create "$out/$name-arm64" "$out/$name-x86_64" -output "$out/$name"
  strip -x "$out/$name"
done
cp "$out/Perch" "$app/Contents/MacOS/"
cp "$out/PerchWidget" "$ext/Contents/MacOS/"
cp Phone/Perch.js "$app/Contents/Resources/"

"$out/Perch" --icon "$out/icon.png"
rm -rf "$out/Perch.iconset"; mkdir "$out/Perch.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$out/icon.png" --out "$out/Perch.iconset/icon_${s}x$s.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$out/icon.png" --out "$out/Perch.iconset/icon_${s}x$s@2x.png" >/dev/null
done
iconutil -c icns "$out/Perch.iconset" -o "$app/Contents/Resources/Perch.icns"

plist() { # file, name, id, type, then extra keys
  cat > "$1" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Perch</string>
<key>CFBundleDisplayName</key><string>Perch</string>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleIdentifier</key><string>$3</string>
<key>CFBundlePackageType</key><string>$4</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>${BUILD:-1}</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>LSMinimumSystemVersion</key><string>$min</string>
$5
</dict></plist>
P
  plutil -lint "$1" >/dev/null
}
plist "$app/Contents/Info.plist" Perch $id APPL "<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>Perch</string>
<key>NSAppleEventsUsageDescription</key><string>Perch uses this to bring forward the terminal tab your chat is in.</string>
$(for k in Desktop Documents Downloads; do echo "<key>NS${k}FolderUsageDescription</key><string>Perch looks here only to see which project a chat belongs to.</string>"; done)
<key>NSServices</key><array><dict>
<key>NSMenuItem</key><dict><key>default</key><string>New Perch Task</string></dict>
<key>NSMessage</key><string>newPerchTask</string><key>NSPortName</key><string>Perch</string>
<key>NSSendTypes</key><array><string>public.file-url</string></array></dict></array>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>$id</string><key>CFBundleURLSchemes</key><array><string>perch</string></array></dict></array>"
plist "$ext/Contents/Info.plist" PerchWidget $id.widget "XPC!" "<key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>"

# Default to local signing. Developer ID builds can optionally be notarized.
identity=${SIGN:--}
signing=(--force --sign "$identity")
if [ "$identity" != "-" ]; then signing+=(--options runtime --timestamp); fi
codesign "${signing[@]}" --entitlements Widget/Widget.entitlements "$ext"
codesign "${signing[@]}" "$app"
codesign --verify --deep --strict "$app"
if [ -n "${NOTARY_PROFILE:-}" ]; then
  [ "$identity" != "-" ] || { echo "Set SIGN to your Developer ID Application identity."; exit 1; }
  ditto -c -k --keepParent "$app" "$out/Notarize.zip"
  xcrun notarytool submit "$out/Notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute "$app"
fi
echo "Built $app"

if [ "${1:-}" = install ]; then
  pkill -x Perch || true
  rm -rf /Applications/Perch.app
  ditto "$app" /Applications/Perch.app
  open /Applications/Perch.app
fi
