# lockin Live Activity (macOS 27.3+)

The session shows as a real Live Activity: in the Dynamic Island on Macs that have one, in the menu bar on others.
Builds without the 27.3 SDK (or without `-D LOCKIN_LIVE_ACTIVITY`) leave it out, and lockin's own notch island
(`Island.swift`) stays as it is.

## Files
- `Shared/LockinActivity.swift`: `LockinAttributes` (+ `ContentState`), `AddFiveIntent`, `StopSessionIntent`.
  Compiled into **both** the app and the widget extension.
- `Widget/LockinWidget.swift`: the `@main` WidgetBundle, island layouts and the menu-bar view. Extension only.
- `../Sources/LiveActivity.swift`: `LiveIsland` (always compiled; a no-op unless flagged) and `LiveActivityBridge`,
  which follows `Engine.$block`, `$drifting` and `cfg.locked`, and starts, updates and ends the activity.

## Hooks in the app
- `Engine.start()`: `LiveIsland.start(self)`
- `AppDelegate.applicationWillTerminate`: `LiveIsland.stop()`
- `lockin://add?minutes=5`: new URL (the island's +5). The island's Stop opens `lockin://stop`, which is the same
  stop question as the notch: it never ends a session directly, and Locked mode still needs the hold.

## Build plan (build.sh, once `xcrun --show-sdk-version` >= 27.3)
1. App: compile `Sources/*.swift` + `LiveActivity/Shared/*.swift` with `-D LOCKIN_LIVE_ACTIVITY`.
   App Info.plist: `NSSupportsLiveActivities` = true, `LockinURLScheme` = `$SCHEME`.
2. Extension `lockin.app/Contents/PlugIns/LockinWidget.appex`:
   - compile `Shared/*.swift` + `Widget/*.swift` with `-parse-as-library -application-extension`, and link with
     `-e _NSExtensionMain` (the same way Xcode links a widget extension).
   - Info.plist: `CFBundleIdentifier` = `$BUNDLE_ID.widget`, `CFBundlePackageType` = `XPC!`,
     `NSExtension` → `NSExtensionPointIdentifier` = `com.apple.widgetkit-extension`, `LockinURLScheme` = `$SCHEME`,
     `LSMinimumSystemVersion` = 27.3.
   - Entitlements: `com.apple.security.app-sandbox` = true (widget extensions must be sandboxed).
3. Sign the extension first, then the app, with the Apple Development identity (free Personal Team):
   `codesign -s "Apple Development: …" --entitlements widget.entitlements -o runtime LockinWidget.appex`.
4. Universal/release builds (GitHub zip) skip the extension: Live Activities can't ship without a paid Developer ID.

## Open questions (check against the real 27.3 SDK)
- Does `ActivityConfiguration`'s first closure render the **menu-bar** presentation on Mac, or is there a separate
  Mac-only modifier for it? (Apple's sample names it "MenuBarExpandedContent".)
- Is `NSSupportsLiveActivities` the Mac key too, or is there a new one?
- Does a Personal Team (free) Apple Development signature load a widget extension, and does it expire after 7 days?
- Do `LiveActivityIntent`s run in the app process on Mac (so `perform()` could call Engine directly instead of
  opening a URL)?
- Can a plain swiftc-built `.appex` register with WidgetKit (`pluginkit -m -p com.apple.widgetkit-extension`), or does
  it need extra keys that only Xcode writes?
- Does `relevanceScore` decide which activity gets the island when Spotify or a timer is also live?
- `Text(timerInterval:)` and `ProgressView(timerInterval:)` inside compact regions: do they fit, and are they
  allowed on Mac?
