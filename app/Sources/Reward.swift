import AppKit
import SwiftUI

/// The payoff: when everything on today's plan is done (and today counts), a screen says so, your distractions are
/// unlocked, and the day's numbers are there to enjoy. Once a day. It's a normal window you close, never a cover.
@MainActor
final class RewardScreen {
    static let shared = RewardScreen()
    private var window: KeyPanel?

    func show() {
        let e = Engine.shared
        window?.close()
        let size = NSSize(width: 560, height: 540)
        let screen = NSScreen.screens.first ?? NSScreen.main
        let frame = screen.map { NSRect(x: $0.frame.midX - size.width / 2, y: $0.frame.midY - size.height / 2 + 40, width: size.width, height: size.height) }
            ?? NSRect(origin: .zero, size: size)
        let w = KeyPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .floating
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: RewardView(st: e.stats(), xp: e.rewards(), unlocked: e.cfg.earn_free_time ?? true,
                                                      sessions: e.todos.filter { !$0.isHabit && $0.isDone }.count,
                                                      habits: e.habitsToday.filter { $0.todo.isDone }.count) { [weak self] plan in
            self?.close()
            if plan { Planner.shared.open(day: .tomorrow) }
        }.environmentObject(e))
        host.sizingOptions = []
        w.contentView = host
        w.alphaValue = 0
        w.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.3; w.animator().alphaValue = 1 }
        window = w
        e.play("Hero", volume: 0.55)
    }

    func close() {
        guard let w = window else { return }
        window = nil
        // After it's ordered out: while it's still visible (fading), TypingFocus.end() leaves lockin in front.
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; w.animator().alphaValue = 0 },
                                             completionHandler: { Task { @MainActor in w.orderOut(nil); TypingFocus.end() } })
    }
}

struct RewardView: View {
    let st: Stats
    let xp: Rewards
    let unlocked: Bool
    let sessions: Int
    let habits: Int
    let done: (_ planTomorrow: Bool) -> Void
    @State private var open = false
    @State private var shown = false

    var body: some View {
        ZStack {
            VisualEffect(material: .hudWindow)
            SkinWash(strength: 1.2)
            Confetti().opacity(shown ? 1 : 0).allowsHitTesting(false)
            VStack(spacing: 18) {
                ZStack {
                    if open { BurstRing(color: Theme.accent).scaleEffect(2.6) }
                    Circle().fill(Theme.accent.opacity(0.16)).frame(width: 104, height: 104)
                    Image(systemName: open ? "lock.open.fill" : "lock.fill")
                        .font(.system(size: 44, weight: .semibold)).foregroundStyle(Theme.accent)
                        .contentTransition(.symbolEffect(.replace))
                        .scaleEffect(open ? 1.08 : 0.9)
                }
                .padding(.top, 34)
                VStack(spacing: 6) {
                    Text(unlocked ? "Free time unlocked" : "Day complete").font(.system(size: 30, weight: .bold)).tracking(-0.6)
                    Text(unlocked ? "Everything on today's plan is done. YouTube, games and the rest are yours."
                                  : "Everything on today's plan is done.")
                        .font(.system(size: 13.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                }
                HStack(spacing: 10) {
                    stat(fmtMinutes(st.todayMinutes), "focused")
                    stat("\(sessions)", sessions == 1 ? "session" : "sessions")
                    if habits > 0 { stat("\(habits)", habits == 1 ? "habit" : "habits") }
                    stat("\(st.streak)", st.streak == 1 ? "day streak" : "day streak", flame: true)
                }
                VStack(spacing: 6) {
                    HStack {
                        Text("Level \(xp.level) · \(xp.title)").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("+25 XP for finishing your plan").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.accent)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.1))
                            Capsule().fill(Theme.accentFill).frame(width: g.size.width * (shown ? Double(xp.intoLevel) / Double(max(1, xp.levelSize)) : 0))
                        }
                    }
                    .frame(height: 7)
                    Text("\(xp.levelSize - xp.intoLevel) XP to level \(xp.level + 1)").font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(width: 400)
                HStack(spacing: 10) {
                    Button("Plan tomorrow") { done(true) }.buttonStyle(SecondaryButtonStyle(large: true))
                    Button("Enjoy it") { done(false) }.buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.defaultAction)
                }
                .padding(.bottom, 30)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.accent.opacity(0.35)))
        .environment(\.colorScheme, .dark)
        .tint(Theme.accent)
        .onAppear {
            withAnimation(.easeOut(duration: 0.4)) { shown = true }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.55).delay(0.5)) { open = true }
        }
    }

    private func stat(_ value: String, _ label: String, flame: Bool = false) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                if flame { StreakFire(streak: st.streak, size: 15) }
                Text(value).font(Theme.number(20)).monospacedDigit()
            }
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(minWidth: 84).padding(.vertical, 10).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

/// A short burst of confetti in the skin's colors, then still.
struct Confetti: View {
    private struct Bit { let x: Double; let speed: Double; let spin: Double; let size: Double; let hue: Int; let delay: Double }
    private let bits: [Bit] = (0..<70).map { i in
        var g = SystemRandomNumberGenerator()
        return Bit(x: Double.random(in: 0...1, using: &g), speed: Double.random(in: 120...260, using: &g), spin: Double.random(in: -6...6, using: &g),
                   size: Double.random(in: 5...9, using: &g), hue: i % 4, delay: Double.random(in: 0...0.5, using: &g))
    }
    @State private var start = Date()
    @State private var finished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: finished)) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSince(start)
                guard t < 3.2 else { return }
                let colors: [Color] = [Theme.accent, Theme.flame, Theme.info, .white]
                for b in bits {
                    let tt = max(0, t - b.delay)
                    let y = -20 + b.speed * tt + 60 * tt * tt
                    guard y < size.height + 20 else { continue }
                    let x = b.x * size.width + sin(tt * 3 + b.spin) * 14
                    var c = ctx
                    c.opacity = max(0, 1 - tt / 3)
                    c.translateBy(x: x, y: y)
                    c.rotate(by: .radians(tt * b.spin))
                    c.fill(Path(CGRect(x: -b.size / 2, y: -b.size / 4, width: b.size, height: b.size / 2)), with: .color(colors[b.hue]))
                }
            }
        }
        .onAppear {
            start = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) { finished = true }   // no 60fps redraws once it's still
        }
    }
}

extension Engine {
    /// Everything on today's plan is done and today counts: once a day, +25 XP and the reward screen. Today's minutes
    /// are read fresh from the log, so a session that just ended (and ticked off the last item) counts whatever order
    /// it's called in.
    func checkDayDone() {
        let key = "dayDone-" + today()
        let sessions = todos.filter { !$0.isHabit }
        guard !UserDefaults.standard.bool(forKey: key), !sessions.isEmpty, todos.allSatisfy(\.isDone), finishedToday() >= goal,
              block?.kind != "focus" else { return }
        UserDefaults.standard.set(true, forKey: key)
        var entry: [String: Any] = ["type": "plan_done", "v": Integrity.version, "day": today(), "ts": logTimestamp(), "sessions": sessions.count]
        entry["task"] = "plan_done:\(today())"
        entry["sig"] = Integrity.sign(entry)
        appendLog(entry)
        reloadConfig()   // clears the stats cache, so the XP shown includes the bonus
        guard NSApp != nil, !gateShown else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard self != nil, ProcessInfo.processInfo.environment["LOCKIN_DATA"] == nil || ProcessInfo.processInfo.environment["LOCKIN_SHOW_REWARD"] != nil else { return }
            RewardScreen.shared.show()
        }
    }
}
