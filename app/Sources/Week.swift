import Foundation

/// Plans the week from your deadlines: each dated task's remaining work goes on the days before it's due, balanced so
/// no day gets more than its share. A test's work ends the day before it; a morning deadline's too. Small tasks
/// (90 minutes or less) stay whole on the first day with room; big ones are spread over about a day per 45 minutes
/// of work, the lightest days they have. Work due later today only gets the time until then. Pure: the Engine gives
/// it the tasks and each day's room and writes the result.
enum WeekPlanner {
    struct Placement: Equatable { var taskId: String; var day: Int; var minutes: Int }
    struct Result: Equatable {
        var placements: [Placement] = []
        var short: [String: Int] = [:]     // task id → minutes that didn't fit before it's due
    }

    /// The fields that change a plan: a task added, finished, removed, or its deadline or length changed.
    static func signature(_ tasks: [ListTask]) -> [String] {
        tasks.map { "\($0.id)|\($0.due ?? "")|\($0.due_at ?? "")|\($0.length)|\($0.isDone)|\($0.isStarred)" }.sorted()
    }

    /// `capacity[i]`: minutes free for deadline work on day i (0 = today). Only tasks with a due date are placed; the
    /// rest wait for "Fill from to-do list" on a day.
    static func plan(_ tasks: [ListTask], capacity: [Int], now: Date = Date(), wholeUpTo: Int = 90, minPiece: Int = 25) -> Result {
        var cap = capacity.map { max(0, $0) }, res = Result()
        let n = cap.count
        guard n > 0 else { return res }
        func up5(_ m: Int) -> Int { Int((Double(m) / 5).rounded(.up)) * 5 }
        func place(_ id: String, _ d: Int, _ m: Int) {
            guard m > 0 else { return }
            cap[d] -= m
            if let i = res.placements.firstIndex(where: { $0.taskId == id && $0.day == d }) { res.placements[i].minutes += m }
            else { res.placements.append(Placement(taskId: id, day: d, minutes: m)) }
        }
        let base = Stats.day(of: now), cal = Calendar.current
        func index(_ d: Date) -> Int { cal.dateComponents([.day], from: base, to: cal.startOfDay(for: d)).day ?? 0 }

        // Soonest deadline first; then the hardest, then the oldest.
        let dated = tasks.filter { !$0.isDone && $0.lastWorkDay != nil && $0.remaining > 0 }
            .map { (task: $0, last: index($0.lastWorkDay!)) }
            .sorted { a, b in
                let ka = (a.last, -(a.task.effort ?? Todo.weight(a.task.remaining)), a.task.created ?? "")
                let kb = (b.last, -(b.task.effort ?? Todo.weight(b.task.remaining)), b.task.created ?? "")
                return ka < kb
            }
        for (t, last) in dated {
            let window = Array(0...min(max(last, 0), n - 1))   // overdue: today only
            var need = up5(t.remaining)
            if last >= n {   // due after this week: this week gets its share of the days until then
                need = up5(Int((Double(need) * Double(n) / Double(last + 1)).rounded(.up)))
            }
            // Due later today: today's room for it ends then (in 5s), however much the day has.
            let due = t.dueDate.flatMap { d in t.due_at.flatMap { parseHHMM($0, on: d) } }
            let untilDue = due.map { Int($0.timeIntervalSince(now) / 60) / 5 * 5 }.flatMap { $0 > 0 ? $0 : nil }
            func room(_ d: Int) -> Int { d == 0 ? min(cap[0], untilDue ?? cap[0]) : cap[d] }
            if need <= wholeUpTo, let d = window.first(where: { room($0) >= need }) {
                place(t.id, d, need); continue
            }
            // Balanced: about a day per 45 minutes, the days in its window with the most room (the earliest on a tie);
            // 5 minutes at a time onto whichever of them has the most room left. Another day joins only when they fill.
            func roomier(_ a: Int, _ b: Int) -> Bool { room(a) != room(b) ? room(a) > room(b) : a < b }
            var days = Array(window.filter { room($0) >= 5 }.sorted(by: roomier).prefix(Int((Double(need) / 45).rounded(.up))))
            var given = Array(repeating: 0, count: n)
            func roomiest() -> Int? {
                var best: Int?
                for d in days where room(d) - given[d] >= 5 {
                    if best == nil || room(d) - given[d] > room(best!) - given[best!] || (room(d) - given[d] == room(best!) - given[best!] && d < best!) { best = d }
                }
                return best
            }
            while need > 0 {
                if let d = roomiest() { given[d] += 5; need -= 5; continue }
                guard let more = window.filter({ !days.contains($0) && room($0) >= 5 }).sorted(by: roomier).first else { break }
                days.append(more)
            }
            // Slivers shorter than a real session join the task's biggest other day that has room, else they stay.
            for d in window where given[d] > 0 && given[d] < minPiece {
                if let big = window.filter({ $0 != d && given[$0] > 0 && room($0) - given[$0] >= given[d] }).max(by: { given[$0] < given[$1] }) {
                    given[big] += given[d]; given[d] = 0
                }
            }
            for d in window where given[d] > 0 { place(t.id, d, given[d]) }
            if need > 0 { res.short[t.id] = need }
        }
        return res
    }
}

extension Engine {
    /// The most deadline work the week planner puts on a day (minutes): your usual day (see Capacity.weekCap), not
    /// a number you set. The old week_hours setting is ignored.
    var weekCap: Int { Capacity.weekCap(capacity()?.typical) }

    /// A session planning the week again leaves alone: anything you planned yourself, and the planner's own once
    /// they're done, started or running.
    func keptOnReplan(_ t: Todo) -> Bool { !t.isAuto || t.isDone || (t.spent ?? 0) > 0 || t.id == block?.todoId }

    /// Minutes free for deadline work on each day this week: the daily cap less what's planned there already (your
    /// own sessions, habits, repeats), and today, no more than the time it has left. Habits and repeats count on every
    /// day they come up, before they're on that day's plan (they join it the morning of).
    func weekCapacity(_ d: TodoDoc) -> [Int] {
        PlanDay.week.map { day in
            let weekday = Calendar.current.component(.weekday, from: day.date())
            let repeats = routines.filter { r in r.days.contains(weekday) && !d.list(day).contains { $0.ref == r.id } }.reduce(0) { $0 + $1.minutes }
            let kept = d.list(day).filter(keptOnReplan).reduce(0) { $0 + $1.minutes } + repeats
            var room = max(0, weekCap - kept)
            if day == .today {
                // freeMinutes counts every open session; the planner's own (about to be replaced) don't take room.
                let replaced = d.list(day).filter { !keptOnReplan($0) }.reduce(0) { $0 + $1.left + cfg.breakAfter($1.left) }
                room = min(room, freeMinutes(.today) + replaced)
            }
            return room
        }
    }

    /// Plans the week from your to-do list's deadlines (see WeekPlanner): the planner's own unstarted sessions come
    /// off, then each day gets its pieces, today and tomorrow arranged and timed as usual. Your own sessions stay.
    func planWeek(quiet: Bool = false) {
        weekPlanTask?.cancel(); weekPlanTask = nil
        let open = listTasks.filter { !$0.isDone }
        let cfg = self.cfg
        weekPlanning = true
        Task.detached(priority: .userInitiated) {
            let history = TaskMatch.history()
            let apps = Dictionary(open.map { t in (t.id, TaskMatch.apps(for: t.title, cfg: cfg, history: history)) }, uniquingKeysWith: { a, _ in a })
            await MainActor.run { self.applyWeekPlan(apps: apps, quiet: quiet); self.weekPlanning = false }
        }
    }

    private func applyWeekPlan(apps: [String: (apps: [String], rule: String?)], quiet: Bool) {
        var d = TodoDoc.load()
        let capacity = weekCapacity(d)   // before the planner's old sessions come off: it allows for them
        for day in PlanDay.week { d.edit(day) { $0.removeAll { !self.keptOnReplan($0) } } }
        // Time already planned for a task (by you, or the planner's pieces in progress) counts as planned.
        var planned: [String: Int] = [:]
        for (_, t) in d.week where !t.isDone { if let id = t.task_id { planned[id, default: 0] += t.left } }
        let tasks = listTasks.map { t -> ListTask in var x = t; x.worked = (t.worked ?? 0) + (planned[t.id] ?? 0); return x }
        let res = WeekPlanner.plan(tasks, capacity: capacity)
        let byId = Dictionary(listTasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for p in res.placements {
            guard let t = byId[p.taskId] else { continue }
            let m = apps[t.id]
            var item = Todo(id: Todo.newId(), task: t.title, block: m?.rule ?? "", minutes: p.minutes, start: "", why: t.deadlineNote(),
                            apps: m?.apps, task_id: t.id, effort: t.effort ?? (t.isExam ? 3 : nil))
            item.auto = true
            d.edit(PlanDay(p.day)) { $0.append(item) }
        }
        d.save(); reloadTodos()
        weekShort = res.short.compactMap { id, m in byId[id].map { ($0.title, m) } }.sorted { $0.0 < $1.0 }
        UserDefaults.standard.set(today(), forKey: "weekPlanned")
        arrangeDay(.today)
        arrangeDay(.tomorrow)
        for day in PlanDay.week where day.isLater { arrangeDay(day) }
        guard !quiet else { return }
        let days = Set(res.placements.map(\.day)).count
        if res.placements.isEmpty {
            showPlanNote(listTasks.contains { !$0.isDone && $0.dueDate != nil } ? "Nothing to add: your deadlines are covered" : "Add tasks with due dates on your to-do list (\u{201C}physics midterm due thu 5h\u{201D}) and lockin spreads them over your week")
        } else {
            showPlanNote("Planned \(res.placements.count) session\(res.placements.count == 1 ? "" : "s") over \(days) day\(days == 1 ? "" : "s") from your deadlines"
                         + (weekShort.isEmpty ? "" : " · \(weekShort.count) won't fit"))
        }
    }

    /// A deadline changed: plan the week again in a moment (several edits in a row plan it once).
    func scheduleWeekPlan() {
        guard cfg.week_plan ?? true else { return }
        weekPlanTask?.cancel()
        let w = DispatchWorkItem { [weak self] in Task { @MainActor in self?.planWeek(quiet: true) } }
        weekPlanTask = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    /// Once a day (a new day, or the first launch of one): the week moves on and what wasn't done gets placed again.
    func planWeekIfDue() {
        guard cfg.week_plan ?? true, UserDefaults.standard.string(forKey: "weekPlanned") != today(),
              listTasks.contains(where: { !$0.isDone && $0.dueDate != nil }) else { return }
        planWeek(quiet: true)
    }

    /// Minutes planned on a day, and how many of them the week planner put there.
    func load(_ day: PlanDay) -> (total: Int, auto: Int) {
        let l = list(day).filter { !$0.isHabit }
        return (l.reduce(0) { $0 + $1.minutes }, l.filter(\.isAuto).reduce(0) { $0 + $1.minutes })
    }

    /// The next deadline after the days the strip shows, if any.
    var nextDeadlineAfterWeek: ListTask? {
        let last = PlanDay(PlanDay.span - 1).key()
        return listTasks.filter { !$0.isDone && ($0.due ?? "") > last }.min { ($0.due ?? "") < ($1.due ?? "") }
    }

    /// List tasks due on a day this week (their due date, not their last work day).
    func deadlines(on day: PlanDay) -> [ListTask] {
        let key = day.key()
        return listTasks.filter { !$0.isDone && $0.due == key }
    }
}

// MARK: - Habits

/// Daily habits: small things you do every day (typing practice, Spanish). Each is a repeating session marked as a
/// habit, checked off with a session or a tap, with its own streak. Kept in the log as "habit" events.
enum Habits {
    /// Signed like a session (the signature covers which habit, which day, done or not), since a done habit is worth
    /// a little XP.
    static func log(_ t: Todo, done: Bool) {
        guard let ref = t.ref else { return }
        var e: [String: Any] = ["type": "habit", "ref": ref, "name": t.task, "day": today(), "done": done, "ts": logTimestamp()]
        e["task"] = "habit:\(ref):\(today()):\(done)"
        e["sig"] = Integrity.sign(e)
        appendLog(e)
    }

    /// Days each habit was done (the last word for each day wins), from the log.
    static func history(_ log: [[String: Any]]? = nil) -> [String: Set<String>] {
        let lines = log ?? ((try? String(contentsOf: Paths.log, encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        var last: [String: [String: Bool]] = [:]
        for e in lines where e["type"] as? String == "habit" {
            guard let ref = e["ref"] as? String, let day = e["day"] as? String else { continue }
            last[ref, default: [:]][day] = e["done"] as? Bool ?? false
        }
        return last.mapValues { Set($0.filter(\.value).keys) }
    }

    /// Days in a row the habit was done on the days it's due, up to today. Today only counts once it's done, so an
    /// unfinished today doesn't break the streak yet.
    static func streak(_ r: Routine, done: Set<String>, now: Date = Date()) -> Int {
        let cal = Calendar.current
        var day = Stats.day(of: now), n = 0
        if !done.contains(DateFormatter.ymd.string(from: day)) { day = cal.date(byAdding: .day, value: -1, to: day) ?? day }
        for _ in 0..<400 {
            let key = DateFormatter.ymd.string(from: day)
            if r.days.contains(cal.component(.weekday, from: day)) {
                guard done.contains(key) else { break }
                n += 1
            }
            day = cal.date(byAdding: .day, value: -1, to: day) ?? day
        }
        return n
    }
}

extension Engine {
    /// Today's habits, in the order you made them, with their streaks.
    var habitsToday: [(todo: Todo, routine: Routine, streak: Int)] {
        let hist = habitHistory
        return todos.filter(\.isHabit).compactMap { t in
            guard let r = routines.first(where: { $0.id == t.ref }) else { return nil }
            return (t, r, Habits.streak(r, done: hist[r.id] ?? []))
        }
    }

    /// A new daily habit ("typing practice 15"): every day, any time, on today's plan from now on.
    func addHabit(_ text: String) {
        guard let p = PlanParser.parse(text).first else { return }
        // Already a habit by that name: typing it again with a length changes the length.
        if let r = routines.first(where: { $0.isHabit && $0.task.caseInsensitiveCompare(p.task) == .orderedSame }) {
            if let m = p.minutes { setHabitMinutes(r.id, m) } else { showPlanNote("\(r.task) is already a daily habit") }
            return
        }
        let r = Routine(id: Todo.newId(), task: p.task, minutes: min(max(p.minutes ?? 15, 5), 240), start: p.start ?? "", days: Array(1...7),
                        apps: TaskMatch.apps(for: p.task, cfg: cfg).apps, habit: true)
        saveRoutines(routines + [r])
        var d = TodoDoc.load(); d.addRoutines(routines); d.save(); reloadTodos()
        showPlanNote("New daily habit: \(r.task) · \(r.minutes) min" + (clockLabel(r.start).isEmpty ? "" : " at " + clockLabel(r.start)))
    }

    /// A habit's length: the habit, and today's (and the rest of the week's) unstarted copies of it.
    func setHabitMinutes(_ id: String, _ minutes: Int) {
        var list = routines
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].minutes = min(max(minutes, 5), 240)
        saveRoutines(list)
        var d = TodoDoc.load()
        for day in PlanDay.week { d.edit(day) { l in for j in l.indices where l[j].ref == id && !l[j].isDone && (l[j].spent ?? 0) == 0 { l[j].minutes = list[i].minutes } } }
        d.save(); reloadTodos()
        showPlanNote("\(list[i].task): \(list[i].minutes) min a day")
    }

    func deleteHabit(_ id: String) {
        deleteRoutine(id)
        var d = TodoDoc.load()
        for day in PlanDay.week { d.edit(day) { $0.removeAll { $0.ref == id && !$0.isDone } } }
        d.save(); reloadTodos()
    }
}
