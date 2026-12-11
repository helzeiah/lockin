#!/bin/bash
# Builds lockin.app.
#   ./app/build.sh             build for this Mac, install to ~/Applications, (re)start it
#   ./app/build.sh --release   universal (Apple silicon + Intel) build in dist/, zipped for a GitHub release
#   ./app/build.sh --dev       "lockin dev": its own bundle id, URL scheme (lockin-dev://) and data folder
#                              (~/Library/Application Support/lockin-dev), so testing never touches your real stats
# Optional: BUNDLE_ID=com.you.lockin, SIGN_ID="name of a code-signing certificate in your keychain".
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

RELEASE=0; DEV=0
[[ "${1:-}" == "--release" ]] && RELEASE=1
[[ "${1:-}" == "--dev" ]] && DEV=1
NAME="lockin"; SCHEME="lockin"; DATA_KEY=""
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-1.0.0}"
if [[ $RELEASE == 1 ]]; then
  BUNDLE_ID="${BUNDLE_ID:-io.github.helzeiah.lockin}"
  APP="$ROOT/dist/lockin.app"; ARCHS=(arm64 x86_64)
else
  BUNDLE_ID="${BUNDLE_ID:-com.$(whoami | tr -cd 'a-zA-Z0-9-').lockin}"
  APP="$HOME/Applications/lockin.app"; ARCHS=("$(uname -m)")
fi
if [[ $DEV == 1 ]]; then
  BUNDLE_ID="$BUNDLE_ID.dev"; NAME="lockin dev"; SCHEME="lockin-dev"
  APP="$HOME/Applications/lockin dev.app"
  DATA_KEY="<key>LockinDataFolder</key><string>lockin-dev</string>"
fi
MIN_OS=14.0
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Compile each architecture, then merge them into one binary.
compile() {  # output, swiftc args...
  local out="$1"; shift
  local parts=()
  for a in "${ARCHS[@]}"; do
    swiftc -O -swift-version 5 -target "$a-apple-macos$MIN_OS" "$@" -o "$out.$a"
    parts+=("$out.$a")
  done
  lipo -create "${parts[@]}" -output "$out"
  rm -f "${parts[@]}"
}
echo "compiling lockin (${ARCHS[*]})..."
# Apple Intelligence (FoundationModels, macOS 26+) is linked weakly, so the app still opens on older macOS.
WEAK=()
[[ -d "$(xcrun --show-sdk-path)/System/Library/Frameworks/FoundationModels.framework" ]] && WEAK=(-Xlinker -weak_framework -Xlinker FoundationModels)
compile "$APP/Contents/MacOS/lockin" -parse-as-library app/Sources/*.swift ${WEAK[@]+"${WEAK[@]}"}
compile "$APP/Contents/Resources/calevents" app/Helper/calevents.swift
cp app/Helper/coach.py app/Helper/ai.py config.example.json "$APP/Contents/Resources/"
[[ -f app/AppIcon.icns ]] && cp app/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
$DATA_KEY
<key>CFBundleExecutable</key><string>lockin</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>$MIN_OS</string>
<key>LSUIElement</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>NSHumanReadableCopyright</key><string>MIT License. github.com/helzeiah/lockin</string>
<key>NSSupportsAutomaticTermination</key><false/>
<key>NSSupportsSuddenTermination</key><false/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>lockin</string><key>CFBundleURLSchemes</key><array><string>$SCHEME</string></array></dict></array>
<key>NSAppleEventsUsageDescription</key><string>lockin checks which tab is open in your browser and terminal so it can tell when you drift.</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>lockin shows your events on your plan and offers to lock in when one starts. It never changes your calendar.</string>
<key>NSCalendarsUsageDescription</key><string>lockin shows your events on your plan and offers to lock in when one starts. It never changes your calendar.</string>
</dict></plist>
PL

# Sign. A stable identity keeps macOS's Calendar/Automation permissions across rebuilds; ad-hoc signatures change
# every build, so macOS asks again each time. The README shows how to make a free local signing certificate.
SIGN_ID="${SIGN_ID:-lockin Local Signing}"
if ! security find-certificate -c "$SIGN_ID" >/dev/null 2>&1 && security find-certificate -c "Focus Local Signing" >/dev/null 2>&1; then
  SIGN_ID="Focus Local Signing"   # certificate made back when the app was called Focus
fi
if [[ $RELEASE == 0 ]] && security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then SIGN="$SIGN_ID"; else SIGN="-"; fi
codesign --force -s "$SIGN" -i "$BUNDLE_ID.calevents" "$APP/Contents/Resources/calevents"
codesign --force -s "$SIGN" "$APP"

if [[ $RELEASE == 1 ]]; then
  (cd dist && rm -f lockin.zip lockin.zip.sha256 && ditto -c -k --keepParent lockin.app lockin.zip && shasum -a 256 lockin.zip > lockin.zip.sha256)
  echo "built dist/lockin.app, dist/lockin.zip and its checksum (v$VERSION)"
  exit 0
fi

# Quit the running copy, and the old Focus.app from before the rename (matched by path, never by name alone).
pkill -f "^$APP/Contents/MacOS/lockin" 2>/dev/null || true
[[ $DEV == 1 ]] || pkill -f "^$HOME/Applications/Focus.app/Contents/MacOS/Focus" 2>/dev/null || true
sleep 0.5
open -g "$APP"
echo "built and started $APP (v$VERSION)"
