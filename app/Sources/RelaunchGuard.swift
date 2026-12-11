import Foundation

/// Relaunch guard: while a Locked session runs, a per-user LaunchAgent watches for lockin and opens it again if it was
/// force-quit or crashed (restoreSession then picks the session back up). It's armed only during a Locked focus
/// session, and removed when the session ends and at every launch without one.
///
/// The agent runs a small shell watcher, not lockin itself, so loading it never starts a second copy:
///   - while its own plist exists, every 10 s it checks for lockin's process (by its executable's name) and, if it's gone, leaves a marker in the
///     data folder and `open`s lockin.app (at most 5 times, so a crash at launch can't loop forever);
///   - it exits 0 once the plist is gone, and KeepAlive (SuccessfulExit false) only restarts it if it was killed.
/// Quitting lockin normally during a session ends the session first ("Quit anyway"), which removes the agent, so
/// KeepAlive never fights a real quit. Logging out leaves the session (and agent) for the next login, as before.
/// Never touched in tests or LOCKIN_DATA runs, or when lockin isn't running from an .app bundle.
enum RelaunchGuard {
    static let throttle = 30

    static var label: String {
        let user = NSUserName().lowercased().filter { $0.isLetter || $0.isNumber }
        return "com.\(user.isEmpty ? "user" : user).lockin.relaunch"
    }
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var marker: URL { Paths.dir.appendingPathComponent("relaunched.marker") }

    /// Only the real app, run normally: never a test binary or a LOCKIN_DATA run.
    static var allowed: Bool {
        let env = ProcessInfo.processInfo.environment["LOCKIN_DATA"] ?? ""
        return env.isEmpty && Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.executableURL != nil
    }

    static let watcher = """
    plist="$1"; app="$2"; exe="$3"; mark="$4"; n=0
    sleep 10
    while [ -f "$plist" ]; do
      if ! /usr/bin/pgrep -x -- "$exe" >/dev/null 2>&1; then
        sleep 2; [ -f "$plist" ] || exit 0   # a normal quit removes the plist first
        /usr/bin/pgrep -x -- "$exe" >/dev/null 2>&1 && continue
        n=$((n+1)); [ "$n" -gt 5 ] && exit 0
        /usr/bin/touch "$mark"; /usr/bin/open -g "$app"
        sleep 20
      fi
      sleep 10
    done
    exit 0
    """

    /// The LaunchAgent's contents.
    static func plist(label: String, plistPath: String, appPath: String, exeName: String, markerPath: String) -> [String: Any] {
        ["Label": label,
         "ProgramArguments": ["/bin/sh", "-c", watcher, "lockin-relaunch", plistPath, appPath, exeName, markerPath],
         "KeepAlive": ["SuccessfulExit": false],
         "ThrottleInterval": throttle,
         "ProcessType": "Background",
         "LimitLoadToSessionType": "Aqua"]
    }

    static var isArmed: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func arm() {
        guard allowed, !isArmed, let exe = Bundle.main.executableURL else { return }
        let p = plist(label: label, plistPath: plistURL.path, appPath: Bundle.main.bundleURL.path, exeName: exe.lastPathComponent, markerPath: marker.path)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0) else { return }
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: plistURL, options: .atomic)) != nil else { return }
        launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
    }

    static func disarm() {
        guard allowed else { return }
        let had = isArmed
        try? FileManager.default.removeItem(at: plistURL)   // the watcher stops on its own once this is gone
        if had { launchctl(["bootout", "gui/\(getuid())/\(label)"]) }
    }

    private static func launchctl(_ args: [String]) {
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
    }
}

extension Engine {
    /// Should the guard be armed right now: a Locked focus session (paused counts) and the setting on.
    var relaunchGuardWanted: Bool { block?.kind == "focus" && cfg.locked && cfg.relaunch_guard != false }

    /// Arms or removes the guard to match the session. Cheap when nothing changes (one file check).
    func syncRelaunchGuard() {
        guard RelaunchGuard.allowed else { return }
        if relaunchGuardWanted { RelaunchGuard.arm() } else if RelaunchGuard.isArmed { RelaunchGuard.disarm() }
    }

    /// At launch: if the guard brought lockin back, it's on the record.
    func noteRelaunch() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: RelaunchGuard.marker.path) else { return }
        try? fm.removeItem(at: RelaunchGuard.marker)
        appendLog(["type": "relaunched", "task": block?.task ?? "", "in_session": block?.kind == "focus"])
    }
}
