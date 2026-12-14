import AppKit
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
    /// lockin is quitting: ends the activity before the app goes (ending is asynchronous, and the process would exit
    /// first), then lets it quit. At most about 1.5 s.
    static func endBeforeQuit() -> NSApplication.TerminateReply {
        #if LOCKIN_LIVE_ACTIVITY && canImport(ActivityKit)
        if #available(macOS 27.3, *), !Activity<LockinAttributes>.activities.isEmpty {
            Task { @MainActor in
                await LiveActivityBridge.shared.endAllAndWait(timeout: 1.5)
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        #endif
        return .terminateNow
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
    private var last: LockinAttributes.ContentState?
    private var subs = Set<AnyCancellable>()
    /// macOS only starts a Live Activity while lockin is the app in front ("visibility"). A session started from
    /// the notch or by a planned start while you're in another app waits here, and starts the next time lockin
    /// comes to the front (its menu, Today, the morning screen). lockin's own notch island shows it meanwhile.
    /// Once one is running it stays through breaks and the next sessions, so this only happens at the start.
    private var waiting = false
    /// The session a start was already tried for (and refused): tried again only when lockin comes to the front,
    /// not on every tick.
    private var triedFor: Double?
    /// The last session or break, for what shows between them.
    private var lastBlock: ActiveBlock?
    private var endedAt: Date?

    /// Between sessions the activity stays this long after one ends, and while a card about it is open.
    static let linger: TimeInterval = 4 * 60
    /// …and as long as the next planned session starts within this.
    static let nextWithin: TimeInterval = 30 * 60

    func attach(_ e: Engine) {
        endAll()   // anything left from before a crash or relaunch
        Publishers.CombineLatest4(e.$block, e.$drifting, e.$cfg.map(\.locked).removeDuplicates(), e.$card.map { $0 != nil }.removeDuplicates())
            .receive(on: RunLoop.main)
            .sink { [weak self, weak e] _, _, _, _ in if let e { self?.sync(e) } }
            .store(in: &subs)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))
            .sink { [weak self, weak e] _ in
                guard let self, let e, self.waiting else { return }
                DispatchQueue.main.async { self.triedFor = nil; self.sync(e) }
            }
            .store(in: &subs)
        // lockin's ring is drawn from `progress`, so it gets a fresh value as each percent passes (sync sends
        // nothing when the rounded state hasn't changed); between sessions this is what ends the activity.
        Timer.publish(every: 10, on: .main, in: .common).autoconnect()
            .sink { [weak self, weak e] _ in if let self, let e, e.block != nil || self.activity != nil { self.sync(e) } }
            .store(in: &subs)
        // A new theme: the island wears it right away.
        e.$skinId.dropFirst().removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self, weak e] _ in if let e { self?.sync(e) } }
            .store(in: &subs)
        // Plug in or unplug a display, or close the lid: the activity only runs while a Dynamic Island screen is there.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self, weak e] _ in if let e { self?.sync(e) } }
            .store(in: &subs)
    }

    /// True while the session is showing in the system island (or the menu bar's Live Activities). Stale still
    /// shows (lockin keeps it current itself).
    var isLive: Bool { activity.map { $0.activityState == .active || $0.activityState == .stale } ?? false }

    /// Tell the notch island whether the system island has the session, so the two never show at once.
    private func publish() {
        let live = isLive
        if IslandGeo.shared.systemLive != live { IslandGeo.shared.systemLive = live }
    }

    private var accent: [[Double]] {
        Skin.current.colors.compactMap { c in
            NSColor(c).usingColorSpace(.sRGB).map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)] }
        }
    }

    private func state(_ e: Engine, _ b: ActiveBlock) -> LockinAttributes.ContentState {
        // Only values that change the picture: the end (whole seconds) and, while paused, what was left when it
        // paused. Anything that moves every second here would make each 2-second engine tick an update, and the
        // widget redraws on each one.
        return .init(endDate: Date(timeIntervalSince1970: b.ends.rounded()), paused: b.isPaused,
                     remainingWhenPaused: b.pausedAt.map { max(0, b.ends - $0).rounded() } ?? 0, isBreak: b.kind == "break",
                     drifting: e.drifting, progress: (e.progress * 100).rounded() / 100, locked: e.locked,
                     accent: accent, title: b.kind == "break" ? "Break" : (b.task ?? b.name), phase: b.kind,
                     startDate: Date(timeIntervalSince1970: b.started), theme: Skin.current.key)
    }

    /// When the next planned session starts, if it's soon.
    private func nextStart(_ e: Engine) -> (Todo, Date)? {
        guard let n = e.nextTodo, let at = e.slot(of: n.id)?.start else { return nil }
        let wait = at.timeIntervalSinceNow
        return wait > -60 && wait < Self.nextWithin ? (n, at) : nil
    }

    /// Between sessions: what just ended, or what's next. nil when there's nothing worth keeping the island for.
    private func idleState(_ e: Engine) -> LockinAttributes.ContentState? {
        guard let b = lastBlock, let ended = endedAt else { return nil }
        let next = nextStart(e)
        let fresh = Date().timeIntervalSince(ended) < Self.linger
        guard fresh || next != nil else { return nil }
        let wasBreak = b.kind == "break"
        // Right after a session: its own "done" (the card has the details). After a break, once the linger's over, or
        // when the next one is about to start: what's next.
        let soon = next.map { $0.1.timeIntervalSinceNow < 120 } ?? false
        let showNext = wasBreak || soon || (!fresh && next != nil)
        return .init(endDate: next?.1 ?? ended, paused: false, remainingWhenPaused: 0, isBreak: false, drifting: false,
                     progress: 1, locked: e.locked, accent: accent,
                     title: showNext ? (next?.0.task ?? e.nextTodo?.task ?? "Break's over") : (b.task ?? b.name),
                     phase: showNext ? "next" : "done", startDate: Date(timeIntervalSince1970: b.started),
                     nextAt: next?.1, nextTask: e.nextTodo?.task, canBreak: !showNext && e.breakEarned, theme: Skin.current.key)
    }

    /// High while locked in so lockin keeps the island next to music and timers; lower on a break, while paused,
    /// and between sessions.
    private func relevance(_ s: LockinAttributes.ContentState) -> Double {
        switch s.phase {
        case "done", "next": return 30
        default: return s.isBreak || s.paused ? 50 : 100
        }
    }

    private func sync(_ e: Engine) {
        // Only Macs with a Dynamic Island use the system one. Everywhere else lockin's own island shows the session.
        guard ActivityAuthorizationInfo().areActivitiesEnabled, TopGeo.hasIsland else {
            if activity != nil || waiting { endAll() }
            return
        }
        if let b = e.block {
            lastBlock = b; endedAt = nil
        } else if lastBlock != nil && endedAt == nil {
            endedAt = Date()
        }
        let s: LockinAttributes.ContentState
        if let b = e.block { s = state(e, b) }
        else if activity != nil, let idle = idleState(e) { s = idle }
        else {
            if activity != nil || waiting { endAll() }
            return
        }
        // No stale date: lockin updates the activity itself, through the "Time's up" card and between sessions, and a
        // stale one would read as gone (see the state updates below).
        let content = ActivityContent(state: s, staleDate: nil, relevanceScore: relevance(s))
        guard let a = activity else {
            guard let b = e.block else { return }
            if waiting && triedFor == b.started { return }   // refused already; again when lockin comes to the front
            triedFor = b.started
            for old in Activity<LockinAttributes>.activities { Task { await old.end(nil, dismissalPolicy: .immediate) } }
            let attrs = LockinAttributes(task: s.title ?? b.name, kind: b.kind, startDate: Date(timeIntervalSince1970: b.started))
            do {
                let a = try Activity.request(attributes: attrs, content: content)
                activity = a; last = s; waiting = false
                publish()
                // Dismissed from the island, or ended by macOS: lockin's pill comes back.
                Task { [weak self] in
                    for await st in a.activityStateUpdates {
                        guard let self, self.activity?.id == a.id else { return }
                        if st == .ended || st == .dismissed { self.activity = nil; self.last = nil }
                        self.publish()
                    }
                }
            } catch {
                waiting = true
                NSLog("lockin: Live Activity didn't start yet (\(error)); trying again when lockin is in front")
            }
            return
        }
        guard s != last else { return }
        last = s
        Task { await a.update(content) }
    }

    func endAll() {
        let all = Activity<LockinAttributes>.activities
        reset()
        for a in all { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    /// endAll, waiting until macOS has them gone (or `timeout`): for quitting.
    func endAllAndWait(timeout: Double) async {
        let all = Activity<LockinAttributes>.activities
        reset()
        await withTaskGroup(of: Void.self) { g in
            g.addTask { for a in all { await a.end(nil, dismissalPolicy: .immediate) } }
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) }
            await g.next()
            g.cancelAll()
        }
    }

    private func reset() {
        activity = nil; last = nil; waiting = false; triedFor = nil; lastBlock = nil; endedAt = nil
        publish()
    }
}
#endif
