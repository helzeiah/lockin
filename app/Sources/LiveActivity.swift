import Combine
import Foundation

/// The session as a real Live Activity: in the Dynamic Island on Macs that have one, in the menu bar on the rest
/// (macOS 27.3+). Built only with `-D LOCKIN_LIVE_ACTIVITY` (build.sh sets it when the SDK has ActivityKit for
/// macOS); every other build gets the no-op below and keeps lockin's own notch island exactly as it is.
@MainActor
enum LiveIsland {
    /// Called once from Engine.start(). Follows the session from then on.
    static func start(_ e: Engine) {
        #if LOCKIN_LIVE_ACTIVITY && canImport(ActivityKit)
        if #available(macOS 27.3, *) { LiveActivityBridge.shared.attach(e) }
        #endif
    }
    /// Called when lockin quits, so no stale activity is left behind.
    static func stop() {
        #if LOCKIN_LIVE_ACTIVITY && canImport(ActivityKit)
        if #available(macOS 27.3, *) { LiveActivityBridge.shared.endAll() }
        #endif
    }
}

#if LOCKIN_LIVE_ACTIVITY && canImport(ActivityKit)
import ActivityKit
import AppKit

@available(macOS 27.3, *)
@MainActor
final class LiveActivityBridge {
    static let shared = LiveActivityBridge()
    private var activity: Activity<LockinAttributes>?
    /// The session the activity belongs to (its start time); a new session replaces the activity.
    private var started: Double?
    private var last: LockinAttributes.ContentState?
    private var subs = Set<AnyCancellable>()
    /// macOS only starts a Live Activity while lockin is the app in front ("visibility"). A session started from
    /// the notch or by a planned start while you're in another app waits here, and starts the next time lockin
    /// comes to the front (its menu, Today, the morning screen). lockin's own notch island shows it meanwhile.
    private var waiting = false

    func attach(_ e: Engine) {
        endAll()   // anything left from before a crash or relaunch
        Publishers.CombineLatest3(e.$block, e.$drifting, e.$cfg.map(\.locked).removeDuplicates())
            .receive(on: RunLoop.main)
            .sink { [weak self, weak e] _, _, _ in if let e { self?.sync(e) } }
            .store(in: &subs)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))
            .sink { [weak self, weak e] _ in
                guard let self, let e, self.waiting else { return }
                DispatchQueue.main.async { self.sync(e) }
            }
            .store(in: &subs)
    }

    /// True while the session is showing in the system island (or the menu bar's Live Activities).
    var isLive: Bool { activity?.activityState == .active }

    private func state(_ e: Engine, _ b: ActiveBlock) -> LockinAttributes.ContentState {
        let t = Date().timeIntervalSince1970
        return .init(endDate: Date(timeIntervalSince1970: b.endsAt(t)), paused: b.isPaused,
                     remainingWhenPaused: max(0, b.endsAt(t) - t), isBreak: b.kind == "break",
                     drifting: e.drifting, progress: e.progress, locked: e.locked)
    }

    /// High while locked in so lockin keeps the island next to music and timers; lower on a break or while paused.
    private func relevance(_ s: LockinAttributes.ContentState) -> Double {
        s.isBreak || s.paused ? 50 : 100
    }

    private func sync(_ e: Engine) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard let b = e.block else { endAll(); return }
        let s = state(e, b)
        let content = ActivityContent(state: s, staleDate: s.paused ? nil : s.endDate.addingTimeInterval(60),
                                      relevanceScore: relevance(s))
        if activity == nil || started != b.started {
            endAll()
            let attrs = LockinAttributes(task: b.kind == "break" ? "Break" : (b.task ?? b.name), kind: b.kind,
                                         startDate: Date(timeIntervalSince1970: b.started))
            do {
                activity = try Activity.request(attributes: attrs, content: content)
                started = b.started; last = s; waiting = false
            } catch {
                waiting = true
                NSLog("lockin: Live Activity didn't start yet (\(error)); trying again when lockin is in front")
            }
            return
        }
        guard s != last, let a = activity else { return }
        last = s
        Task { await a.update(content) }
    }

    func endAll() {
        let all = Activity<LockinAttributes>.activities
        activity = nil; started = nil; last = nil; waiting = false
        for a in all { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    }
}
#endif
