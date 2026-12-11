import Foundation

/// The morning screen's start time ("Start at 4:00"), the first step on start cards, and XP stakes.
///   - Leaving the morning screen means picking when the first session starts. If that session's reminder is ignored or
///     gets "Not today", or the time goes by with nothing started, the morning screen comes back (once a day).
///   - Start cards show a first step of 5 minutes or less: your own first step, else the next step of the task's
///     breakdown (made ahead of time by breakDownNext; nothing is generated while a card is up).
///   - Stakes (opt-in, Config.xp_stakes): 50 XP on starting on time. Starting within 10 minutes of the time pays +25;
///     missing it costs 50. Both are signed log lines ("stake_won", "stake_lost"), scored in Rewards.

/// A start time you committed to on the morning screen (AppState.commit).
struct StartCommit: Codable, Equatable {
    var day: String              // the plan day it was made on
    var todo: String             // the plan item's id
    var task: String
    var at: Double               // when it starts (seconds since 1970)
    var stake: Int? = nil        // XP staked on starting on time; nil = no stake
    var started: Bool? = nil     // its session started
    var worked: Bool? = nil      // some other session ran around then: no comeback (the stake still goes by this one)
    var missed: Bool? = nil      // ignored, "Not today", or its time went by: the morning screen comes back
    var settled: Bool? = nil     // the stake is paid out or lost
    var id: String { day + "-" + todo }
    var date: Date { Date(timeIntervalSince1970: at) }
}

enum StartPlan {
    static let maxAhead: TimeInterval = 90 * 60       // "Start at" offers the first planned start this far out at most
    static let grace: TimeInterval = 10 * 60          // started this soon after the time: on time
    static let comebackAfter: TimeInterval = 15 * 60  // nothing started this long after the time: missed
    static let stake = 50, stakeWin = 25

    /// The first open session by its planned start (one that's just gone by still counts), on plan day `day`.
    static func firstPlanned(_ todos: [Todo], now: Date, day: Date = Stats.day(of: Date())) -> (todo: Todo, at: Date)? {
        todos.filter { !$0.isDone && !$0.isHabit }
            .compactMap { t in parsePlanTime(t.start ?? "", day: day).map { (todo: t, at: $0) } }
            .filter { $0.at >= now.addingTimeInterval(-5 * 60) }
            .min { $0.at < $1.at }
    }
    /// What "Start at" offers: the first planned start, if it's at most 90 minutes out.
    static func target(_ todos: [Todo], now: Date, day: Date = Stats.day(of: Date())) -> (todo: Todo, at: Date)? {
        guard let f = firstPlanned(todos, now: now, day: day), f.at <= now.addingTimeInterval(maxAhead) else { return nil }
        return f
    }
    /// The next few half hours to pick from when nothing's planned soon: the first at least 10 minutes away.
    static func halfHours(now: Date, count: Int = 4) -> [Date] {
        let cal = Calendar.current
        let soon = now.addingTimeInterval(10 * 60)
        var c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: soon)
        let m = c.minute ?? 0
        c.minute = m == 0 ? 0 : m <= 30 ? 30 : 0
        var first = cal.date(from: c) ?? soon
        if m > 30 { first = first.addingTimeInterval(3600) }
        return (0..<count).map { first.addingTimeInterval(Double($0) * 1800) }
    }
    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// A to-do's first step: your own (first_step) before any work on it; after some, the step its worked minutes have
    /// reached in its breakdown. Nil if there's neither.
    static func firstStep(_ lt: ListTask?) -> String? {
        guard let lt else { return nil }
        let own = (lt.first_step ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let steps = (lt.steps ?? []).filter { !$0.task.trimmingCharacters(in: .whitespaces).isEmpty }
        let worked = lt.worked ?? 0
        if worked > 0, !steps.isEmpty {
            var sum = 0
            for s in steps { sum += max(1, s.minutes); if sum > worked { return s.task } }
        }
        return own.isEmpty ? steps.first?.task : own
    }
    /// Short enough for a card line.
    static func short(_ s: String, _ n: Int = 70) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

    /// A signed stake line: the amount is in the signed "task" too, so it can't be edited.
    static func stakeLine(_ type: String, _ c: StartCommit, xp: Int, now: Date = Date()) -> [String: Any] {
        var e: [String: Any] = ["type": type, "v": Integrity.version, "ts": logTimestamp(now), "name": c.task, "todo": c.todo, "xp": xp,
                                "at": hhmm(c.date)]
        e["task"] = "\(type):\(c.id):\(xp)"
        e["sig"] = Integrity.sign(e)
        return e
    }
}

/// What stakes added up to in the log (Rewards.load): +25 per stake won, −50 per stake lost, once per stake.
struct StakeTally {
    var xp = 0, won = 0, lost = 0
    private var seen = Set<String>()
    mutating func count(_ obj: [String: Any]) {
        guard let type = obj["type"] as? String, Integrity.valid(obj), let xp = obj["xp"] as? Int,
              xp == (type == "stake_won" ? StartPlan.stakeWin : type == "stake_lost" ? -StartPlan.stake : .min),
              let task = obj["task"] as? String, task.hasPrefix(type + ":"), task.hasSuffix(":\(xp)") else { return }
        let id = String(task.dropFirst(type.count + 1).dropLast(":\(xp)".count))
        guard seen.insert(id).inserted else { return }
        self.xp += xp
        if xp > 0 { won += 1 } else { lost += 1 }
    }
}

/// The step the running session opened on, for the notch's drop row (its first 10 minutes).
@MainActor
final class SessionStep {
    static let shared = SessionStep()
    var text: String?
    var started: Double = 0
    func current(_ b: ActiveBlock) -> String? {
        guard let text, b.kind == "focus", b.started == started, Date().timeIntervalSince1970 - started < 600 else { return nil }
        return text
    }
}

extension Engine {
    /// The list task a plan item came from: by its task id, else by the same name.
    func listTask(for t: Todo) -> ListTask? {
        if let id = t.task_id, let lt = listTasks.first(where: { $0.id == id }) { return lt }
        let name = (t.whole ?? t.task).lowercased()
        return listTasks.first { !$0.isDone && $0.title.lowercased() == name }
    }
    func firstStep(for t: Todo) -> String? { StartPlan.firstStep(listTask(for: t)).map { StartPlan.short($0) } }

    /// "Start at": remember the time (and the stake, if one), and log it.
    func commitStart(_ t: Todo, at: Date, stake: Bool) {
        var s = AppState.load()
        let c = StartCommit(day: today(), todo: t.id, task: t.task, at: at.timeIntervalSince1970, stake: stake ? StartPlan.stake : nil)
        s.commit = c; s.save()
        var ev: [String: Any] = ["type": "start_at", "task": t.task, "todo": t.id, "at": hhmm(at)]
        if stake { ev["stake"] = StartPlan.stake }
        appendLog(ev)
    }

    /// A session started (startSession): the notch shows its first step, and a start time you committed to is kept
    /// (a stake pays +25 if it's within 10 minutes; later, it's lost).
    func noteSessionStarted(todoId: String?, task: String?) {
        if let b = block, b.kind == "focus" {
            let item = todoId.flatMap { id in todos.first { $0.id == id } }
            let step = item.flatMap { firstStep(for: $0) }
            SessionStep.shared.text = step; SessionStep.shared.started = b.started
            if let step {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                    guard let self, self.block?.started == b.started else { return }
                    self.showFlash("Step 1 · 5 min: \(step)", icon: "1.circle.fill", tint: "green", seconds: 8)
                }
            }
        }
        var s = AppState.load()
        guard var c = s.commit, c.started != true else { return }
        let now = Date()
        let matches = todoId == c.todo || (todoId == nil && task?.lowercased() == c.task.lowercased())
        guard matches else {
            if now.timeIntervalSince(c.date) > -StartPlan.maxAhead, now.timeIntervalSince(c.date) < StartPlan.comebackAfter { c.worked = true; s.commit = c; s.save() }
            return
        }
        c.started = true
        if let stake = c.stake, c.settled != true {
            c.settled = true
            let won = now.timeIntervalSince(c.date) <= StartPlan.grace
            appendLog(StartPlan.stakeLine(won ? "stake_won" : "stake_lost", c, xp: won ? StartPlan.stakeWin : -stake, now: now))
        }
        s.commit = c; s.save()
    }

    /// Its reminder went unanswered or got "Not today" (noteMissed): the morning screen comes back.
    func noteCommitMissed(_ t: Todo) {
        var s = AppState.load()
        guard var c = s.commit, c.todo == t.id, c.started != true else { return }
        c.missed = true; s.commit = c; s.save()
        checkStartCommit()
    }

    /// Once a minute: a stake whose time went by is lost; a start time that went by with nothing started (and no
    /// reminder still to come) brings the morning screen back, at most once a day, when you're at the Mac.
    func checkStartCommit(now: Date = Date()) {
        var s = AppState.load()
        guard var c = s.commit, c.started != true else { return }
        var changed = false
        if let stake = c.stake, c.settled != true, now.timeIntervalSince(c.date) > StartPlan.grace {
            c.settled = true; changed = true
            appendLog(StartPlan.stakeLine("stake_lost", c, xp: -stake, now: now))
            showFlash("Stake lost: \(c.task) didn't start by \(StartPlan.clock(c.date.addingTimeInterval(StartPlan.grace))) · −\(stake) XP",
                      icon: "xmark.seal.fill", tint: "orange", seconds: 6)
        }
        if c.missed != true, c.worked != true, c.day == today(now), now.timeIntervalSince(c.date) >= StartPlan.comebackAfter {
            // Pushed back ("In 10 min") and its reminder is still to come: that reminder decides.
            let item = todos.first { $0.id == c.todo }
            let pending = item.map { t in !t.isDone && (parsePlanTime(t.start ?? "").map { now.timeIntervalSince($0) < 6 * 60 } ?? false) } ?? false
            if item.map({ !$0.isDone }) == true, !pending { c.missed = true; changed = true }
        }
        if changed { s.commit = c; s.save() }
        guard c.missed == true, c.worked != true, c.day == today(now), s.gate_again != today(now), cfg.morning_gate ?? true,
              block == nil, !gateShown, !SetupWindow.needed, Detect.idleSeconds() < 90 else { return }
        s.gate_again = today(now); s.save()
        appendLog(["type": "gate_again", "task": c.task, "at": hhmm(c.date)])
        Gate.shared.show()
    }

    /// The morning screen is back for this start time (shown on it).
    var brokenCommit: StartCommit? {
        let s = AppState.load()
        guard s.gate_again == today(), let c = s.commit, c.day == today(), c.started != true else { return nil }
        return c
    }
}
