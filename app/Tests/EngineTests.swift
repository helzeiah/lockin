// Logic tests for the app itself, run headless against a temporary data folder (nothing is shown on screen).
// ./app/test.sh compiles them with the app's sources.
import AppKit
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}
func ymd(_ d: Date) -> String { DateFormatter.ymd.string(from: d) }
func json(_ obj: Any) -> Data { try! JSONSerialization.data(withJSONObject: obj) }
func readLog() -> [[String: Any]] {
    ((try? String(contentsOf: Paths.log, encoding: .utf8)) ?? "").split(separator: "\n")
        .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
}

@main
struct EngineTests {
    @MainActor static func main() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lockin-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        setenv("LOCKIN_DATA", dir.path, 1)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cal = Calendar.current
        let todayD = Stats.day(of: Date())
        let weekday = cal.component(.weekday, from: todayD)
        try! json([
            "distractions": ["apps": ["Steam"], "sites": ["youtube.com"]], "block_sites": ["youtube.com"],
            "lockin_apps": ["Xcode", "Safari"], "sounds": false,
            "blocks": [["name": "LeetCode / OA", "minutes": 45, "apps": ["Safari", "CLion"], "sites": ["leetcode.com"]],
                       ["name": "Co-op (Acme)", "minutes": 90, "apps": ["iTerm2", "Dia"], "projects": ["acme"]]],
            "routines": [["id": "r1", "task": "Morning review", "minutes": 20, "start": "08:00", "days": [weekday]]],
        ]).write(to: Paths.config)

        // Plan files written by other tools (or older versions) can leave fields out; they still load.
        let partial = #"{"date": "\#(today())", "items": [{"id": "a", "task": "No block field", "minutes": 30}]}"#
        let doc = try? JSONDecoder().decode(TodoDoc.self, from: Data(partial.utf8))
        check(doc?.items.first?.block == "" && doc?.items.first?.start == "", "decodes a to-do with missing fields")

        // Rollover: yesterday's leftovers go to the to-do list, tomorrow's plan becomes today's, repeats get added.
        let yesterday = ymd(cal.date(byAdding: .day, value: -1, to: todayD)!)
        try! json(["date": yesterday,
                   "items": [["id": "u", "task": "Unfinished", "minutes": 30], ["id": "d", "task": "Done", "minutes": 30, "done": true],
                             ["id": "x", "task": "Morning review", "minutes": 20, "source": "routine", "ref": "r1"]],
                   "tomorrow": [["id": "t", "task": "Planned last night", "minutes": 45, "start": "10:00"]]]).write(to: Paths.todos)
        var d = TodoDoc.load()
        check(d.date == today(), "rollover sets today's date")
        check(d.items.map(\.task).sorted() == ["Morning review", "Planned last night"], "tomorrow + repeat become today: \(d.items.map(\.task))")
        check(TaskListDoc.load().tasks.map(\.title) == ["Unfinished"] && (d.backlog ?? []).isEmpty, "unfinished goes to the to-do list, repeats and done items don't: \(TaskListDoc.load().tasks.map(\.title))")
        check(d.tomorrow?.isEmpty ?? true, "tomorrow is emptied")

        // Away for a few days: that old "tomorrow" lands on the to-do list instead of today.
        let longAgo = ymd(cal.date(byAdding: .day, value: -4, to: todayD)!)
        try! json(["date": longAgo, "items": [], "tomorrow": [["id": "t", "task": "Stale plan", "minutes": 45, "start": "10:00"]]]).write(to: Paths.todos)
        d = TodoDoc.load()
        check(!d.items.contains { $0.task == "Stale plan" } && TaskListDoc.load().tasks.contains { $0.title == "Stale plan" }, "a stale tomorrow goes to the to-do list")

        // An unreadable plan file is kept, not overwritten silently.
        try! Data("{not json".utf8).write(to: Paths.todos)
        _ = TodoDoc.load()
        check(FileManager.default.fileExists(atPath: dir.appendingPathComponent("todos.unreadable.json").path), "keeps a copy of an unreadable plan")

        // Word matching.
        let cfg = Config.load()!
        check(TaskMatch.words("Co-op (Acme)").contains("coop"), "hyphenated words count joined")
        check(!TaskMatch.words("Co-op").contains("op"), "short parts of hyphenated words don't count")
        check(TaskMatch.rule(for: "co-op: finish the web UI", in: cfg.blocks)?.name == "Co-op (Acme)", "matches a rule by its words")
        check(TaskMatch.rule(for: "OA practice", in: cfg.blocks)?.name == "LeetCode / OA", "short standalone words still match")
        check(TaskMatch.rule(for: "op amp lab", in: cfg.blocks) == nil, "no false match on a fragment")
        check(TaskMatch.apps(for: "leetcode mediums", cfg: cfg, history: []).apps == ["Safari", "CLion"], "a rule's apps")
        let past = [TaskMatch.Past(task: "Write the essay intro", apps: ["Pages"])]
        check(TaskMatch.apps(for: "essay conclusion", cfg: cfg, history: past).apps == ["Pages"], "learned from a similar past task")
        check(TaskMatch.apps(for: "groceries", cfg: cfg, history: past).apps == ["Xcode", "Safari"], "falls back to lock-in apps")

        // Sessions: only the session's apps; a rule brings its Claude folders.
        let e = Engine.shared
        e.reloadConfig(); e.reloadTodos()
        e.startSession(task: "Co-op standup notes", minutes: 30)
        check(e.block?.rule == "Co-op (Acme)" && e.block?.apps == ["iTerm2", "Dia"], "session takes the rule's apps")
        check(e.preset?.strict == true && e.preset?.terminal_ok == true && e.preset?.any_claude == false, "allowlist with folder rule")
        check(readLog().last { $0["type"] as? String == "block_start" }?["apps"] as? [String] == ["iTerm2", "Dia"], "block_start logs the apps")
        check(readLog().last?["type"] as? String == "gate_passed", "starting a session counts as starting the day")
        e.stopBlock(completed: false, silent: true)
        check(e.block == nil && readLog().last?["how"] as? String == "stopped", "ending early is logged")
        e.startSession(task: nil, minutes: 25, apps: ["Xcode"])
        check(e.preset?.any_claude == false && e.preset?.terminal_ok == false, "no terminal unless it's one of the apps")
        e.stopBlock(completed: true, silent: true)
        check(readLog().last?["completed"] as? Bool == true, "a finished session is logged as kept")

        // Planning today and tomorrow, moving between them.
        e.addTodo(task: "Tomorrow thing", minutes: 30, start: "09:00", day: .tomorrow)
        check(e.tomorrow.map(\.task) == ["Tomorrow thing"], "adds to tomorrow")
        e.move(e.tomorrow[0].id, to: .today)
        check(e.todos.contains { $0.task == "Tomorrow thing" } && e.tomorrow.isEmpty, "moves to today")

        // Repeats survive a settings save (settings re-read the file before writing).
        let settings = SettingsModel()
        let t = e.todos.first { $0.task == "Tomorrow thing" }!
        e.setRepeat(t, days: [2, 3, 4, 5, 6])
        settings.statsGoal = 40
        settings.save(includeKey: false)
        let after = Config.load()!
        check(after.routines?.contains { $0.task == "Tomorrow thing" && $0.days == [2, 3, 4, 5, 6] } == true, "repeat saved and kept")
        check(after.stats_goal == 40, "settings saved")

        // The morning screen: skipping is on the record.
        e.passGate(how: "skip", reason: "travel day")
        check(AppState.load().plan_shown == today(), "gate marked passed for today")
        check(readLog().last?["type"] as? String == "gate_skipped" && readLog().last?["reason"] as? String == "travel day", "skip and reason logged")

        // Stats count kept vs. ended early.
        let st = Stats.load()
        check(st.keptCount(Stats.today) == 1 && st.ended(Stats.today) == 2 && st.skips[Stats.today] == 1, "stats: 1 kept, 2 ended, 1 skip")

        // Typed edits without AI.
        e.clearDay(.today)
        e.addTodo(task: "LeetCode mediums", minutes: 45, start: "09:00")
        e.addTodo(task: "Write the essay intro", minutes: 30, start: "10:00")
        e.addTodo(task: "Reply to emails", minutes: 20, start: "")
        e.applyTyped("done leetcode", day: .today)
        check(e.todos.first { $0.task == "LeetCode mediums" }?.isDone == true, "done leetcode marks it done")
        e.applyTyped("essay at 23:30", day: .today)
        check(e.todos.first { $0.task == "Write the essay intro" }?.start == "23:30", "essay at a time moves it, no new task")
        check(e.todos.count == 3, "no duplicate added for a move: \(e.todos.map(\.task))")
        e.applyTyped("push emails to tomorrow", day: .today)
        check(e.tomorrow.contains { $0.task == "Reply to emails" } && !e.todos.contains { $0.task == "Reply to emails" }, "moves to tomorrow")
        e.applyTyped("make essay 60 min", day: .today)
        check(e.todos.first { $0.task == "Write the essay intro" }?.minutes == 60, "resizes")
        e.applyTyped("gym 60 at 23:00, remove essay", day: .today)
        while e.planning { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }   // new tasks land in the background
        check(e.todos.contains { $0.task == "gym" } && !e.todos.contains { $0.task == "Write the essay intro" }, "adds and removes in one line")
        check(e.planNote?.contains("Removed") == true, "says what it did")
        e.addTodo(task: "Problem set", minutes: 30, start: "")
        let moved = e.reflow(from: "22:00", day: .today)
        check(moved == 2 && e.todos.first { $0.task == "gym" }?.start == "22:00", "re-times what's left from a time")

        // Rewards: only signed, active work earns XP; edited lines earn nothing.
        func signed(_ fields: [String: Any]) -> [String: Any] { var f = fields; f["sig"] = Integrity.sign(f); return f }
        let ts = logTimestamp(Calendar.current.date(byAdding: .hour, value: 12, to: Stats.today)!)   // midday of today's plan day, whatever time the test runs
        let real = signed(["type": "block_end", "ts": ts, "task": "Essay", "planned_min": 50, "focused_min": 50, "active_min": 50,
                           "offline_min": 0, "completed": true])
        let idle = signed(["type": "block_end", "ts": ts, "task": "Fake", "planned_min": 60, "focused_min": 2, "active_min": 2,
                           "offline_min": 0, "completed": true])
        var forged = real; forged["active_min"] = 500; forged["focused_min"] = 500
        let lines = [real, idle, forged].map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
        try! (lines.joined(separator: "\n") + "\n").write(to: Paths.log, atomically: true, encoding: .utf8)
        let r = Rewards.load(goal: 25)
        check(r.xp == 50 + 10 + 25, "XP: 50 active + finish bonus + day bonus (nothing for an idle session, forged line ignored): \(r.xp)")
        check(r.badges.first { $0.id == "first" }?.earned != nil, "first lock-in badge from the real session")
        check(Stats.load().todayMinutes == 52, "stats ignore the edited line: \(Stats.load().todayMinutes)")
        check(Integrity.valid(real) && !Integrity.valid(forged), "signature catches an edit")
        check(Rewards.levelStart(2) == 80 && Rewards.levelStart(3) == 240, "level curve")
        var big = Rewards(); big.xp = 800
        check(big.level == 5 && big.title == "Locked In", "level 5 at 800 XP")

        // Skins: only what your level unlocked can be equipped.
        Skin.noteLevel(1)
        UserDefaults.standard.set("vault", forKey: "skin")
        check(Skin.current.id == "green", "a locked skin falls back to the default")
        Skin.noteLevel(14)
        check(Skin.current.id == "vault", "an unlocked skin applies once equipped")
        UserDefaults.standard.removeObject(forKey: "skin"); UserDefaults.standard.removeObject(forKey: "rewardLevel")

        // After a session its card shows what it earned (85 XP so far, today already counts); crossing 240 makes it
        // the level-up card.
        e.startSession(task: "Essay draft", minutes: 160, apps: ["Pages"])
        e.block?.started -= 160 * 60; e.block?.activeSeconds = 160 * 60
        e.stopBlock(completed: true)
        let gain = e.card?.xp
        check(gain?.from == 85 && gain?.to == 255 && gain?.parts == ["160 min on task", "+10 finished"], "card XP: \(String(describing: gain))")
        check(gain?.levelUp == true && e.card?.icon == "emblem:3", "crossing a level shows the level-up card")
        e.card = nil
        UserDefaults.standard.removeObject(forKey: "rewardLevel")

        // The plan follows the day: late starts push what's next, finishing early pulls the queue up to the first gap,
        // and calendar events, repeats and times you set yourself stay put.
        do {
            let day = cal.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
            func at(_ s: String) -> Date { parseHHMM(s, on: day)! }
            func todo(_ id: String, _ start: String, _ min: Int, pinned: Bool? = nil, source: String? = nil) -> Todo {
                Todo(id: id, task: id, minutes: min, start: start, source: source, pinned: pinned)
            }
            func starts(_ l: [Todo]) -> [String] { l.map { $0.start ?? "" } }
            let end = at("23:30")
            let plan = [todo("a", "09:00", 45), todo("b", "09:50", 30), todo("c", "14:00", 60)]

            // Started 20 minutes late: b moves back, c's gap absorbs it.
            var r = TodoDoc.retimed(plan, from: at("10:05"), busy: [], dayEnd: end, now: at("09:20"), keep: "a")
            check(starts(r) == ["09:00", "10:05", "14:00"], "late start pushes the next one only: \(starts(r))")

            // Finished a at 9:30 instead of 9:45: b (right behind it) moves up, c (after a real gap) stays.
            var finished = plan; finished[0].done = true
            r = TodoDoc.retimed(finished, from: at("09:35"), busy: [], dayEnd: end, now: at("09:30"), freed: (at("09:00"), at("09:45")))
            check(starts(r) == ["09:00", "09:35", "14:00"], "finishing early pulls the queue up to the first gap: \(starts(r))")

            // A calendar event sits in the way: the session goes after it.
            r = TodoDoc.retimed(plan, from: at("10:05"), busy: [(at("10:00"), at("11:00"))], dayEnd: end, now: at("09:20"), keep: "a")
            check(starts(r)[1] == "11:00", "flows around calendar events: \(starts(r))")

            // Missed starts slide to now; a repeat and a pinned time ahead keep their time, and the rest flows around them.
            let busy = [todo("a", "08:00", 30), todo("r", "09:30", 30, source: "routine"), todo("p", "10:15", 30, pinned: true), todo("b", "08:40", 60)]
            r = TodoDoc.retimed(busy, from: at("09:00"), busy: [], dayEnd: end, now: at("09:00"))
            check(starts(r) == ["09:00", "09:30", "10:15", "10:50"], "missed sessions slide around fixed ones: \(starts(r))")

            // A pinned time that already went by moves like any other.
            r = TodoDoc.retimed([todo("p", "08:00", 30, pinned: true)], from: at("09:00"), busy: [], dayEnd: end, now: at("09:00"))
            check(r[0].start == "09:00" && r[0].pinned == nil, "a missed pinned time slides and unpins")

            // Ended a early: what's left of it goes after the others.
            r = TodoDoc.retimed(plan, from: at("09:25"), busy: [], dayEnd: end, now: at("09:20"), freed: (at("09:00"), at("09:45")), last: "a")
            check(starts(r) == ["15:05", "09:25", "14:00"], "an unfinished session goes to the back: \(starts(r))")

            // Nothing fits before the end of the day: it loses its time; done and untimed ones aren't touched.
            r = TodoDoc.retimed([todo("x", "09:00", 60), Todo(id: "d", task: "d", minutes: 30, start: "08:00", done: true), todo("u", "", 30)],
                                from: at("09:00"), busy: [], dayEnd: at("09:30"), now: at("09:00"))
            check(starts(r) == ["", "08:00", ""], "overflow loses its time; done and untimed stay: \(starts(r))")
        }

        // Breaks and a finish time: tomorrow's answer moves with the plan at rollover, and sessions fit inside it.
        try! json(["date": ymd(cal.date(byAdding: .day, value: -1, to: todayD)!), "items": [],
                   "tomorrow": [["id": "t", "task": "Planned last night", "minutes": 45, "start": "10:00"]],
                   "tomorrow_shape": ["breaks": [["start": "12:30", "minutes": 60]], "finish": "18:00"]]).write(to: Paths.todos)
        d = TodoDoc.load()
        check(d.shape?.finish == "18:00" && d.shape?.breaks.first?.start == "12:30" && d.tomorrow_shape == nil, "tomorrow's breaks become today's")
        try! json(["date": today(), "items": [],
                   "tomorrow": [["id": "a", "task": "Long one", "minutes": 60, "start": "12:00"],
                                ["id": "b", "task": "Short one", "minutes": 30, "start": "13:05"]]]).write(to: Paths.todos)
        e.reloadTodos()
        e.setShape(DayShape(breaks: [.init(start: "12:30", minutes: 60)], finish: "14:00"), day: .tomorrow)
        let fitted = TodoDoc.load().tomorrow ?? []
        check(fitted.first { $0.id == "a" }?.start == "" && fitted.first { $0.id == "b" }?.start == "13:30",
              "sessions move past the break and lose their time past the finish: \(fitted.map { $0.start ?? "" })")
        check(e.tomorrowShape?.finish == "14:00" && DayShape.last?.finish == "14:00", "the answer is saved and remembered")
        check(e.planNote?.contains("won't fit before") == true, "says what didn't fit: \(e.planNote ?? "")")
        check(DayShape(breaks: [.init(start: "12:30", minutes: 60)], finish: "18:00").summary.contains("for 1"), "summary line")
        UserDefaults.standard.removeObject(forKey: "lastDayShape")
        try! json(["date": today(), "items": []]).write(to: Paths.todos)
        e.reloadTodos()

        // The to-do list: typing a task in, ranking, suggestions, nudges, and finishing it from the plan.
        do {
            let base = Stats.day(of: Date())
            func day(_ n: Int) -> String { ymd(cal.date(byAdding: .day, value: n, to: base)!) }
            let typed = TaskList.parse("* sell fridge due tomorrow 30m\n  post it on marketplace\npolicy memo by 12/5 1.5h\nclean up drive", now: Date())
            check(typed.count == 3, "one task per line, indented lines are notes: \(typed.map(\.title))")
            check(typed[0].title == "sell fridge" && typed[0].isStarred && typed[0].minutes == 30 && typed[0].due == day(1)
                  && typed[0].notes == "post it on marketplace", "parses star, length, due date and notes: \(typed[0])")
            check(typed[1].title == "policy memo" && typed[1].minutes == 90 && typed[1].due?.hasSuffix("-12-05") == true, "by 12/5 and 1.5h")
            check(typed[2].due == nil && typed[2].minutes == nil && typed[2].openQuestions == [.due], "a bare task only gets asked when it's due")
            // Lengths are estimated generously (× 1.75, in 5s), never asked; one you type wins.
            check(Estimate.padded(60) == 105 && Estimate.padded(15) == 30, "padding: \(Estimate.padded(60))")
            check(Estimate.minutes("course registration") == 30 && Estimate.minutes("review chem 110 pset") == 160
                  && Estimate.minutes("if time, review chem 30 lectures 11,12,13,14") == 210, "estimates from the words")
            check(Estimate.minutes("final econ exam study: lecture 15 onwards") == 265, "an exam is a big one: \(Estimate.minutes("final econ exam study: lecture 15 onwards"))")
            check(typed[2].length == Estimate.minutes("clean up drive"), "no length: the estimate")
            check(typed[0].estimated == false, "a typed length isn't an estimate")
            check(TaskList.parseLine("stand by the door")?.title == "stand by the door", "\"by\" without a date stays in the title")
            if let fri = TaskList.dueDate("fri") { check(cal.component(.weekday, from: fri) == 6 && fri >= base, "fri is this coming Friday") }

            func task(_ id: String, due: Int? = nil, star: Bool = false) -> ListTask {
                ListTask(id: id, title: id, due: due.map(day), starred: star, created: day(-5))
            }
            let all = [task("later", due: 10), task("anytime"), task("star", star: true), task("soon", due: 2), task("today", due: 0), task("late", due: -2)]
            check(TaskList.ranked(all).map(\.id) == ["late", "today", "star", "soon", "later", "anytime"], "ranked: \(TaskList.ranked(all).map(\.id))")
            check(all.first { $0.id == "late" }?.dueLabel() == "Overdue 2 days", "due label")
            // Filling free time: most important first, each with its break; a too-big one is passed over for a smaller one.
            var sized = all
            for i in sized.indices { sized[i].minutes = ["late": 60, "today": 30, "star": 90, "soon": 30][sized[i].id] ?? 45 }
            check(TaskList.fill(sized, planned: ["today"], minutes: 100).map(\.id) == ["late", "soon"],
                  "fills 100 min: late (60+5), star (90) doesn't fit, soon (30): \(TaskList.fill(sized, planned: ["today"], minutes: 100).map(\.id))")
            check(TaskList.fill(sized, planned: [], minutes: 0).isEmpty, "no room, nothing added")
            let morning = cal.date(bySettingHour: 10, minute: 0, second: 0, of: base)!, evening = cal.date(bySettingHour: 19, minute: 0, second: 0, of: base)!
            check(TaskList.nudge(all, today: [], tomorrow: [], nudged: [], now: morning)?.task.id == "late", "nudges the overdue one first")
            check(TaskList.nudge(all, today: ["late", "today"], tomorrow: [], nudged: [], now: morning) == nil, "nothing to nudge once it's planned")
            let dueTomorrow = [task("t", due: 1)]
            check(TaskList.nudge(dueTomorrow, today: [], tomorrow: [], nudged: [], now: morning) == nil
                  && TaskList.nudge(dueTomorrow, today: [], tomorrow: [], nudged: [], now: evening)?.tomorrow == true, "due tomorrow: an evening nudge")

            // Finishing its session ticks it off the list; finishing it on the list ticks the session.
            try! json(["date": today(), "items": []]).write(to: Paths.todos)
            TaskListDoc(tasks: [task("a"), task("b")]).save()
            e.reloadTodos()
            try! json(["date": today(), "items": [["id": "pa", "task": "a", "minutes": 30, "task_id": "a"],
                                                  ["id": "pb", "task": "b", "minutes": 30, "task_id": "b"]]]).write(to: Paths.todos)
            e.reloadTodos()
            e.setDone("pa", true)
            check(e.listTasks.first { $0.id == "a" }?.isDone == true, "a session done ticks its list task")
            e.setListDone("b", true)
            check(e.todos.first { $0.id == "pb" }?.isDone == true, "a list task done ticks its session")
            e.setListDone("b", false)
            check(e.todos.first { $0.id == "pb" }?.isDone == false && e.listTasks.first { $0.id == "b" }?.isDone == false, "and back")

            // A list task left unfinished stays on the list (once); a plain leftover joins it.
            try! json(["date": day(-1), "items": [["id": "pb", "task": "b", "minutes": 30, "task_id": "b"],
                                                  ["id": "x", "task": "Plain", "minutes": 30]]]).write(to: Paths.todos)
            let rolled = TodoDoc.load()
            let titles = TaskListDoc.load().tasks.map(\.title)
            check((rolled.backlog ?? []).isEmpty && titles.filter { $0 == "Plain" }.count == 1 && titles.filter { $0 == "b" }.count <= 1,
                  "a leftover joins the list once; a list task isn't duplicated: \(titles)")
            try? FileManager.default.removeItem(at: Paths.tasks)
            try! json(["date": today(), "items": []]).write(to: Paths.todos)
            e.reloadTodos()
        }

        // Breaks scale with the session: its length ÷ the ratio; 0 = a fixed length; old configs keep a hand-set length.
        do {
            var c = Config.empty
            check(c.breakAfter(25) == 5 && c.breakAfter(90) == 18 && c.breakAfter(2) == 1, "÷ 5 by default: \(c.breakAfter(90))")
            c.break_ratio = 3
            check(c.breakAfter(90) == 30, "÷ 3")
            c.break_ratio = 0; c.break_minutes = 7
            check(c.breakAfter(90) == 7 && c.breakAfter(10) == 7, "fixed length")
            c.break_ratio = nil
            check(c.breakRatio == 0 && c.breakAfter(90) == 7, "a config with a hand-set break keeps it")

            // The plan leaves each session's own break after it.
            let day = cal.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
            let plan = [Todo(id: "a", task: "a", minutes: 90, start: "08:00"), Todo(id: "b", task: "b", minutes: 30, start: "08:00")]
            let r = TodoDoc.retimed(plan, from: day, busy: [], dayEnd: day.addingTimeInterval(14 * 3600), now: day, breakAfter: { $0 / 3 })
            check(r.map { $0.start ?? "" } == ["09:00", "11:00"], "90 min ÷ 3 leaves a 30-min break: \(r.map { $0.start ?? "" })")

            // After a session, the break offered is what it earned.
            e.reloadConfig()
            e.startSession(task: "Long one", minutes: 90, apps: ["Pages"])
            e.block?.started -= 90 * 60
            e.stopBlock(completed: false)
            check(e.nextBreakMinutes == 18, "90 locked-in minutes earn an 18-minute break: \(e.nextBreakMinutes)")
            e.card = nil
            e.startBreak()
            check(e.block?.kind == "break" && e.block?.minutes == 18, "the break runs that long")
            e.stopBlock(completed: false, silent: true); e.card = nil
        }

        // Commitment levels cut tasks to size; the day runs hardest and most urgent first.
        do {
            check(Commitment.small.pieces(45) == [10, 10, 10, 10, 5], "small: \(Commitment.small.pieces(45))")
            check(Commitment.medium.pieces(120) == [40, 40, 40] && Commitment.medium.pieces(40) == [40], "medium: \(Commitment.medium.pieces(120))")
            check(Commitment.large.pieces(120) == [60, 60] && Commitment.large.pieces(200) == [65, 65, 70], "large: \(Commitment.large.pieces(200))")
            for m in [7, 23, 45, 61, 95, 137, 240] { for c in Commitment.allCases {
                let p = c.pieces(m)
                check(p.reduce(0, +) == m && p.allSatisfy { $0 <= c.range.upperBound }, "\(c) \(m) adds up and fits: \(p)")
            } }

            let essay = Todo(id: "e", task: "Essay", minutes: 30, start: "")
            let small = TodoDoc.cut(essay, .small, firstStep: "open the doc")
            check(small.map(\.task) == ["Essay: open the doc", "Essay (2/3)", "Essay (3/3)"] && small.map(\.minutes) == [10, 10, 10]
                  && Set(small.compactMap(\.group)) == ["e"] && small[0].id == "e", "small pieces: \(small.map(\.task))")
            // The AI's steps become the pieces: grouped up to the level's top, scaled to the task's generous length.
            let steps = [ListTask.Step(task: "Open the slides", minutes: 5), ListTask.Step(task: "Read lecture 15", minutes: 15),
                         ListTask.Step(task: "Make flashcards", minutes: 15), ListTask.Step(task: "Do the practice set", minutes: 15)]
            let big = Commitment.large.group(steps, total: 90), tiny = Commitment.small.group(steps, total: 50)
            check(big.count == 1 && big[0].task == "Open the slides …" && big[0].minutes == 90, "large: one block: \(big)")
            check(tiny.count >= 5 && tiny.allSatisfy { $0.minutes <= 10 } && tiny[0].task == "Open the slides", "small: step-sized pieces: \(tiny)")
            let mid = Commitment.medium.group(steps, total: 87)
            check(mid.map(\.task) == ["Open the slides …", "Make flashcards", "Do the practice set"] && mid.allSatisfy { $0.minutes <= 45 },
                  "medium groups steps up to 45 min: \(mid)")
            let named = TodoDoc.cut(essay, .small, steps: [("Open the doc", 5), ("Write the first heading", 10)])
            check(named.map(\.task) == ["Open the doc", "Write the first heading"] && named.map(\.minutes) == [5, 10], "AI steps name the pieces")

            // A new level joins up the pieces you haven't started and cuts again; a started piece stays.
            var day = small; day[0].done = true
            let large = TodoDoc.recut(day, .large)
            check(large.count == 2 && large[0].isDone && large[1].task == "Essay" && large[1].minutes == 20, "recut joins unstarted pieces: \(large.map(\.task))")
            check(TodoDoc.recut(TodoDoc.cut(Todo(id: "x", task: "X", minutes: 120, start: ""), .small), .large).map(\.minutes) == [60, 60], "small → large")

            // Order: due first, then hard, then long; pieces stay together and in order.
            let plan = [Todo(id: "easy", task: "easy", minutes: 20, start: "", effort: 1),
                        Todo(id: "long", task: "long", minutes: 90, start: ""),
                        Todo(id: "hard", task: "hard", minutes: 20, start: "", effort: 3),
                        Todo(id: "due", task: "due", minutes: 15, start: "", task_id: "L1", effort: 1)]
            let order = TodoDoc.prioritized(plan) { $0.task_id == "L1" ? 0 : nil }.map(\.id)
            check(order == ["due", "long", "hard", "easy"], "due, then hard (long counts as hard), then easy: \(order)")
            let cutUp = TodoDoc.cut(Todo(id: "big", task: "big", minutes: 30, start: ""), .small) + [Todo(id: "mid", task: "mid", minutes: 20, start: "")]
            check(TodoDoc.prioritized(cutUp) { _ in nil }.map(\.id).first == "big"
                  && TodoDoc.prioritized(cutUp) { _ in nil }.compactMap(\.part) == [1, 2, 3], "a cut-up task sorts as a whole, pieces in order")

            check(TaskList.parseLine("econ final study due fri 2h hard")?.effort == 3
                  && TaskList.parseLine("econ final study due fri 2h hard")?.title == "econ final study", "\"hard\" at the end sets difficulty")
            check(TaskList.parseLine("leetcode mediums")?.effort == nil, "only a last word sets difficulty")

            // Planning tomorrow on a small day: the list task arrives in pieces, hardest first.
            try! json(["date": today(), "items": [], "tomorrow": [["id": "t1", "task": "Light reading", "minutes": 20, "effort": 1]],
                       "tomorrow_level": "small"]).write(to: Paths.todos)
            TaskListDoc(tasks: [ListTask(id: "L9", title: "Problem set", minutes: 30, first_step: "print it", effort: 3)]).save()
            e.reloadTodos()
            e.arrangeDay(.tomorrow)
            check(e.tomorrow.map(\.task) == ["Light reading"] && e.tomorrow[0].minutes == 20, "a short session stays as it is on a low day: \(e.tomorrow.map(\.task))")
            // Low energy shortens long sessions (and remembers them); normal gives the time back.
            e.addTodo(task: "Long essay", minutes: 60, start: "", day: .tomorrow)
            e.arrangeDay(.tomorrow)
            check(e.tomorrow.first { $0.task == "Long essay" }.map { $0.minutes == 25 && $0.full == 60 } == true, "low: 25 min max: \(e.tomorrow.map { "\($0.task) \($0.minutes)" })")
            check(e.tomorrow.first?.task == "Light reading", "low: easiest first")
            e.setLevel(.medium, day: .tomorrow)
            check(e.tomorrow.first { $0.task == "Long essay" }?.minutes == 60, "normal gives the time back")
            e.deleteTodo(e.tomorrow.first { $0.task == "Long essay" }!.id)
            // Choosing a level saves it straight away and re-cuts the day.
            e.setLevel(.large, day: .tomorrow)
            check(TodoDoc.load().tomorrow_level == .large && e.tomorrowLevel == .large, "the level is saved the moment it's picked")
            check(e.tomorrow.map(\.task) == ["Light reading"], "high leaves short sessions whole: \(e.tomorrow.map(\.task))")

            // The smallest step without the AI: the task's first step.
            let sem = DispatchSemaphore(value: 0)
            var smallest = ""
            Task { @MainActor in smallest = await e.smallestStep(task: "Problem set", taskId: "L9", spent: 0); sem.signal() }
            while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            check(smallest == "print it", "smallest step falls back to the first step: \(smallest)")

            try! json(["date": today(), "items": []]).write(to: Paths.todos)
            try? FileManager.default.removeItem(at: Paths.tasks)
            e.reloadTodos()
        }

        // Pausing: the timer stops, paused time isn't locked in, and resuming carries on with what was left.
        do {
            e.card = nil
            e.startSession(task: "Pausable", minutes: 30, apps: ["Pages"])
            e.card = nil
            // Started 70 minutes ago, worked 10, then paused for the last hour with 20 left.
            e.block?.started -= 70 * 60; e.block?.ends -= 70 * 60
            e.pause()
            check(e.isPaused && e.blocked == nil, "paused")
            e.block?.pausedAt! -= 60 * 60
            e.now = Date()
            check(abs(e.remaining - 20 * 60) < 5, "the timer doesn't run while paused: \(e.remaining)")
            check(Int(e.block!.lockedSeconds(at: Date().timeIntervalSince1970) / 60) == 10, "paused time isn't locked in")
            check(e.block!.endsAt(Date().timeIntervalSince1970) > Date().timeIntervalSince1970 + 19 * 60, "while paused it ends 20 min from now")
            e.resume()
            e.now = Date()
            check(!e.isPaused && abs(e.remaining - 20 * 60) < 5, "resuming carries on with 20 min left: \(e.remaining)")
            check(Int((e.block!.pausedSeconds ?? 0) / 60) == 60, "the hour paused is remembered")
            e.stopBlock(completed: false, silent: true)
            let end = readLog().last { $0["type"] as? String == "block_end" }
            check(end?["elapsed_min"] as? Int == 10, "a session ended after a pause counts only its locked-in time: \(end?["elapsed_min"] ?? "")")
            e.card = nil
        }

        // Time's up: "Not finished?" adds minutes to the same session from now; "Done" ends it as finished.
        do {
            e.card = nil
            e.startSession(task: "Almost there", minutes: 25, apps: ["Pages"])
            e.card = nil
            e.block?.started -= 25 * 60; e.block?.ends = Date().timeIntervalSince1970 - 20   // ran out 20 seconds ago
            e.perform(.moreTime(10))
            e.now = Date()
            check(e.block?.task == "Almost there" && abs(e.remaining - 600) < 5 && e.block?.minutes == 35, "+10 keeps the same session going for 10 more minutes: \(e.remaining)")
            e.perform(.finishSession)
            let end = readLog().last { $0["type"] as? String == "block_end" }
            check(e.block == nil && end?["completed"] as? Bool == true && end?["task"] as? String == "Almost there", "Done ends it as finished")
            e.card = nil
        }

        // Setting a time yourself pins it; the plan doesn't pin times it picks. (Tomorrow's plan, so the time of day the
        // tests run at can't make it a time that already went by.)
        e.addTodo(task: "Pin me", minutes: 30, start: "", day: .tomorrow)
        if let t = e.tomorrow.first(where: { $0.task == "Pin me" }) {
            e.updateTodo(t.id, start: "23:00")
            check(TodoDoc.load().tomorrow?.first { $0.id == t.id }?.pinned == true, "a time you set is pinned")
            e.deleteTodo(t.id)
        } else { check(false, "added a to-do") }

        // Cutting keeps a task's length and never makes 1-minute sessions (review fixes).
        do {
            check(Commitment.small.pieces(51).allSatisfy { $0 >= 5 } && Commitment.small.pieces(51).reduce(0, +) == 51, "no slivers: \(Commitment.small.pieces(51))")
            let steps = Array(repeating: ListTask.Step(task: "s", minutes: 7), count: 8)
            let g = Commitment.small.group(steps, total: 100)
            check(abs(g.reduce(0) { $0 + $1.minutes } - 100) <= 5, "grouped pieces keep the total: \(g.map(\.minutes))")
            let g2 = Commitment.medium.group(Array(repeating: ListTask.Step(task: "s", minutes: 7), count: 13), total: 160)
            check(abs(g2.reduce(0) { $0 + $1.minutes } - 160) <= 5, "medium keeps the total: \(g2.map(\.minutes))")
            // A finish time after midnight is that night, not this morning.
            e.setShape(DayShape(breaks: [], finish: "00:30"), day: .tomorrow)
            let b = e.bounds(.tomorrow)
            check(b.end > b.now && cal.component(.hour, from: b.end) == 0, "finish after midnight: \(b.end) vs \(b.now)")
            e.setShape(DayShape(), day: .tomorrow)
        }

        // The week: due times, test days, spreading deadline work, rollover through later days, habits.
        do {
            let now = Date()
            let p = TaskList.parseLine("history reading due wed 9am 1h", now: now)
            check(p?.title == "history reading" && p?.due_at == "09:00" && p?.minutes == 60, "due time parsed: \(String(describing: p))")
            if let p, let due = p.dueDate, let last = p.lastWorkDay {
                check(cal.dateComponents([.day], from: last, to: due).day == 1, "a morning deadline's work ends the day before")
            }
            let ex = TaskList.parseLine("stats test due fri 4h", now: now)
            check(ex?.isExam == true && ex?.lastWorkDay.map { cal.dateComponents([.day], from: $0, to: ex!.dueDate!).day } == 1, "a test's work ends the day before")
            check(TaskList.parseLine("essay due fri", now: now).map { $0.lastWorkDay == $0.dueDate } == true, "an evening deadline can be worked on that day")

            func task(_ id: String, _ title: String, due offset: Int, _ minutes: Int, at: String? = nil) -> ListTask {
                var t = ListTask(id: id, title: title, created: today())
                t.due = ymd(cal.date(byAdding: .day, value: offset, to: todayD)!); t.minutes = minutes; t.due_at = at
                return t
            }
            let tasks = [task("p", "reading", due: 2, 60, at: "09:00"), task("s", "stats test", due: 3, 240), task("l", "linear algebra exam", due: 7, 360)]
            let cap = Array(repeating: 240, count: 7)
            let r = WeekPlanner.plan(tasks, capacity: cap, now: now)
            func total(_ id: String) -> Int { r.placements.filter { $0.taskId == id }.reduce(0) { $0 + $1.minutes } }
            func days(_ id: String) -> [Int] { r.placements.filter { $0.taskId == id }.map(\.day).sorted() }
            check(days("p") == [0] && total("p") == 60, "a small task stays whole on the first day: \(days("p"))")
            check(total("s") == 240 && days("s").allSatisfy { $0 <= 2 }, "test work only before the test: \(days("s"))")
            check(total("l") == 360 && days("l").allSatisfy { $0 <= 6 }, "exam work before the exam: \(days("l"))")
            let perDay = (0..<7).map { d in r.placements.filter { $0.day == d }.reduce(0) { $0 + $1.minutes } }
            check(perDay.allSatisfy { $0 <= 240 }, "no day over its cap: \(perDay)")
            check(r.placements.filter { $0.minutes < 25 }.isEmpty, "no slivers: \(r.placements)")
            let early = r.placements.filter { $0.taskId == "l" && $0.day <= 2 }.reduce(0) { $0 + $1.minutes }
            check(early < total("l") / 2, "the exam's work goes on the lighter days after the test: \(perDay)")
            check(r.short.isEmpty, "everything fits")
            let tight = WeekPlanner.plan([task("s", "stats test", due: 1, 240)], capacity: [90, 240, 240, 240, 240, 240, 240], now: now)
            check(tight.short["s"] == 150, "what doesn't fit is reported: \(tight.short)")

            // Rollover walks through later days: the day after tomorrow becomes tomorrow.
            let y = ymd(cal.date(byAdding: .day, value: -1, to: todayD)!)
            let t1 = ymd(cal.date(byAdding: .day, value: 1, to: todayD)!), t3 = ymd(cal.date(byAdding: .day, value: 3, to: todayD)!)
            try! json(["date": y, "items": [], "tomorrow": [["id": "a", "task": "From yesterday's tomorrow", "minutes": 30]],
                       "later": [t1: [["id": "b", "task": "Now tomorrow", "minutes": 30]], t3: [["id": "c", "task": "Still later", "minutes": 30]]]]).write(to: Paths.todos)
            var w = TodoDoc.load()
            check(w.items.contains { $0.task == "From yesterday's tomorrow" } && w.tomorrow?.map(\.task) == ["Now tomorrow"], "later day becomes tomorrow")
            check(w.later?[t3]?.first?.task == "Still later" && w.later?[t1] == nil, "the rest stay later")
            w.edit(PlanDay(4)) { $0.append(Todo(id: "z", task: "Day four", minutes: 20)) }
            check(w.list(PlanDay(4)).first?.task == "Day four" && w.day(of: "z") == PlanDay(4), "edits a later day")
            w.save()

            // Plan my week, end to end: the planner's sessions land on the days, and planning again replaces them.
            e.reloadTodos()
            try! JSONEncoder().encode(TaskListDoc(tasks: [task("s2", "chem quiz", due: 3, 150)])).write(to: Paths.tasks)
            e.listTasks = TaskListDoc.load().tasks
            e.planWeek(quiet: true)
            while e.weekPlanning { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let placed = TodoDoc.load().week.filter { $0.todo.task_id == "s2" }
            check(placed.reduce(0) { $0 + $1.todo.minutes } >= 150 && placed.allSatisfy { $0.todo.isAuto && $0.day.offset <= 2 }, "planned before the quiz: \(placed.map { ($0.day.offset, $0.todo.minutes) })")
            check(placed.first?.todo.why?.hasPrefix("Exam") == true, "says why: \(placed.first?.todo.why ?? "")")
            e.planWeek(quiet: true)
            while e.weekPlanning { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            check(TodoDoc.load().week.filter { $0.todo.task_id == "s2" }.count == placed.count, "planning again replaces, doesn't pile up")

            // Habits: a daily habit from the plan box, checked off, with a streak; it stays off the timeline.
            e.applyTyped("typing practice 15 daily", day: .today)
            let h = e.todos.first { $0.task == "typing practice" }
            check(h?.isHabit == true && h?.minutes == 15 && e.routines.contains { $0.isHabit && $0.days.count == 7 }, "habit created: \(e.todos.map(\.task))")
            if let h {
                e.setDone(h.id, true)
                check(e.habitsToday.first?.streak == 1, "habit streak: \(e.habitsToday.map(\.streak))")
                let r = e.routines.first { $0.isHabit }!
                let yk = ymd(cal.date(byAdding: .day, value: -1, to: todayD)!), yy = ymd(cal.date(byAdding: .day, value: -2, to: todayD)!)
                check(Habits.streak(r, done: [yk, yy]) == 2, "an unfinished today doesn't break it")
                check(Habits.streak(r, done: [today(), yy]) == 1, "a missed day does")
                e.deleteHabit(r.id)
            }

        }

        // Accountability: free time waits for the whole plan; a missed reminder is on the record; quitting asks first.
        do {
            e.card = nil
            try! json(["date": today(), "items": [["id": "m1", "task": "Stats review", "minutes": 30, "start": "23:50"]]]).write(to: Paths.todos)
            e.reloadTodos()
            e.todayMinutes = 999
            check(!e.freeTimeEarned && e.earnLeft.contains("Stats review"), "goal met but the plan isn't done: still earning (\(e.earnLeft))")
            e.noteMissed(e.todos[0], how: "ignored")
            check(e.todos[0].missed == 1 && Stats.load().missedCount(Stats.today) == 1, "a missed session is logged and marked")
            e.setDone("m1", true)
            check(e.freeTimeEarned, "plan done and goal met: free time")
            e.startSession(task: "Quit test", minutes: 25, apps: ["Pages"])
            e.card = nil
            e.askToQuit()
            check(e.card?.buttons.contains { $0.action == .quitAnyway } == true, "quitting mid-session asks first")
            e.card = nil
            e.stopBlock(completed: false, silent: true)
            e.todayMinutes = 0
        }

        // Apple Intelligence planner: edits applied by lockin (the model itself isn't run in tests).
        do {
            let plan = [Todo(id: "a", task: "Morning review", minutes: 20, start: "08:00", done: true), Todo(id: "b", task: "Stats practice problems", minutes: 60, start: "14:00"),
                        Todo(id: "c", task: "History reading", minutes: 75, start: "15:15"), Todo(id: "d", task: "LeetCode binary search", minutes: 45, start: "16:45")]
            check(PlanOps.direct("push leetcode to tomorrow", items: plan) == [PlanOp(action: "tomorrow", item: "LeetCode binary search")], "direct: tomorrow")
            check(PlanOps.direct("did stats and reading, add review notes 30", items: plan)?.map(\.action) == ["done", "done", "add"], "direct: several edits in one line")
            check(PlanOps.direct("do reading before stats", items: plan) == nil, "relations go to the model")
            let swapped = PlanOps.apply([PlanOp(action: "after", item: "Stats practice problems", other: "History reading")], to: plan, list: [], text: "reading before stats")
            check(swapped.items.map(\.id) == ["a", "c", "b", "d"], "the item named first moves: \(swapped.items.map(\.id))")
            let fixed = PlanOps.repair([PlanOp(action: "move", item: "LeetCode binary search", time: "16:45")], text: "push leetcode to tomorrow", items: plan)
            check(fixed.first?.action == "tomorrow", "their words fix the model's slip")
            check(PlanOps.apply([PlanOp(action: "add", item: "anything")], to: plan, list: [], text: "what should I do next?").items == plan, "questions change nothing")
            var lt = ListTask(id: "L", title: "Linear algebra exam review"); lt.minutes = 120
            let fromList = PlanOps.apply([PlanOp(action: "add", item: "lin alg exam review"), PlanOp(action: "add", item: "review notes")], to: plan, list: [lt], text: "")
            check(fromList.fromList.map(\.id) == ["L"] && fromList.items.contains { $0.task == "review notes" }, "list tasks come from the list; new ones stay new")
            let late = Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: Date())!
            check(PlanOps.time("8", now: late) == "20:00" && PlanOps.time("08:00", now: late) == "20:00" && PlanOps.time("21:15", now: late) == "21:15", "evening times")

            // End to end through the engine, on tomorrow (so the time of day can't matter): a direct edit, applied and re-timed.
            e.cfg.ai = AISettings(provider: "apple")
            try! json(["date": today(), "items": [], "tomorrow": [["id": "t1", "task": "Essay draft", "minutes": 60, "start": "10:00"],
                                                                  ["id": "t2", "task": "Problem set", "minutes": 45, "start": "11:05"]]]).write(to: Paths.todos)
            e.reloadTodos()
            e.sendToPlanner("make essay 30 min", day: .tomorrow)
            while e.planning { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            check(e.tomorrow.first { $0.id == "t1" }?.minutes == 30, "resized: \(e.tomorrow.map { "\($0.task) \($0.minutes) \($0.start ?? "")" })")
            check(e.tomorrow.first { $0.id == "t2" }.map { ($0.start ?? "") < "11:05" } == true, "and the next one moved up")
            e.cfg.ai = nil
        }

        // Picking apps: what similar tasks really used beats what they allowed; new kinds of work get sensible apps.
        do {
            let past = [TaskMatch.Past(task: "stats homework", apps: ["Safari", "Notes", "Xcode", "Discord"], used: ["Notes": 40, "Safari": 12, "Discord": 30, "Xcode": 1])]
            let picked = TaskMatch.learned(for: "stats homework 3", history: past, never: ["Discord"])
            check(picked == ["Notes", "Safari"], "apps you really used, never a distraction: \(picked ?? [])")
            var cfg = Config.empty; cfg.lockin_apps = ["Safari", "Xcode"]
            let essay = TaskMatch.apps(for: "history essay intro", cfg: cfg, history: [], installed: ["Pages", "Notes", "Safari"])
            check(essay.apps == ["Pages", "Notes", "Safari"], "an essay gets writing apps plus your browser: \(essay.apps)")
            check(TaskMatch.apps(for: "groceries", cfg: cfg, history: [], installed: ["Pages"]).apps == ["Safari", "Xcode"], "unknown kinds get your lock-in apps")
        }

        // Review fixes: breaks end, ticks count as work, a shortened session doesn't finish its task, edits stick.
        do {
            e.card = nil
            e.startSession(task: "Break test", minutes: 30, apps: ["Pages"]); e.card = nil
            e.takeBreak()
            check(e.isPaused && e.block?.breakEnds != nil && AppState.load().active?.breakEnds != nil, "a break is saved with the session")
            e.block?.breakEnds = Date().timeIntervalSince1970 - 700   // the break ended over 10 minutes ago
            e.breakOver()   // what the once-a-second tick does
            check(!e.isPaused && e.block?.breakEnds == nil, "an ignored break ends by itself")
            e.stopBlock(completed: false, silent: true); e.card = nil

            try! JSONEncoder().encode(TaskListDoc(tasks: [ListTask(id: "W", title: "Big essay", minutes: 120)])).write(to: Paths.tasks)
            e.listTasks = TaskListDoc.load().tasks
            var low = Todo(id: "w1", task: "Big essay", minutes: 25, start: "", task_id: "W"); low.full = 120
            var piece = Todo(id: "w2", task: "Big essay", minutes: 40, start: "", task_id: "W"); piece.auto = true
            try! json(["date": today(), "items": [try! JSONSerialization.jsonObject(with: JSONEncoder().encode(low)),
                                                  try! JSONSerialization.jsonObject(with: JSONEncoder().encode(piece))]]).write(to: Paths.todos)
            e.reloadTodos()
            e.setDone("w1", true)
            check(e.listTasks.first { $0.id == "W" }.map { !$0.isDone && $0.worked == 25 } == true, "a low-energy piece counts 25 min and doesn't finish the task: \(String(describing: e.listTasks.first))")
            e.updateTodo("w2", minutes: 50)
            check(e.todos.first { $0.id == "w2" }?.isAuto == false, "editing a planner session makes it yours")
            try? FileManager.default.removeItem(at: Paths.tasks); e.listTasks = []
            try! json(["date": today(), "items": []]).write(to: Paths.todos); e.reloadTodos()
        }

        // On paper: away time counts; words and past sessions turn it on.
        do {
            check(TaskMatch.offline(for: "history reading on paper", history: []), "\"on paper\" means off the Mac")
            check(TaskMatch.offline(for: "history reading", history: [TaskMatch.Past(task: "history reading ch 3", apps: [], offline: true)]), "a similar paper session is remembered")
            check(!TaskMatch.offline(for: "leetcode mediums", history: []), "screen work isn't")
            e.card = nil
            e.startSession(task: "Problem set", minutes: 30, apps: ["Notes"]); e.card = nil
            check(e.preset?.offline_ok != true, "off by default")
            e.perform(.workingOffline)
            check(e.preset?.offline_ok == true && AppState.load().active?.offline == true, "I'm on paper: away counts, saved with the session")
            e.stopBlock(completed: false, silent: true); e.card = nil
            check(readLog().last { $0["type"] as? String == "block_end" }?["offline"] as? Bool == true, "logged for next time")
        }

        if failures == 0 { print("Engine: all tests passed") } else { print("Engine: \(failures) failed"); exit(1) }
    }
}
