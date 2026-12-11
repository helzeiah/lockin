import Foundation

/// The running to-do list: adding and finishing tasks, putting them on a day's plan, nudges when something's due, and
/// the questions lockin asks about each task.
extension Engine {
    /// Changes the list on disk and here.
    func editList(_ change: (inout [ListTask]) -> Void) {
        var d = TaskListDoc.load()
        let before = WeekPlanner.signature(d.tasks)
        change(&d.tasks)
        d.save(); listTasks = d.tasks
        // A deadline, length or finish changed: the week is planned again (the week planner owns its own sessions only).
        if WeekPlanner.signature(d.tasks) != before { scheduleWeekPlan() }
    }

    /// Sessions ticked off or taken back elsewhere (the AI planner) count the same as by hand (see TaskList.tick), each
    /// once: a list task remembers what each of its sessions counted (`credited`), so a task you opened again isn't
    /// finished again by a session that was already ticked off. The first look after launch adds no minutes for what's
    /// already ticked off, since an earlier version may have counted them.
    func syncListFromPlan(_ d: TodoDoc) {
        var list = TaskListDoc.load()   // also picks up yesterday's leftovers, which the rollover just added
        let signature = WeekPlanner.signature(list.tasks), first = !Engine.listSynced
        Engine.listSynced = true
        var plan = d, changed = false, dropped = false
        for (_, s) in d.week {
            guard let tid = s.task_id, let i = list.tasks.firstIndex(where: { $0.id == tid }) else { continue }
            let counted = list.tasks[i].credited?[s.id] != nil
            if s.isDone, !counted {
                dropped = TaskList.tick(s, done: true, minutes: first ? 0 : s.left, tasks: &list.tasks, plan: &plan, keep: block?.todoId) || dropped
                changed = true
            } else if !s.isDone, counted {
                TaskList.tick(s, done: false, minutes: 0, tasks: &list.tasks, plan: &plan, keep: block?.todoId)
                changed = true
            }
        }
        if changed { list.save() }
        listTasks = list.tasks
        if dropped { plan.save(); todos = plan.items; tomorrow = plan.tomorrow ?? []; later = plan.later ?? [:] }
        if WeekPlanner.signature(list.tasks) != signature { scheduleWeekPlan() }
    }
    private static var listSynced = false

    /// A session of a list task ticked off or taken back here (see TaskList.tick), `minutes` counting as worked.
    func tickList(_ s: Todo, done: Bool, minutes: Int) {
        guard s.task_id != nil else { return }
        var plan = TodoDoc.load(), dropped = false
        editList { dropped = TaskList.tick(s, done: done, minutes: minutes, tasks: &$0, plan: &plan, keep: block?.todoId) }
        if dropped { plan.save() }
    }

    /// Adds what you typed or pasted (see TaskList.parse), newest on top, with `effort` where you didn't type one.
    /// Returns the new tasks.
    @discardableResult func addListTasks(_ text: String, effort: Int? = nil) -> [ListTask] {
        let new = TaskList.parse(text).map { t in
            var t = t
            t.effort = t.effort ?? effort
            if t.minutes == nil { t.minutes = Estimate.minutes(t.title, notes: t.notes ?? ""); t.estimated = true }   // until the AI's is in
            return t
        }
        if !new.isEmpty { editList { $0.insert(contentsOf: new, at: 0) }; breakDownNext() }
        return new
    }

    func updateListTask(_ id: String, _ change: (inout ListTask) -> Void) {
        editList { list in if let i = list.firstIndex(where: { $0.id == id }) { change(&list[i]) } }
    }

    func deleteListTask(_ id: String) { editList { $0.removeAll { $0.id == id } } }

    /// Finishing a task, or taking that back. Finished, its open sessions come off the plan, every day this week (not
    /// the running one; `plan: false` leaves them). Taken back, nothing else changes: what you worked on it still counts,
    /// and sessions you ticked off stay ticked off.
    func setListDone(_ id: String, _ done: Bool, plan: Bool = true) {
        updateListTask(id) { $0.done = done ? today() : nil }
        guard done, plan else { return }
        var d = TodoDoc.load()
        if TaskList.dropOpen(id, from: &d, keep: block?.todoId) { d.save(); reloadTodos() }
    }

    /// The list tasks already planned, for planning `day`: an open session of it anywhere this week, other than the week
    /// planner's on other days (planning it for `day` is one more sitting before those). A session already ticked off
    /// doesn't count: there's more to do or the task would be finished.
    func plannedTasks(for day: PlanDay) -> Set<String> {
        Set(PlanDay.week.flatMap { d in list(d).filter { !$0.isDone && (!$0.isAuto || d == day) } }.compactMap(\.task_id))
    }

    /// Puts list tasks on a day's plan, one sitting each (see ListTask.sitting), then arranges the day (see arrangeDay):
    /// today's get the soonest open time. One that's already planned (see plannedTasks) is passed over. Their apps come
    /// from their words, the same as anything you type in.
    func planFromList(_ tasks: [ListTask], day: PlanDay) {
        let planned = plannedTasks(for: day)
        let fresh = tasks.filter { !$0.isDone && !planned.contains($0.id) }
        let already = tasks.filter { !$0.isDone && planned.contains($0.id) }
        guard !fresh.isEmpty else {
            if let t = already.first { showPlanNote(already.count == 1 ? "\u{201C}\(t.title)\u{201D} is already on your plan" : "They're already on your plan") }
            return
        }
        let cfg = self.cfg
        planning = true
        Task.detached(priority: .userInitiated) {
            let history = TaskMatch.history()
            // Today's start as "00:00" so arrangeDay times them after what's planned (see TodoDoc.retimed); one that
            // doesn't fit, or a night after midnight when nothing gets timed, is left for any time.
            let added = fresh.map { t -> Todo in
                let match = TaskMatch.apps(for: t.title, cfg: cfg, history: history)
                return Todo(id: Todo.newId(), task: t.title, block: match.rule ?? "", minutes: t.sitting, start: day == .today ? "00:00" : "",
                            apps: match.apps, task_id: t.id, effort: t.effort)
            }
            await MainActor.run {
                var d = TodoDoc.load()
                d.edit(day) { $0 += added }
                d.save(); self.reloadTodos()
                self.arrangeDay(day)   // fits them to the day's energy
                let ids = Set(added.map(\.id))
                func placeholder(_ t: Todo) -> Bool { ids.contains(t.id) && t.start == "00:00" }
                var after = TodoDoc.load()
                if after.list(day).contains(where: placeholder) {
                    after.edit(day) { for i in $0.indices where placeholder($0[i]) { $0[i].start = "" } }
                    after.save(); self.reloadTodos()
                }
                self.planning = false
                self.showPlanNote("Added \(fresh.count) from your to-do list" + (day == .today ? "" : " to \(day.phrase)")
                                  + (already.isEmpty ? "" : " · \(already.count) already planned"))
            }
        }
    }

    /// Builds a day around how much you can commit to: sessions cut to the day's level (`recut` also joins up pieces
    /// you haven't started, for a new level), then the most time-sensitive, hardest and longest first while you're
    /// fresh, easier ones as the day goes on. Today they're timed one after another from now, around your calendar,
    /// breaks and finish time; times you set yourself and repeats stay put. Tomorrow's are just put in that order.
    /// `reorder: false` (after the AI plans) only cuts to the level: the AI's order and times stay, pieces follow
    /// the piece before them.
    func arrangeDay(_ day: PlanDay, recut: Bool = false, reorder: Bool = true) {
        var d = TodoDoc.load()
        var list = d.list(day)
        let keep = day == .today ? block?.todoId : nil
        let level = level(day)
        list = recut && level != nil ? TodoDoc.recut(list, level!, keep: keep) : TodoDoc.fit(list, level, keep: keep, sweet: cfg.sweet_spot ?? true)
        if reorder {
            let due = Dictionary(listTasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let offset = day.offset
            // Urgency is the last day there's time for it (a test's is the day before), counted from this day.
            let base = day.date()
            list = TodoDoc.prioritized(list, easyFirst: level == .small) { t in
                t.task_id.flatMap { due[$0]?.lastWorkDay }.flatMap { Calendar.current.dateComponents([.day], from: base, to: $0).day }
            }
            _ = offset
        }
        if day == .today, Calendar.current.isDate(Stats.day(of: Date()), inSameDayAs: Date()) {
            let (now, busy, end) = bounds(.today)
            list = TodoDoc.retimed(list, from: planAnchor, busy: busy, dayEnd: end, now: now, keep: keep, breakAfter: cfg.breakAfter, pack: reorder)
        }
        d.edit(day) { $0 = list }
        d.save(); reloadTodos()
    }

    // MARK: the smallest step

    /// The one smallest thing you could do on a task right now, under 5 minutes. With the AI planner on, the AI writes
    /// it from the task, its steps and how far you've got; otherwise (or if the AI can't) it's the task's first step.
    func smallestStep(task: String, taskId: String?, spent: Int) async -> String {
        let lt = taskId.flatMap { id in listTasks.first { $0.id == id } }
        let fallback = (lt?.first_step).flatMap { $0.isEmpty ? nil : $0 } ?? "Open what you need for \u{201C}\(task)\u{201D} and spend two minutes on the very first bit"
        guard cfg.aiOn else { return fallback }
        let info: [String: Any] = ["task": task, "details": lt?.details ?? "", "spent": spent, "steps": (lt?.steps ?? []).map(\.task)]
        guard let input = (try? JSONSerialization.data(withJSONObject: info)).flatMap({ String(data: $0, encoding: .utf8) }) else { return fallback }
        let apple = cfg.ai?.provider == "apple"
        let step: String? = await Task.detached(priority: .userInitiated) {
            if apple {   // Apple Intelligence runs in the app; the helper writes the prompt
                let p = (try? JSONSerialization.jsonObject(with: Data(runCoach(["tprompt"], input: input).utf8))) as? [String: Any]
                guard let prompt = p?["prompt"] as? String else { return nil }
                return (try? await AppleAI.questions(prompt: prompt))?.first
            }
            let o = (try? JSONSerialization.jsonObject(with: Data(runCoach(["tiny"], input: input).utf8))) as? [String: Any]
            return o?["step"] as? String
        }.value
        return step.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? fallback
    }

    // MARK: the AI's breakdown

    /// With the AI planner on, every open task gets broken down once, in the background, one at a time: 5-15 minute
    /// steps, its first step, and a generous length (the AI's realistic total × Estimate.generosity, unless you set
    /// one). Runs after a task is added and every minute until the list is done.
    func breakDownNext() {
        guard cfg.aiOn, breakingDown == nil,
              let t = listTasks.first(where: { !$0.isDone && $0.steps == nil && !($0.skipped ?? false) }) else { return }
        breakingDown = t.id
        let cfg = self.cfg
        Task.detached(priority: .utility) {
            let steps = await Engine.aiBreakdown(t, cfg: cfg)
            await MainActor.run {
                self.breakingDown = nil
                self.updateListTask(t.id) { x in
                    x.steps = steps   // [] when the AI couldn't: tried, so it isn't asked again and again
                    guard !steps.isEmpty else { return }
                    if (x.first_step ?? "").isEmpty { x.first_step = steps[0].task }
                    if x.minutes == nil || x.estimated == true {
                        x.minutes = Estimate.padded(steps.reduce(0) { $0 + $1.minutes }); x.estimated = true
                    }
                }
                self.breakDownNext()
            }
        }
    }

    /// The AI's steps for a task, 5-15 minutes each, covering all of it ([] if it can't).
    nonisolated static func aiBreakdown(_ t: ListTask, cfg: Config) async -> [ListTask.Step] {
        var items: [[String: Any]] = []
        if cfg.ai?.provider == "apple" {   // Apple Intelligence runs in the app; the helper writes the prompt
            let p = (try? JSONSerialization.jsonObject(with: Data(runCoach(["bprompt", t.id]).utf8))) as? [String: Any]
            guard let prompt = p?["prompt"] as? String, let answer = try? await AppleAI.plan(prompt: prompt) else { return [] }
            items = ((try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        } else {
            items = ((try? JSONSerialization.jsonObject(with: Data(runCoach(["breakdown", t.id]).utf8))) as? [String: Any])?["steps"] as? [[String: Any]] ?? []
        }
        return items.prefix(40).compactMap { s in
            let name = String((s["task"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120))
            let m = (s["minutes"] as? Int) ?? Int(s["minutes"] as? Double ?? 10)
            return name.isEmpty ? nil : ListTask.Step(task: name, minutes: min(max(m, 5), 20))
        }
    }

    /// Builds the day from your to-do list: its free time (see freeMinutes) filled with the most important tasks, then
    /// cut to the day's level and arranged hardest first. With the AI planner on, the AI makes the plan from the list.
    func fillFromList(_ day: PlanDay) {
        if cfg.aiOn && cfg.ai?.provider != "apple" && !day.isLater {   // Apple Intelligence: the planner below does it better
            sendToPlanner("Plan \(day == .today ? "the rest of today" : "tomorrow") from my to-do list: fill the free time with what matters most, hardest first.", day: day)
            return
        }
        let cap = level(day) == .small ? Commitment.lowCap : ListTask.maxSitting   // what arrangeDay will cut each to
        let picks = TaskList.fill(listTasks, planned: plannedTasks(for: day), minutes: freeMinutes(day), breakAfter: cfg.breakAfter, cap: cap)
        if picks.isEmpty {
            showPlanNote(listTasks.contains { !$0.isDone } ? "Your day's already full" : "Your to-do list is empty")
            return
        }
        planFromList(picks, day: day)
    }

    /// The minutes a day still has for more sessions: from now (tomorrow: the start of your active hours) to your
    /// finish time, less calendar events, breaks, and what's already planned with its breaks.
    func freeMinutes(_ day: PlanDay) -> Int {
        let (now, busy, end) = bounds(day)
        let first = (cfg.active_hours ?? [8, 23])[0]
        let start = day == .today ? planAnchor : (Calendar.current.date(bySettingHour: first, minute: 0, second: 0, of: now) ?? now)
        guard end > start else { return 0 }
        var free = Engine.freeMinutes(from: start, to: end, busy: busy)
        for t in list(day) where !t.isDone && t.id != block?.todoId { free -= Double(t.left + cfg.breakAfter(t.left)) }
        return max(0, Int(free))
    }

    /// The minutes from `start` to `end` outside `busy`: time two events overlap on is only taken once.
    nonisolated static func freeMinutes(from start: Date, to end: Date, busy: [(Date, Date)]) -> Double {
        var free = 0.0, cursor = start
        for (a, b) in busy.map({ (max($0.0, start), min($0.1, end)) }).filter({ $0.0 < $0.1 }).sorted(by: { $0.0 < $1.0 }) {
            if a > cursor { free += a.timeIntervalSince(cursor) }
            cursor = max(cursor, b)
        }
        return (free + max(0, end.timeIntervalSince(cursor))) / 60
    }

    /// Locks in on a list task right now: its session on today's plan, else a new one starting now, one sitting long
    /// (see ListTask.sitting) and cut to the day's energy.
    func startFromList(_ t: ListTask) {
        if let p = todos.first(where: { $0.task_id == t.id && !$0.isDone }) { startTodo(p); return }
        let match = TaskMatch.apps(for: t.title, cfg: cfg)
        let sitting = Todo(id: Todo.newId(), task: t.title, block: match.rule ?? "", minutes: t.sitting, start: hhmm(Date()),
                           apps: match.apps, task_id: t.id, effort: t.effort)
        let item = TodoDoc.fit([sitting], level(.today), sweet: cfg.sweet_spot ?? true).first ?? sitting
        var d = TodoDoc.load()
        d.items.append(item); d.sortItems(); d.save(); reloadTodos()
        startTodo(item)
    }

    /// Once a day for each task that's due: today (or overdue) and not on today's plan, or in the evening, due
    /// tomorrow and not on tomorrow's. Only after the morning screen, between sessions, while you're at the Mac.
    func dueNudge() {
        guard block == nil, card == nil, !gateShown, Detect.idleSeconds() < 120, AppState.load().plan_shown == today() else { return }
        let h = Calendar.current.component(.hour, from: Date()), hours = cfg.active_hours ?? [8, 23]
        guard h >= hours[0], h < hours[1] else { return }
        let key = "dueNudged-" + today()
        var nudged = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        guard let n = TaskList.nudge(listTasks, today: Set(todos.compactMap(\.task_id)), tomorrow: Set(tomorrow.compactMap(\.task_id)),
                                     nudged: nudged) else { return }
        nudged.insert(n.task.id); UserDefaults.standard.set(Array(nudged), forKey: key)
        let t = n.task, len = t.minutes.map { " · \(fmtMinutes($0))" } ?? ""
        play("Purr", volume: 0.3)
        if n.tomorrow {
            show(Card(icon: "calendar.badge.exclamationmark", tint: "orange", title: t.title, subtitle: "Due tomorrow, not on tomorrow's plan yet\(len)",
                      buttons: [CardButton(label: "Later", action: .dismiss),
                                CardButton(label: "Plan for tomorrow", action: .planListTaskTomorrow(t.id), primary: true)]), close: 30)
        } else {
            show(Card(icon: "exclamationmark.circle.fill", tint: (t.daysLeft() ?? 0) < 0 ? "red" : "orange", title: t.title,
                      subtitle: "\(t.dueLabel()), not on today's plan yet\(len)",
                      buttons: [CardButton(label: "Later", action: .dismiss), CardButton(label: "Plan it", action: .planListTask(t.id)),
                                CardButton(label: "Lock in now", action: .startListTask(t.id), primary: true)]), close: 30)
        }
    }
}
