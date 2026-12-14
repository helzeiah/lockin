// lockin's Live Activity: the session in the Dynamic Island (and the menu bar on Macs without one), macOS 27.3+.
// Compiled into both the app and the widget extension. See app/LiveActivity/README-build.md.
#if canImport(ActivityKit)
import ActivityKit
import AppIntents
import AppKit
import Foundation

@available(macOS 27.3, *)
struct LockinAttributes: ActivityAttributes {
    /// What changes during a session. The countdown is drawn by the system from `endDate`, so a plain running
    /// session needs no updates; only pause, +5, drift, break and stop do.
    struct ContentState: Codable, Hashable {
        var endDate: Date
        var paused: Bool
        /// While paused the end keeps moving, so the time left is shown frozen instead.
        var remainingWhenPaused: Double
        var isBreak: Bool
        var drifting: Bool
        /// 0...1 when the state was sent; the ring itself runs from `startDate` to `endDate`.
        var progress: Double
        /// Locked mode: Stop is a hold in lockin, so the island's Stop only opens it.
        var locked: Bool
        /// The equipped skin's colors as sRGB triples (lockin green unless you've unlocked another), so the island
        /// wears the same skin as the rest of lockin.
        var accent: [[Double]]? = nil
        /// One activity runs through a whole stretch (focus, break, the next session), because macOS only lets
        /// lockin start one while it's the app in front, but updates it any time. So what it shows lives here, and
        /// the attributes are only how it started. nil in activities from before this (they use the attributes).
        var title: String? = nil
        /// focus | break | done (a session just ended) | next (between sessions, the next one coming up)
        var phase: String? = nil
        var startDate: Date? = nil
        /// Between sessions: when the next planned one starts, counted down.
        var nextAt: Date? = nil
        /// Between sessions: the next session on the plan, if there is one.
        var nextTask: String? = nil
        /// Right after a session: it earned a break (its card offers one), so the island does too.
        var canBreak: Bool? = nil
        /// The equipped theme and Classic's color ("tide.green", "classic.ocean"), so the island draws the theme's
        /// ring, numbers and bar. nil in activities from before themes (they use `accent`).
        var theme: String? = nil
    }
    var task: String
    var kind: String      // "focus" | "break"
    var startDate: Date
}

/// Both buttons act through lockin's own URL scheme, so they behave exactly like the notch and menu bar:
/// +5 adds five minutes, Stop asks "finished, break or stop for now" (and in Locked mode still needs the hold).
/// The island never ends a session by itself.
@available(macOS 27.3, *)
enum LockinURL {
    static var scheme: String { Bundle.main.object(forInfoDictionaryKey: "LockinURLScheme") as? String ?? "lockin" }
    static func open(_ host: String) {
        if let u = URL(string: "\(scheme)://\(host)") { NSWorkspace.shared.open(u) }
    }
}

@available(macOS 27.3, *)
struct AddFiveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Add 5 minutes"
    static var isDiscoverable: Bool = false
    init() {}
    func perform() async throws -> some IntentResult {
        await MainActor.run { LockinURL.open("add?minutes=5") }
        return .result()
    }
}

/// Between sessions: take the break the last session earned (what lockin's own card offers).
@available(macOS 27.3, *)
struct StartBreakIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Take a break"
    static var isDiscoverable: Bool = false
    init() {}
    func perform() async throws -> some IntentResult {
        await MainActor.run { LockinURL.open("break") }
        return .result()
    }
}

/// Between sessions: lock in on the next planned session now.
@available(macOS 27.3, *)
struct StartNextIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Lock in on the next session"
    static var isDiscoverable: Bool = false
    init() {}
    func perform() async throws -> some IntentResult {
        await MainActor.run { LockinURL.open("next") }
        return .result()
    }
}

@available(macOS 27.3, *)
struct StopSessionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop session"
    static var isDiscoverable: Bool = false
    /// Opens lockin to the stop question; never stops the session directly.
    static var openAppWhenRun: Bool = true
    init() {}
    func perform() async throws -> some IntentResult {
        await MainActor.run { LockinURL.open("stop") }
        return .result()
    }
}
#endif
