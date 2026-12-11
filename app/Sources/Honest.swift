import Foundation

// An honest record. A stop in a session's first 2 minutes is a restart (wrong task, wrong apps, setting up), not a
// quit: logged as its own "block_restart" line, which 3.0.4 and older ignore (so its minutes never count anywhere) and
// Stats shows as its own count. One restart a session (its plan item, or its task, a day); a second one is a normal stop.
//
// Habit floors: a habit is done for the day once its session reaches 5 focused minutes; the full length is a bonus.
// A habit can be tied to "after my first session": its button then sits on the session-end card until it's done.

extension Engine {
    static let restartSeconds = 120.0

    /// Logs an early stop as a restart, if it is one and this session hasn't had one. True when it did (the stop is
    /// then complete: no block_end, no minutes, nothing on the plan item).
    func restartIfEarly(_ b: ActiveBlock, at t: Double, completed: Bool, how: String, silent: Bool) -> Bool {
        let locked = b.lockedSeconds(at: min(t, b.endsAt(t)))
        guard b.kind == "focus", !completed, how == "stopped", locked < Engine.restartSeconds else { return false }
        guard !Engine.hadRestart(todo: b.todoId, task: b.task ?? "") else { return false }
        var e: [String: Any] = ["type": "block_restart", "ts": logTimestamp(Date(timeIntervalSince1970: t)), "name": b.name,
                                "task": b.task ?? "", "planned_min": b.minutes, "elapsed_sec": Int(locked)]
        if let id = b.todoId { e["todo"] = id }
        appendLog(e)
        statsCache = nil
        shiftPlan(from: Date())
        if !silent {
            show(Card(icon: "arrow.counterclockwise.circle.fill", tint: "white", title: "Restart, not a quit",
                      subtitle: "Stopped in the first 2 minutes, so it's logged as a restart. Start again when you're set."), close: 4)
        }
        return true
    }

    /// This session (its plan item, else its task) already had its restart today, by the log.
    static func hadRestart(todo: String?, task: String, now: Date = Date()) -> Bool {
        let text = (try? String(contentsOf: Paths.log, encoding: .utf8)) ?? "", day = Stats.day(of: now)
        for line in text.split(separator: "\n").reversed() where line.contains("\"block_restart\"") {
            guard let e = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let ts = (e["ts"] as? String).flatMap(Stats.logTime.date(from:)) else { continue }
            if Stats.day(of: ts) < day { break }
            if let todo { if e["todo"] as? String == todo { return true } } else if e["todo"] == nil && e["task"] as? String == task { return true }
        }
        return false
    }

    /// The habit's floor: 5 focused minutes and it's done for today.
    static let habitFloor = 5
    func habitReachedFloor(_ item: Todo, focused: Int) -> Bool { item.isHabit && !item.isDone && focused >= Engine.habitFloor }

    /// A habit tied to "after my first session" that's still open today, as a button for the session-end card.
    func tiedHabitButton(after ended: String?) -> CardButton? {
        guard let t = todos.first(where: { t in
            t.isHabit && !t.isDone && t.id != ended && (routines.first { $0.id == t.ref }?.after_first ?? false)
        }) else { return nil }
        return CardButton(label: "\(t.task) · \(Engine.habitFloor) min", action: .startTodo(t.id))
    }

    func setHabitAfterFirst(_ id: String, _ on: Bool) {
        var list = routines
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].after_first = on ? true : nil
        saveRoutines(list)
        showPlanNote(on ? "\(list[i].task) shows up after your first session" : "\(list[i].task): any time")
    }
}

extension Habits {
    private static var weekCache: (key: String, value: [String: Int])?
    /// Focused minutes on each habit this week (by routine id), from sessions whose task is the habit's.
    static func weekMinutes(_ routines: [Routine], now: Date = Date()) -> [String: Int] {
        let key = LogStamp.current() + "|" + today(now) + "|" + routines.map { $0.id + $0.task }.joined()
        if let c = weekCache, c.key == key { return c.value }
        let cal = Calendar.current
        let start = cal.dateInterval(of: .weekOfYear, for: Stats.day(of: now))?.start ?? Stats.day(of: now)
        let byName = Dictionary(routines.filter(\.isHabit).map { (norm($0.task), $0.id) }, uniquingKeysWith: { a, _ in a })
        var out: [String: Int] = [:]
        let text = (try? String(contentsOf: Paths.log, encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") where line.contains("\"block_end\"") {
            guard let e = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let id = byName[norm(e["task"] as? String ?? "")],
                  let ts = (e["ts"] as? String).flatMap(Stats.logTime.date(from:)), Stats.day(of: ts) >= start else { continue }
            out[id, default: 0] += e["focused_min"] as? Int ?? 0
        }
        weekCache = (key, out)
        return out
    }
    private static func norm(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
