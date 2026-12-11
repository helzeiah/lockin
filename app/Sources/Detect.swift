import AppKit
import Foundation

// What are you doing right now? Front app, browser tab, Claude session folder, idle time.
struct FrontContext {
    var app = ""
    var url = ""
    var title = ""
    var project: String? = nil
}

enum Detect {
    static let browsers: [String: String] = ["Dia": "chromium", "Google Chrome": "chromium", "Arc": "chromium",
                                             "Brave Browser": "chromium", "Microsoft Edge": "chromium", "Vivaldi": "chromium",
                                             "Opera": "chromium", "Chromium": "chromium", "Safari": "safari"]
    static let terminals: Set<String> = ["iTerm2", "Terminal"]
    /// macOS's own UI (login, Dock, Spotlight, password prompts…). Never covered, whatever the lists say.
    static let systemApps: Set<String> = ["loginwindow", "Dock", "SystemUIServer", "Control Center", "Notification Center",
                                          "Spotlight", "WindowManager", "ScreenSaverEngine", "SecurityAgent", "CoreServicesUIAgent",
                                          "UserNotificationCenter", "universalAccessAuthWarn"]

    static func frontApp() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }

    @discardableResult
    static func osa(_ src: String) -> String? {
        scriptLock.lock(); defer { scriptLock.unlock() }
        var err: NSDictionary?
        guard let s = NSAppleScript(source: src) else { return nil }   // one-off scripts (tab switching): not kept
        let r = s.executeAndReturnError(&err)
        return err == nil ? r.stringValue : nil
    }

    /// The same few scripts run every couple of seconds (reading the front tab), so they're compiled once and kept.
    /// NSAppleScript isn't thread-safe; runs are serialized on scriptLock.
    private static let scriptLock = NSLock()
    nonisolated(unsafe) private static var scripts: [String: NSAppleScript] = [:]
    private static func compiled(_ src: String) -> NSAppleScript? {
        if let s = scripts[src] { return s }
        guard let s = NSAppleScript(source: src) else { return nil }
        var err: NSDictionary?
        guard s.compileAndReturnError(&err) else { return s }
        if scripts.count > 24 { scripts.removeAll() }
        scripts[src] = s
        return s
    }

    /// Apps whose AppleScript access was turned off in System Settings (error -1743), so the menu can say so.
    private static let lock = NSLock()
    private static var _denied = Set<String>()
    static var denied: Set<String> { lock.lock(); defer { lock.unlock() }; return _denied }
    private static func note(_ app: String, denied d: Bool) {
        lock.lock(); defer { lock.unlock() }
        if d { _denied.insert(app) } else { _denied.remove(app) }
    }
    /// Like osa(), for a script that runs every couple of seconds: compiled once and kept.
    private static func osaKept(_ src: String) -> String? {
        scriptLock.lock(); defer { scriptLock.unlock() }
        var err: NSDictionary?
        guard let s = compiled(src) else { return nil }
        let r = s.executeAndReturnError(&err)
        return err == nil ? r.stringValue : nil
    }

    /// Like osa(), but remembers whether macOS refused access to `app`.
    static func osa(_ src: String, app: String) -> String? {
        scriptLock.lock(); defer { scriptLock.unlock() }
        var err: NSDictionary?
        guard let s = compiled(src) else { return nil }
        let r = s.executeAndReturnError(&err)
        note(app, denied: (err?[NSAppleScript.errorNumber] as? Int) == -1743)
        return err == nil ? r.stringValue : nil
    }

    static func browserTab(_ app: String) -> (String, String) {
        let src = browsers[app] == "safari"
            ? "tell application \"Safari\" to return (URL of current tab of front window) & \"\\n\" & (name of current tab of front window)"
            : "tell application \"\(escape(app))\" to return (URL of active tab of front window) & \"\\n\" & (title of active tab of front window)"
        guard let out = osa(src, app: app) else { return ("", "") }
        let parts = out.split(separator: "\n", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    static func sh(_ cmd: String) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", cmd]
        let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
        try? p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The last folder found, by tty. Sessions check every 2 seconds, and the ps/lsof pipeline is five processes, so a
    /// tab's answer is kept a few seconds; switching tabs or windows changes the tty, which asks again right away.
    private static let projectLock = NSLock()
    private static var lastProject: (tty: String, at: Date, folder: String?)?
    static let projectCacheSeconds = 8.0

    // Folder of the Claude Code session in iTerm's front tab (tty -> claude process -> cwd).
    static func claudeProject(_ app: String) -> String? {
        guard app == "iTerm2", let tty = osaKept("tell application \"iTerm2\" to return tty of current session of current window") else { return nil }
        projectLock.lock(); let hit = lastProject; projectLock.unlock()
        if let hit, hit.tty == tty, Date().timeIntervalSince(hit.at) < projectCacheSeconds { return hit.folder }
        let t = tty.replacingOccurrences(of: "/dev/", with: "")
        let out = sh("ps -t \(t) -o pid=,comm= | awk '$2 ~ /claude/ {print $1; exit}' | xargs -I{} lsof -a -p {} -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'")
        let folder = out.isEmpty ? nil : out
        projectLock.lock(); lastProject = (tty, Date(), folder); projectLock.unlock()
        return folder
    }

    /// The front app, its open tab (browsers) and, with `terminals`, the folder of a Claude Code session in it.
    static func context(terminals withTerminals: Bool = true) -> FrontContext {
        var c = FrontContext(app: frontApp())
        if browsers[c.app] != nil { (c.url, c.title) = browserTab(c.app) }
        else if withTerminals, terminals.contains(c.app) { c.project = claudeProject(c.app) }
        return c
    }

    // MARK: getting you back to work

    /// Brings an app to the front, launching it if it isn't running. NSRunningApplication.activate() from a background
    /// app is ignored since macOS 14 (cooperative activation), which left "Back to work" doing nothing; opening the app
    /// through NSWorkspace always works.
    @discardableResult static func focus(_ app: String) -> Bool {
        let running = NSWorkspace.shared.runningApplications.first { $0.localizedName == app && $0.activationPolicy == .regular }
        guard let url = running?.bundleURL ?? InstalledApps.url(for: app) else { return false }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        return true
    }

    /// Hides an app (it keeps running). Some apps ignore a hide request from another app, so if it's still the front
    /// app a moment later it's asked again through System Events.
    static func hide(_ app: String) {
        guard let r = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == app && $0.activationPolicy == .regular }) else { return }
        if !r.hide() || NSWorkspace.shared.frontmostApplication?.processIdentifier == r.processIdentifier {
            DispatchQueue.global(qos: .userInitiated).async {
                osa("tell application \"System Events\" to set visible of (first process whose unix id is \(r.processIdentifier)) to false")
            }
        }
    }

    /// Switches a browser to the tab showing `url` (same page, ignoring the #fragment), in whichever window it's in,
    /// and brings that window forward. False if no tab has it.
    static func selectTab(_ browser: String, url: String) -> Bool {
        let target = url.components(separatedBy: "#").first ?? url
        guard !target.isEmpty else { return false }
        return eachTab(browser, test: "(u starts with \"\(escape(target))\")")
    }

    /// Switches a browser's front window to its first tab that isn't a distraction (any window if the front one has
    /// none). False if every tab is one.
    static func selectSafeTab(_ browser: String, avoiding sites: [String]) -> Bool {
        let checks = sites.filter { !$0.isEmpty }.prefix(60).map { "u contains \"\(escape($0))\"" }   // AppleScript ignores case
        let bad = checks.isEmpty ? "false" : checks.joined(separator: " or ")
        return eachTab(browser, test: "(u is not \"\") and not (\(bad))")
    }

    /// Switches to the first tab whose URL mentions `text` (a task rule's site).
    static func selectTabContaining(_ browser: String, _ text: String) -> Bool {
        !text.isEmpty && eachTab(browser, test: "(u contains \"\(escape(text))\")")
    }

    /// Runs over a browser's windows and tabs and selects the first tab where `test` (about `u`, its URL) holds.
    private static func eachTab(_ browser: String, test: String) -> Bool { osa(tabScript(browser, test: test)) == "ok" }

    static func tabScript(_ browser: String, test: String) -> String {
        let u = "(URL of t as text)"
        let src: String
        if browsers[browser] == "safari" {
            src = """
            tell application "Safari"
              repeat with w in windows
                repeat with t in tabs of w
                  set u to \(u)
                  if \(test) then
                    set current tab of w to t
                    set index of w to 1
                    activate
                    return "ok"
                  end if
                end repeat
              end repeat
            end tell
            return "none"
            """
        } else {
            // How a tab gets picked differs: Dia has a focus command, Arc selects, the rest set the window's active tab.
            let pick: String
            switch browser {
            case "Dia": pick = "focus t"
            case "Arc": pick = "tell t to select\n                    set index of w to 1"
            default: pick = "set active tab index of w to i\n                    set index of w to 1"
            }
            src = """
            tell application "\(escape(browser))"
              repeat with w in windows
                set i to 0
                repeat with t in tabs of w
                  set i to i + 1
                  set u to \(u)
                  if \(test) then
                    \(pick)
                    activate
                    return "ok"
                  end if
                end repeat
              end repeat
            end tell
            return "none"
            """
        }
        return src
    }

    /// Opens a page in a new tab of the browser's front window (a blank new tab without a URL).
    static func openTab(_ browser: String, url: String?) { osa(openTabScript(browser, url: url)) }
    static func openTabScript(_ browser: String, url: String?) -> String {
        let u = url.map { " with properties {URL:\"\(escape($0))\"}" } ?? ""
        if browsers[browser] == "safari" {
            return "tell application \"Safari\" to tell front window to set current tab to (make new tab\(u))\ntell application \"Safari\" to activate"
        }
        let made = "make new tab at end of tabs of front window" + (u.isEmpty ? " with properties {URL:\"about:blank\"}" : u)
        return "tell application \"\(escape(browser))\"\n" + (browser == "Dia" ? "  set t to \(made)\n  focus t\n" : "  \(made)\n") + "  activate\nend tell"
    }

    /// Makes text safe inside an AppleScript string literal.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    }

    /// Seconds since the last key press, click or scroll. Mouse movement alone doesn't count, so a jiggler can't
    /// fake work. (Counts only, never which keys: no permission needed.)
    static func secondsSinceRealInput() -> Double {
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
    }

    static func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    // Front window bounds of an app in AppKit coordinates (no Accessibility permission needed).
    static func windowFrame(of app: String) -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowOwnerName as String] as? String) == app && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], let x = b["X"], let y = b["Y"],
                  let width = b["Width"], let height = b["Height"], width > 200, height > 200 else { continue }
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            return NSRect(x: x, y: primaryH - y - height, width: width, height: height)
        }
        return nil
    }
}

func anyIn(_ text: String, _ list: [String]?) -> String? {
    let t = text.lowercased()
    for k in list ?? [] where !k.isEmpty && t.contains(k.lowercased()) { return k }
    return nil
}
