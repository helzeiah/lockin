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
# Live Activity (session in the Dynamic Island / menu bar): needs the macOS 27.3 SDK and Apple silicon.
# Local builds only: the GitHub release has no Developer ID, so it keeps lockin's own notch island.
# LIVE_ACTIVITY=0 leaves it out.
LIVE=0
SDKV="$(xcrun --show-sdk-version 2>/dev/null || echo 0)"
if [[ $RELEASE == 0 && "${LIVE_ACTIVITY:-1}" != 0 && "$(uname -m)" == arm64 ]] \
   && [[ "$(printf '%s\n27.3\n' "$SDKV" | sort -V | head -1)" == 27.3 ]]; then LIVE=1; fi
LIVE_ARGS=()
# The island's buttons are App Intents. macOS finds them through Metadata.appintents in each bundle; without it the
# buttons draw but taps do nothing. Xcode makes it with appintentsmetadataprocessor from the compiler's const values
# and the linker's dependency info, so we ask swiftc for both and run the same tool (intents_metadata below).
META="$(mktemp -d)"; trap 'rm -rf "$META"' EXIT
CONST_ARGS() {  # name: const values + linker dependency info for the metadata step
  echo -wmo -emit-const-values-path "$META/$1.swiftconstvalues" -Xfrontend -const-gather-protocols-file -Xfrontend "$META/protocols.json" \
       -Xlinker -dependency_info -Xlinker "$META/$1.dep"
}
if [[ $LIVE == 1 ]]; then
  echo '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","_AssistantIntentsProvider","_GenerativeFunctionExtractable","IntentValueQuery","Resolver"]' > "$META/protocols.json"
  LIVE_ARGS=(-module-name lockin -D LOCKIN_LIVE_ACTIVITY app/LiveActivity/Shared/*.swift
             -Xlinker -weak_framework -Xlinker ActivityKit $(CONST_ARGS app))
fi
intents_metadata() {  # name, binary, Resources dir, bundle id, sources...
  local name="$1" bin="$2" res="$3" id="$4"; shift 4
  local tool; tool="$(xcrun --find appintentsmetadataprocessor)"
  printf '%s\n' "$@" > "$META/$name.sources"; echo "$META/$name.swiftconstvalues" > "$META/$name.consts"; : > "$META/none"
  "$tool" --output "$res" --toolchain-dir "$(dirname "$(dirname "$(dirname "$tool")")")" --module-name lockin \
    --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
    --platform-family macOS --deployment-target 27.3 --target-triple arm64-apple-macos27.3 --bundle-identifier "$id" \
    --source-file-list "$META/$name.sources" --swift-const-vals-list "$META/$name.consts" --binary-file "$bin" \
    --metadata-file-list "$META/none" --static-metadata-file-list "$META/none" --dependency-file "$META/$name.dep" \
    --stringsdata-file "$META/$name.stringsdata" --deployment-aware-processing --no-app-shortcuts-localization --force >/dev/null 2>&1
  [[ -f "$res/Metadata.appintents/extract.actionsdata" ]] || { echo "App Intents metadata missing for $name: the island's buttons won't work" >&2; exit 1; }
}
compile "$APP/Contents/MacOS/lockin" -parse-as-library app/Sources/*.swift ${WEAK[@]+"${WEAK[@]}"} ${LIVE_ARGS[@]+"${LIVE_ARGS[@]}"}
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
<key>LockinURLScheme</key><string>$SCHEME</string>
$([[ $LIVE == 1 ]] && echo '<key>NSSupportsLiveActivities</key><true/>')
</dict></plist>
PL

# The Live Activity's widget extension. Linked like Xcode links app extensions (-e _NSExtensionMain), sandboxed,
# and built with the app's module name so both sides agree on LockinAttributes.
if [[ $LIVE == 1 ]]; then
  echo "compiling the Live Activity widget..."
  APPEX="$APP/Contents/PlugIns/lockinActivity.appex"
  mkdir -p "$APPEX/Contents/MacOS"
  swiftc -O -swift-version 5 -module-name lockin -target arm64-apple-macos27.3 -parse-as-library -application-extension \
    app/LiveActivity/Shared/*.swift app/LiveActivity/Widget/*.swift app/Sources/ThemeArt.swift -Xlinker -e -Xlinker _NSExtensionMain $(CONST_ARGS widget) \
    -o "$APPEX/Contents/MacOS/lockinActivity"
  intents_metadata widget "$APPEX/Contents/MacOS/lockinActivity" "$APPEX/Contents/Resources" "$BUNDLE_ID.activity" \
    "$ROOT"/app/LiveActivity/Shared/*.swift "$ROOT"/app/LiveActivity/Widget/*.swift "$ROOT"/app/Sources/ThemeArt.swift
  intents_metadata app "$APP/Contents/MacOS/lockin" "$APP/Contents/Resources" "$BUNDLE_ID" \
    "$ROOT"/app/Sources/*.swift "$ROOT"/app/LiveActivity/Shared/*.swift
  cat > "$APPEX/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID.activity</string>
<key>CFBundleExecutable</key><string>lockinActivity</string>
<key>CFBundleName</key><string>lockinActivity</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>27.3</string>
<key>LockinURLScheme</key><string>$SCHEME</string>
<key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict></plist>
PL
  cat > "$ROOT/app/LiveActivity/.widget.entitlements" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PL
fi

# Sign. A stable identity keeps macOS's Calendar/Automation permissions across rebuilds; ad-hoc signatures change
# every build, so macOS asks again each time. The README shows how to make a free local signing certificate.
SIGN_ID="${SIGN_ID:-lockin Local Signing}"
if ! security find-certificate -c "$SIGN_ID" >/dev/null 2>&1 && security find-certificate -c "Focus Local Signing" >/dev/null 2>&1; then
  SIGN_ID="Focus Local Signing"   # certificate made back when the app was called Focus
fi
if [[ $RELEASE == 0 ]] && security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then SIGN="$SIGN_ID"; else SIGN="-"; fi
codesign --force -s "$SIGN" -i "$BUNDLE_ID.calevents" "$APP/Contents/Resources/calevents"
[[ $LIVE == 1 ]] && codesign --force -s "$SIGN" --entitlements "$ROOT/app/LiveActivity/.widget.entitlements" "$APPEX"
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
