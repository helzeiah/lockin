// Logic tests for the app itself, run headless against a temporary data folder (nothing is shown on screen).
// ./app/test.sh compiles them with the app's sources.
import AppKit
import CryptoKit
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
        e.block?.started -= 180   // past the first 2 minutes (before that it's a restart)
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
        e.passGate(how: "skip", reason: "sick day")
        check(AppState.load().plan_shown == today(), "gate marked passed for today")
        check(readLog().last?["type"] as? String == "gate_skipped" && readLog().last?["reason"] as? String == "sick day", "skip and reason logged")

        // Stats count kept vs. ended early.
        let st = Stats.load()
        check(st.keptCount(Stats.today) == 1 && st.ended(Stats.today) == 2 && st.skips[Stats.today] == 1, "stats: 1 kept, 2 ended, 1 skip")

        // One subject over several sessions with breaks (PlanOps.spread): the plan box and Apple Intelligence both start there.
        do {
            let c = PlanClock(now: 13 * 60, end: 23 * 60 + 30)
            let la = PlanOps.spread("Study for my linear algebra final all today, multiple sessions with breaks in between.", clock: c) ?? []
            check(la.count == 8 && la.allSatisfy { $0.minutes == 50 } && la.first?.item == "Linear algebra final, part 1",
                  "all today, multiple sessions: \(la.map { "\($0.item) \($0.minutes)" })")
            let three = PlanOps.spread("linear algebra final prep, 3 sessions with breaks", clock: c) ?? []
            check(three.map(\.item) == ["Linear algebra final prep, part 1", "Linear algebra final prep, part 2", "Linear algebra final prep, part 3"],
                  "3 sessions: \(three.map(\.item))")
            let chem = PlanOps.spread("chem for 4 hours with breaks", clock: c) ?? []
            check(chem.count == 4 && chem.allSatisfy { $0.minutes == 60 }, "4 hours: \(chem.map(\.minutes))")
            let essay = PlanOps.spread("essay, two 45 min blocks", clock: c) ?? []
            check(essay.count == 2 && essay.allSatisfy { $0.minutes == 45 } && essay[0].item == "Essay, part 1", "two 45 min blocks")
            let phys = PlanOps.spread("physics 3 sessions from 2pm until 6pm", clock: c) ?? []
            check(phys.count == 3 && phys[0].time == "14:00" && phys[0].minutes == 70, "3 sessions 2 to 6: \(phys.map { "\($0.time) \($0.minutes)" })")
            check(PlanOps.spread("leetcode 45", clock: c) == nil && PlanOps.spread("physics for 2 hours", clock: c) == nil
                  && PlanOps.spread("move essay to 3pm", clock: c) == nil, "single sessions and edits aren't spread")
        }

        // Typed edits without AI.
        try! json(["date": today(), "items": []]).write(to: Paths.todos); e.reloadTodos()   // an empty day (Clear today keeps repeats)
        e.addTodo(task: "LeetCode mediums", minutes: 45, start: "09:00")
        e.addTodo(task: "Write the essay intro", minutes: 30, start: "10:00")
        e.addTodo(task: "Reply to emails", minutes: 20, start: "")
        e.applyTyped("done leetcode", day: .today)
        check(e.todos.first { $0.task == "LeetCode mediums" }?.isDone == true, "done leetcode marks it done")
        // Half an hour from now, not a fixed 23:30: after 23:30 (and on CI, which runs on UTC) that's already past.
        let later = min(PlanClock.roundUp(PlanClock.minutes(of: Date())) + 30, PlanClock.last - 31)
        let laterHM = String(format: "%02d:%02d", later / 60 % 24, later % 60)
        e.applyTyped("essay at \(laterHM)", day: .today)
        check(e.todos.first { $0.task == "Write the essay intro" }?.start == laterHM, "essay at a time moves it, no new task")
        check(e.todos.count == 3, "no duplicate added for a move: \(e.todos.map(\.task))")
        e.applyTyped("push emails to tomorrow", day: .today)
        check(e.tomorrow.contains { $0.task == "Reply to emails" } && !e.todos.contains { $0.task == "Reply to emails" }, "moves to tomorrow")
        e.applyTyped("make essay 60 min", day: .today)
        check(e.todos.first { $0.task == "Write the essay intro" }?.minutes == 60, "resizes")
        e.applyTyped("gym 60 at 23:00, remove essay", day: .today)
        while e.planning { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }   // new tasks land in the background
        check(e.todos.contains { $0.task == "gym" } && !e.todos.contains { $0.task == "Write the essay intro" }, "adds and removes in one line")
        check(e.planNote?.contains("Removed") == true, "says what it did")
        // "Free at 9pm" re-times what's left from then (on tomorrow, so the time of day can't matter), untimed ones too.
        try! json(["date": today(), "items": [], "tomorrow": [["id": "f1", "task": "Gym", "minutes": 60, "start": "10:00"],
                                                              ["id": "f2", "task": "Problem set", "minutes": 30, "start": ""]]]).write(to: Paths.todos)
        e.reloadTodos()
        e.applyTyped("free at 9pm", day: .tomorrow)
        let afterGym = PlanClock.hhmm(PlanClock.roundUp(21 * 60 + 60 + e.cfg.breakAfter(60)))
        check(e.tomorrow.first { $0.id == "f1" }?.start == "21:00" && e.tomorrow.first { $0.id == "f2" }?.start == afterGym,
              "re-times what's left from a time: \(e.tomorrow.map { "\($0.task) \($0.start ?? "")" })")
        // A new task without a time goes in the soonest gap; an ambiguous name asks which.
        e.applyTyped("laundry 30", day: .tomorrow)
        check(e.tomorrow.first { $0.task == "laundry" }?.start == "08:00", "soonest gap: \(e.tomorrow.map { "\($0.task) \($0.start ?? "")" })")
        e.applyTyped("add essay intro 20 and essay outline 20", day: .tomorrow)
        e.applyTyped("done essay", day: .tomorrow)
        check(e.planNote == "Which one: essay intro or essay outline?" && !e.tomorrow.contains { $0.isDone }, "asks which: \(e.planNote ?? "")")
        e.applyTyped("done gym", day: .tomorrow)
        check(e.tomorrow.first { $0.id == "f1" }?.isDone == true, "the same name wins outright")
        e.applyTyped("push essay intro to tomorrow", day: .tomorrow)
        check(e.planNote == "Switch to Today to move sessions to tomorrow", "tomorrow is a move from today only: \(e.planNote ?? "")")

        // Rewards: only signed, active work earns XP; edited lines earn nothing.
        func signed(_ fields: [String: Any]) -> [String: Any] { var f = fields; f["sig"] = Integrity.sign(f); return f }
        let ts = logTimestamp(Calendar.current.date(byAdding: .hour, value: 12, to: Stats.today)!)   // midday of today's plan day, whatever time the test runs
        let real = signed(["type": "block_end", "ts": ts, "task": "Essay", "planned_min": 50, "focused_min": 50, "active_min": 50,
                           "offline_min": 0, "completed": true])
        let idle = signed(["type": "block_end", "ts": ts, "task": "Fake", "planned_min": 60, "focused_min": 2, "active_min": 2,
                           "offline_min": 0, "completed": true])
        let early = signed(["type": "block_end", "ts": ts, "task": "Reading", "planned_min": 60, "focused_min": 20, "active_min": 20,
                            "offline_min": 0, "completed": false, "how": "stopped"])
        let quit = signed(["type": "block_end", "ts": ts, "task": "Quit", "planned_min": 60, "focused_min": 15, "active_min": 15,
                           "offline_min": 0, "completed": false, "how": "quit"])
        var forged = real; forged["active_min"] = 500; forged["focused_min"] = 500
        let lines = [real, idle, early, quit, forged].map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
        try! (lines.joined(separator: "\n") + "\n").write(to: Paths.log, atomically: true, encoding: .utf8)
        let r = Rewards.load(goal: 25)
        check(r.xp == 50 + 10 + 2 + 20 + 25, "XP: 50 active + finish bonus, 2 for the idle one, 20 for ending early, 0 for quitting, day bonus (forged line ignored): \(r.xp)")
        check(r.badges.first { $0.id == "first" }?.earned != nil, "first lock-in badge from the real session")
        check(Stats.load().todayMinutes == 87, "stats ignore the edited line: \(Stats.load().todayMinutes)")
        check(Integrity.valid(real) && !Integrity.valid(forged), "signature catches an edit")
        check(Rewards.levelStart(2) == 80 && Rewards.levelStart(3) == 240, "level curve")
        var big = Rewards(); big.xp = 800
        check(big.level == 5 && big.title == "Locked In", "level 5 at 800 XP")

        // Themes: only what your level unlocked can be equipped.
        Skin.noteLevel(1)
        UserDefaults.standard.set("vault", forKey: "skin")
        check(Skin.current.id == "classic", "a locked theme falls back to Classic")
        Skin.noteLevel(14)
        check(Skin.current.id == "vault", "an unlocked theme applies once equipped")
        // Saves from before themes: plain colors become Classic's colors (free), retired pattern skins become Classic.
        Skin.noteLevel(1)
        UserDefaults.standard.set("ocean", forKey: "skin")
        check(Skin.current.id == "classic" && Skin.current.tint == "ocean", "an old color skin is Classic in that color")
        UserDefaults.standard.set("prism", forKey: "skin")
        Skin.noteLevel(20)
        check(Skin.current.id == "classic" && Skin.current.tint == "green", "a retired skin falls back to Classic")
        check(ThemeLook.all.count == 14 && Set(ThemeLook.all.map(\.id)).count == 14, "14 themes, unique ids")
        check(ThemeLook.all.map(\.level) == ThemeLook.all.map(\.level).sorted(), "themes are listed in unlock order")
        UserDefaults.standard.removeObject(forKey: "skin"); UserDefaults.standard.removeObject(forKey: "rewardLevel")

        // After a session its card shows what it earned (107 XP so far, today already counts); crossing 240 makes it
        // the level-up card.
        e.startSession(task: "Essay draft", minutes: 160, apps: ["Pages"])
        e.block?.started -= 160 * 60; e.block?.activeSeconds = 160 * 60
        e.stopBlock(completed: true)
        let gain = e.card?.xp
        check(gain?.from == 107 && gain?.to == 277 && gain?.parts == ["160 min on task", "+10 finished"], "card XP: \(String(describing: gain))")
        check(gain?.levelUp == true && e.card?.icon == "emblem:3", "crossing a level shows the level-up card")
        e.card = nil
        // The Live Activity's Break (and lockin://break) only after a stop whose card offers one.
        check(e.breakEarned, "a finished session earns its break")
        e.startSession(task: "Quick try", minutes: 25, apps: ["Pages"]); e.card = nil
        check(!e.breakEarned, "a new session clears it")
        e.block?.started -= 30; e.stopBlock(completed: false); e.card = nil
        check(!e.breakEarned, "stopping 30 seconds in doesn't earn a break")
        UserDefaults.standard.removeObject(forKey: "rewardLevel")

        // Sessions, XP and streaks (review fixes). The log, plan and list are put back afterwards.
        do {
            let savedLog = (try? Data(contentsOf: Paths.log)) ?? Data(), savedMinutes = e.todayMinutes
            func line(_ obj: [String: Any]) -> String { String(data: json(obj), encoding: .utf8)! }
            func write(_ entries: [[String: Any]]) {
                try! entries.map { line($0) + "\n" }.joined().write(to: Paths.log, atomically: true, encoding: .utf8)
            }
            func plan(_ items: [[String: Any]]) { try! json(["date": today(), "items": items]).write(to: Paths.todos); e.reloadTodos() }
            func lastEnd() -> [String: Any]? { readLog().last { $0["type"] as? String == "block_end" } }
            let midday = cal.date(byAdding: .hour, value: 12, to: Stats.today)!
            let yesterdayD = cal.date(byAdding: .day, value: -1, to: Stats.today)!, yesterday = ymd(yesterdayD)
            func session(_ task: String, _ min: Int, completed: Bool = true, how: String = "timer", planned: Int? = nil, active: Int? = nil,
                         offline: Int = 0, extra: [String: Any] = [:]) -> [String: Any] {
                var f: [String: Any] = ["type": "block_end", "v": Integrity.version, "ts": logTimestamp(midday), "name": task, "task": task,
                                        "planned_min": planned ?? min, "elapsed_min": min, "focused_min": min, "active_min": active ?? min,
                                        "offline_min": offline, "completed": completed, "how": how, "goal": 25]
                f.merge(extra) { $1 }
                return signed(f)
            }

            // v2 lines sign how a session ended, its type and the rest; an unknown version doesn't verify. A line signed
            // the way the last version did (seven fields joined with "|") still verifies, as written and read back.
            let v2 = session("Deep work", 40)
            var flipped = v2; flipped["how"] = "finished"
            var retyped = v2; retyped["type"] = "perfect_day"
            var future = v2; future["v"] = 3
            check(Integrity.valid(v2) && !Integrity.valid(flipped) && !Integrity.valid(retyped) && !Integrity.valid(future), "v2 signs how and type")
            let key = SymmetricKey(data: try! Data(contentsOf: Paths.dir.appendingPathComponent(".integrity")))
            var legacy: [String: Any] = ["type": "block_end", "ts": logTimestamp(midday), "task": "Old one", "planned_min": 30, "focused_min": 28,
                                         "active_min": 28, "offline_min": 0, "completed": true, "how": "timer"]
            let oldMessage = ["ts", "task", "planned_min", "focused_min", "active_min", "offline_min", "completed"]
                .map { (legacy[$0] as? String) ?? (legacy[$0] as? NSNumber)?.stringValue ?? "" }.joined(separator: "|")
            legacy["sig"] = HMAC<SHA256>.authenticationCode(for: Data(oldMessage.utf8), using: key).map { String(format: "%02x", $0) }.joined()
            let reread = (try? JSONSerialization.jsonObject(with: json(legacy))) as? [String: Any] ?? [:]
            check(Integrity.valid(legacy) && Integrity.valid(reread), "a line signed by the last version still verifies")

            // Stats: a session from before signing still counts; one without a signature after the signed ones (typed in),
            // an edited one and a copy don't. XP: signed lines only, each once.
            let legacyLine: [String: Any] = ["type": "block_end", "ts": logTimestamp(midday.addingTimeInterval(-3600)), "name": "Legacy",
                                             "task": "Legacy", "focused_min": 30, "completed": true]
            let real2 = session("Signed", 20)
            var edited = session("Edited", 30, completed: false, how: "quit"); edited["how"] = "stopped"
            let typedIn: [String: Any] = ["type": "block_end", "ts": logTimestamp(midday), "name": "Typed", "task": "Typed", "focused_min": 100, "completed": true]
            write([legacyLine, real2, real2, edited, typedIn])
            check(Stats.load().todayMinutes == 50, "stats: legacy 30 + signed 20 once; typed-in, edited and copied lines don't count: \(Stats.load().todayMinutes)")
            check(Rewards.load(goal: 25).xp == 30, "XP: the signed session once (20 + 10): \(Rewards.load(goal: 25).xp)")
            // One put before the signed ones but dated days after them was added by hand too; hours after (a time-zone change) wasn't.
            var zoned = legacyLine; zoned["ts"] = logTimestamp(midday.addingTimeInterval(3 * 3600))
            var planted = legacyLine; planted["ts"] = logTimestamp(midday.addingTimeInterval(2 * 86400))
            write([zoned, planted, real2])
            check(Stats.load().todayMinutes == 50 && Stats.load().minutes(Stats.day(of: midday.addingTimeInterval(2 * 86400))) == 0, "backdated legacy lines")

            // A quit earns nothing, not even toward the day's +25 (its minutes still show in Stats). +10 is once per plan
            // item, and the +25 goes by the goal logged with the session.
            write([session("Quit", 30, completed: false, how: "quit")])
            check(Rewards.load(goal: 25).xp == 0 && Stats.load().todayMinutes == 30, "a quit pays no day bonus: \(Rewards.load(goal: 25).xp)")
            write([session("Piece 1", 10, extra: ["todo": "p1"]), session("Piece 2", 10, extra: ["todo": "p1"]), session("Other", 10, extra: ["todo": "p2", "goal": 60])])
            check(Rewards.load(goal: 25).xp == 50, "+10 once per plan item; 30 min is short of the 60-min goal logged: \(Rewards.load(goal: 25).xp)")
            // "Finished" before the time was up isn't kept (no +10, ended early in Stats). The day's +25 goes by focused
            // minutes, like Stats (on paper, away time counts in full there and half in XP).
            write([session("Early finish", 30, how: "finished", planned: 40)])
            let early = Stats.load()
            check(Rewards.load(goal: 25).xp == 30 + 25 && early.keptCount(Stats.today) == 0 && early.ended(Stats.today) == 1, "finished early: \(Rewards.load(goal: 25).xp)")
            write([session("On paper", 30, active: 10, offline: 20)])
            check(Rewards.load(goal: 25).xp == 20 + 10 + 25, "the day bonus goes by focused minutes: \(Rewards.load(goal: 25).xp)")
            // A line from before v2 keeps the score it had: "Finished" early was kept and paid +10 then.
            write([signed(["type": "block_end", "ts": logTimestamp(midday), "task": "Old finish", "planned_min": 40, "focused_min": 30, "active_min": 30,
                           "offline_min": 0, "completed": true, "how": "finished"])])
            check(Rewards.load(goal: 25).xp == 30 + 10 + 25 && Stats.load().keptCount(Stats.today) == 1, "an old line scores as before: \(Rewards.load(goal: 25).xp)")

            // Habits: +5 once per habit name a day (deleting and adding one again doesn't pay twice), at most 3 a day.
            // Days from before this version keep their old score.
            func habit(_ ref: String, _ name: String) -> [String: Any] {
                signed(["type": "habit", "ref": ref, "name": name, "day": today(), "done": true, "ts": logTimestamp(midday), "task": "habit:\(ref):\(today()):true"])
            }
            let habits = [habit("h1", "Typing"), habit("h2", "typing "), habit("h3", "Read"), habit("h4", "Walk"), habit("h5", "Stretch")]
            write(habits); let oldHabitXP = Rewards.load(goal: 25).xp
            write([session("Warm-up", 0)] + habits)   // a line from this version first
            check(oldHabitXP == 25 && Rewards.load(goal: 25).xp == 15, "habits: \(oldHabitXP) before, \(Rewards.load(goal: 25).xp) now")

            // Perfect day: an old unsigned line still earns the badge, a signed one does, one typed in among this version's lines doesn't.
            func perfect() -> Bool { Rewards.load(goal: 25).badges.first { $0.id == "perfect" }?.earned != nil }
            let oldPerfect: [String: Any] = ["type": "perfect_day", "ts": logTimestamp(midday), "day": today(), "sessions": 3]
            write([oldPerfect]); let legacyPerfect = perfect()
            write([session("New", 30), oldPerfect]); let typedPerfect = perfect()
            write([signed(["type": "perfect_day", "v": Integrity.version, "ts": logTimestamp(midday), "day": today(), "sessions": 2, "task": "perfect_day:\(today())"])])
            check(legacyPerfect && !typedPerfect && perfect(), "perfect day: legacy \(legacyPerfect), typed in \(typedPerfect)")

            // Log times read the same whatever the region and calendar settings.
            check(Stats.logTime.calendar.identifier == .gregorian
                  && Stats.logTime.date(from: "2026-12-09T12:00:00").map { Calendar(identifier: .gregorian).component(.year, from: $0) } == 2026, "log time format")

            // Minutes by the day they were done on: a session's "days" if they add up to its focused minutes, else all on its end day.
            write([session("Split", 45, extra: ["days": [yesterday: 30, today(): 15]]), session("Odd", 30, extra: ["days": [yesterday: 100]])])
            let split = Stats.load()
            check(split.minutes(yesterdayD) == 30 && split.todayMinutes == 45, "split by day: \(split.minutes(yesterdayD)) / \(split.todayMinutes)")

            // The signing key: a deleted file comes back from its mirror in preferences, a damaged one is set aside (a new
            // key never overwrites an old one), and with both gone a key_reset line vouches for the log as it stood.
            let kdir = dir.appendingPathComponent("keys"), keyFile = kdir.appendingPathComponent(".integrity")
            try! FileManager.default.createDirectory(at: kdir, withIntermediateDirectories: true)
            check(!Integrity.loadKey(dir: kdir).reset && UserDefaults.standard.data(forKey: Integrity.mirrorName(kdir))?.count == 32, "a new key is kept in both places")
            let original = try? Data(contentsOf: keyFile)
            try? FileManager.default.removeItem(at: keyFile)
            check(!Integrity.loadKey(dir: kdir).reset && original?.count == 32 && (try? Data(contentsOf: keyFile)) == original, "a deleted key comes back from the mirror")
            try! Data("damaged".utf8).write(to: keyFile)
            check(!Integrity.loadKey(dir: kdir).reset && (try? Data(contentsOf: keyFile)) == original
                  && ((try? FileManager.default.contentsOfDirectory(atPath: kdir.path)) ?? []).contains { $0.hasPrefix(".integrity.unreadable-") },
                  "a damaged key is set aside and the mirror restores it")
            let signedHistory = line(session("Signed before", 30)) + "\n"
            try! signedHistory.write(to: kdir.appendingPathComponent("log.jsonl"), atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: keyFile); UserDefaults.standard.removeObject(forKey: Integrity.mirrorName(kdir))
            let fresh = Integrity.loadKey(dir: kdir)
            let resetLog = (try? String(contentsOf: kdir.appendingPathComponent("log.jsonl"), encoding: .utf8)) ?? ""
            check(fresh.reset && resetLog.hasPrefix(signedHistory) && resetLog.contains("\"key_reset:\(signedHistory.utf8.count):"), "both gone: a new key and a key_reset line")
            check(!Integrity.loadKey(dir: kdir).reset, "the reset is noted once")
            UserDefaults.standard.removeObject(forKey: Integrity.mirrorName(kdir))
            // Lines signed with the lost key count in Stats while the key_reset vouches for them (not once that part is
            // edited), and earn no XP.
            var lostKey = session("Before the reset", 30); lostKey["sig"] = String(repeating: "ab", count: 32)
            func resetLine(_ prefix: String) -> String {
                var kr: [String: Any] = ["type": "key_reset", "v": Integrity.version, "ts": logTimestamp(),
                                         "task": "key_reset:\(prefix.utf8.count):" + SHA256.hash(data: Data(prefix.utf8)).map { String(format: "%02x", $0) }.joined()]
                kr["sig"] = Integrity.sign(kr)
                return line(kr) + "\n"
            }
            let history = line(lostKey) + "\n"
            try! (history + resetLine(history)).write(to: Paths.log, atomically: true, encoding: .utf8)
            check(Stats.load().todayMinutes == 30 && Rewards.load(goal: 25).xp == 0, "vouched history counts in Stats, not XP: \(Stats.load().todayMinutes)")
            var changed = lostKey; changed["focused_min"] = 90
            try! (line(changed) + "\n" + resetLine(history)).write(to: Paths.log, atomically: true, encoding: .utf8)
            check(Stats.load().todayMinutes == 0, "history edited since the reset isn't vouched for")

            // Relaunch: a session that ran out while lockin was closed (the Mac logged out, or a crash) ends as done, dated
            // at its end, not as a quit; one with time left picks back up.
            write([]); plan([])
            e.card = nil
            e.startSession(task: "Ran out while closed", minutes: 25, apps: ["Pages"]); e.card = nil
            e.block?.started -= 40 * 60; e.block?.ends -= 40 * 60; e.block?.activeSeconds = 25 * 60   // ran out 15 minutes ago
            let endedAt = e.block!.ends
            var state = AppState.load(); state.active = e.block; state.quit_at = nil; state.save()   // a crash: no quit noted
            e.block = nil
            e.restoreSession()
            let closed = lastEnd()
            check(e.block == nil && AppState.load().active == nil && closed?["task"] as? String == "Ran out while closed" && closed?["completed"] as? Bool == true
                  && closed?["how"] as? String == "timer" && closed?["focused_min"] as? Int == 25 && closed?["ts"] as? String == logTimestamp(Date(timeIntervalSince1970: endedAt)),
                  "ran out while closed: done, at its end: \(String(describing: closed))")
            e.startSession(task: "Logged out", minutes: 25, apps: ["Pages"]); e.card = nil
            e.noteQuit()   // the Mac logging out mid-session
            e.block = nil
            e.restoreSession()
            check(e.block?.task == "Logged out" && AppState.load().quit_at == nil, "a session with time left picks back up")
            e.stopBlock(completed: false, silent: true); e.card = nil

            // "+5" after the time ran out gives 5 minutes from now, the same as "+5" on the Time's up card.
            e.startSession(task: "Ran out", minutes: 25, apps: ["Pages"]); e.card = nil
            e.block?.started -= 25 * 60; e.block?.ends = Date().timeIntervalSince1970 - 20
            e.addFive(); e.now = Date()
            check(abs(e.remaining - 300) < 5 && e.block?.minutes == 30, "+5 counts from now: \(e.remaining)")
            e.stopBlock(completed: false, silent: true); e.card = nil

            // Locked: the notch's card has no one-click Stop or Pause (they take a hold), paused or not.
            let blocking = e.cfg.blocking
            e.startSession(task: "Tap test", minutes: 25, apps: ["Pages"]); e.card = nil
            e.tapIsland()
            let lockedActions = e.card?.buttons.map(\.action) ?? []
            e.card = nil; e.pause(); e.tapIsland()
            let pausedActions = e.card?.buttons.map(\.action) ?? []
            e.card = nil; e.resume(); e.cfg.blocking = "cover"; e.tapIsland()
            let strictActions = e.card?.buttons.map(\.action) ?? []
            e.card = nil; e.cfg.blocking = blocking
            // Locked: Stop is there only as a hold button.
            let held = { (c: Card?) in c?.buttons.filter { $0.action == .requestStop }.allSatisfy(\.hold) ?? true }
            e.tapIsland(); let lockedHeld = held(e.card); e.card = nil
            check(e.locked && lockedHeld && !lockedActions.contains(.pause)
                  && strictActions.contains(.requestStop) && strictActions.contains(.pause), "notch card: \(lockedActions) / \(pausedActions) / \(strictActions)")
            e.stopBlock(completed: false, silent: true); e.card = nil

            // Paused overnight: what was done before 4am counts for that day. The pause logs the minutes left, rounded.
            write([])
            e.startSession(task: "Overnight", minutes: 60, apps: ["Pages"]); e.card = nil
            e.block?.started -= 50 * 60; e.block?.ends = Date().timeIntervalSince1970 + 580; e.block?.activeSeconds = 30 * 60
            e.block?.day = yesterday   // those 30 minutes were done before 4am
            e.now = Date()
            e.pause()   // saved: 4am went by, so they stay with yesterday
            let carried = e.block?.carry?[yesterday]
            check(carried == 1800 && e.block?.day == today() && readLog().last?["left_min"] as? Int == 10, "carried \(String(describing: carried)), left \(readLog().last?["left_min"] ?? "")")
            e.resume(); e.block?.activeSeconds = 45 * 60
            e.stopBlock(completed: false, silent: true); e.card = nil
            let overnight = Stats.load()
            check(lastEnd()?["days"] as? [String: Int] == [yesterday: 30, today(): 15] && overnight.minutes(yesterdayD) == 30 && overnight.todayMinutes == 15,
                  "split across 4am: \(lastEnd()?["days"] ?? "") \(overnight.minutes(yesterdayD))/\(overnight.todayMinutes)")

            // A session's minutes reach its to-do list task even if 4am moved its plan item meanwhile.
            TaskListDoc(tasks: [ListTask(id: "LT", title: "Across 4am", minutes: 60)]).save()
            e.listTasks = TaskListDoc.load().tasks
            plan([["id": "x1", "task": "Across 4am", "minutes": 30, "task_id": "LT"]])
            e.startTodo(e.todos.first { $0.id == "x1" }!); e.card = nil
            let linked = e.block?.taskId
            e.block?.started -= 20 * 60; e.block?.activeSeconds = 20 * 60
            plan([])   // 4am: the item went back to the list
            e.stopBlock(completed: false, silent: true); e.card = nil
            check(linked == "LT" && e.listTasks.first { $0.id == "LT" }?.worked == 20, "credited to its list task: \(String(describing: e.listTasks.first?.worked))")

            // A shorter session on a plan item ("Just 10 min") stays linked: its minutes count toward the item, which
            // isn't done until what's left is.
            plan([["id": "s1", "task": "Shorter", "minutes": 60]])
            e.startTodo(e.todos[0], minutes: 10); e.card = nil
            let shortLink = e.block?.todoId
            e.block?.started -= 10 * 60; e.block?.ends = Date().timeIntervalSince1970 - 1; e.block?.activeSeconds = 600
            e.stopBlock(completed: true, silent: true); e.card = nil
            let shorter = e.todos.first { $0.id == "s1" }
            check(shortLink == "s1" && shorter?.isDone == false && shorter?.spent == 10, "10 of 60 min: \(String(describing: shorter))")

            // A quick session ended early pulls up what was planned right after it. (Only when there's room in the day.)
            if (5..<21).contains(cal.component(.hour, from: Date())) {
                let next = Date().addingTimeInterval(40 * 60)
                plan([["id": "q1", "task": "After the quick one", "minutes": 30, "start": hhmm(next)]])
                e.startQuick(minutes: 60); e.card = nil
                e.block?.started -= 20 * 60; e.block?.ends -= 20 * 60   // 20 min in, due to end at `next`
                e.stopBlock(completed: false, silent: true); e.card = nil
                let moved = e.todos.first { $0.id == "q1" }?.start ?? ""
                check(!moved.isEmpty && moved < hhmm(next), "pulled up from \(hhmm(next)) to \(moved)")
            }

            // An "Up next" reminder answered from its card isn't missed, even once the card's gone; "Not today" is logged
            // once; left alone, it's missed.
            write([])
            plan([["id": "u1", "task": "Reminder test", "minutes": 30, "start": "23:58"]])
            func upNext() -> Card {
                Card(icon: "lock.fill", tint: "green", title: "Reminder test", subtitle: "Up next",
                     buttons: [CardButton(label: "Not today", action: .skipTodo("u1")), CardButton(label: "In 10 min", action: .snoozeTodo("u1")),
                               CardButton(label: "Start", action: .startTodo("u1"), primary: true)])
            }
            func missed() -> Int { readLog().filter { $0["type"] as? String == "missed" }.count }
            let snoozed = upNext(); e.show(snoozed); e.perform(.snoozeTodo("u1"))
            e.missedIfUnanswered(snoozed, e.todos[0])
            let afterSnooze = missed()
            let skipped = upNext(); e.show(skipped); e.perform(.skipTodo("u1"))
            e.missedIfUnanswered(skipped, e.todos[0])
            let afterSkip = missed()
            let ignored = upNext(); e.show(ignored); e.card = nil   // closed without an answer
            e.missedIfUnanswered(ignored, e.todos[0])
            check(afterSnooze == 0 && afterSkip == 1 && missed() == 2, "missed: \(afterSnooze), \(afterSkip), \(missed())")
            e.flash = nil

            // The card after a session says what it earned, "+25 today counts" included; a level and badges share one card.
            write([]); plan([])   // no plan: no plan-done or perfect-day rewards in the way
            e.todayMinutes = 0
            let g = e.goal
            e.startSession(task: "Goal maker", minutes: g, apps: ["Pages"]); e.card = nil
            e.block?.started -= Double(g * 60); e.block?.activeSeconds = Double(g * 60)
            e.stopBlock(completed: true)
            let firstCard = e.card
            check(firstCard?.xp?.parts == ["\(g) min on task", "+10 finished", "+25 today counts"] && firstCard?.xp?.to == g + 35
                  && ([firstCard?.title ?? ""] + (firstCard?.lines.map(\.text) ?? [])).contains("Badge: First lock-in"), "first card: \(String(describing: firstCard))")
            e.card = nil
            let before = e.rewards().xp
            let long = min(480, max(120, Rewards.levelStart(Rewards.level(of: before) + 1) - before))
            e.startSession(task: "Long haul", minutes: long, apps: ["Pages"]); e.card = nil
            e.block?.started -= Double(long * 60); e.block?.activeSeconds = Double(long * 60)
            e.stopBlock(completed: true)
            check(e.card?.icon.hasPrefix("emblem:") == true && e.card?.lines.contains { $0.text == "Badge: Marathon" } == true, "level and badge on one card: \(String(describing: e.card))")
            e.card = nil
            UserDefaults.standard.removeObject(forKey: "rewardLevel")

            try! savedLog.write(to: Paths.log)
            plan([])
            try? FileManager.default.removeItem(at: Paths.tasks); e.listTasks = []
            e.todayMinutes = savedMinutes
            UserDefaults.standard.removeObject(forKey: Integrity.mirrorName(Paths.dir))
        }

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

        // Timing fixes: tonight's times after midnight, a freed slot runs to the end of its break, sessions that lose
        // their time say so and get it back, "Ignore today" and deleting free a slot at once, tomorrow's calendar.
        do {
            let next = cal.date(byAdding: .day, value: 1, to: todayD)!
            let nine = cal.date(bySettingHour: 9, minute: 0, second: 0, of: todayD)!
            func at(_ s: String) -> Date { parsePlanTime(s, day: todayD)! }
            func todo(_ id: String, _ start: String, _ min: Int, pinned: Bool? = nil, done: Bool = false) -> Todo {
                Todo(id: id, task: id, minutes: min, start: start, done: done, pinned: pinned)
            }
            func starts(_ l: [Todo]) -> [String] { l.map { $0.start ?? "" } }
            func start(_ id: String) -> Date? { e.todos.first { $0.id == id }.flatMap { parsePlanTime($0.start ?? "") } }

            // A plan day runs 4am to 4am: its 00:30 is tonight, so it sorts after 23:55 and the timeline lists it last.
            check(parsePlanTime("00:30", day: todayD) == cal.date(bySettingHour: 0, minute: 30, second: 0, of: next)
                  && parsePlanTime("04:00", day: todayD) == cal.date(bySettingHour: 4, minute: 0, second: 0, of: todayD)
                  && parsePlanTime("9:5x", day: todayD) == nil, "before 4am is tonight")
            let mixed = [todo("late", "00:15", 30), todo("u", "", 30), todo("a", "15:00", 30), todo("d", "", 30, done: true), todo("b", "23:55", 30)]
            check(TodoDoc.sorted(mixed).map(\.id) == ["d", "a", "b", "late", "u"], "plan-day order: \(TodoDoc.sorted(mixed).map(\.id))")
            let ev = CalEvent(id: "ev", title: "Ev", start: at("16:00"), end: at("17:00"), allDay: false, recurring: false)
            let merged = PlanEntry.merge(todos: [todo("late", "00:15", 30), todo("a", "15:00", 30)], events: [ev]).map(\.id)
            check(merged == ["ta", "eev", "tlate"], "timeline order: \(merged)")
            let evNext = CalEvent(id: "en", title: "En", start: parsePlanTime("16:00", day: next)!, end: parsePlanTime("17:00", day: next)!,
                                  allDay: false, recurring: false)
            let mergedNext = PlanEntry.merge(todos: [todo("late", "00:15", 30), todo("a", "15:00", 30)], events: [evNext], day: next).map(\.id)
            check(mergedNext == ["ta", "een", "tlate"], "tomorrow's timeline lines up with tomorrow's events: \(mergedNext)")

            // A plan that runs past midnight (finish 1am) is left as it is when re-timed, a time you set included.
            let late = TodoDoc.sorted([todo("a", "22:00", 60), todo("b", "23:15", 60), todo("c", "00:20", 30, pinned: true)])
            var r = TodoDoc.retimed(late, from: at("21:00"), busy: [], dayEnd: at("01:00"), now: at("21:00"))
            check(starts(r) == ["22:00", "23:15", "00:20"] && r[2].pinned == true, "after midnight is tonight, not this morning: \(starts(r))")
            let event = [(at("23:00"), at("00:30"))]
            r = TodoDoc.retimed([todo("a", "22:30", 25), todo("b", "23:00", 25)], from: at("21:00"), busy: event, dayEnd: at("01:00"), now: at("21:00"))
            let again = TodoDoc.retimed(TodoDoc.sorted(r), from: at("21:01"), busy: event, dayEnd: at("01:00"), now: at("21:01"))
            check(starts(r) == ["22:30", "00:30"] && starts(again) == starts(r), "pushed past midnight, it stays put next time: \(starts(r)) \(starts(again))")

            // Finished a 60-minute session half an hour early: the one planned after its 12-minute break moves up.
            r = TodoDoc.retimed([todo("A", "09:00", 60, done: true), todo("B", "10:15", 30)], from: at("09:35"), busy: [], dayEnd: at("23:30"),
                                now: at("09:30"), freed: (at("09:00"), at("10:00")), breakAfter: cfg.breakAfter)
            check(starts(r) == ["09:00", "09:35"], "the freed slot runs to the end of its break: \(starts(r))")

            // A session that no longer fits says so (ahead of its note), and gets a time back once there's room, and its
            // note; plain to-dos stay "any time".
            var noted = todo("x", "09:00", 60); noted.why = "Hardest first"
            r = TodoDoc.retimed([noted, todo("u", "", 30)], from: nine, busy: [], dayEnd: at("09:30"), now: nine)
            check(starts(r) == ["", ""] && r[0].why == TodoDoc.noRoom + " · Hardest first" && r[1].why == "", "no room: \(r.map { $0.why ?? "" })")
            check(TodoDoc.retimed(r, from: nine, busy: [], dayEnd: at("09:30"), now: nine) == r, "still no room: nothing changes")
            r = TodoDoc.retimed(r, from: nine, busy: [], dayEnd: at("11:00"), now: nine)
            check(starts(r) == ["09:00", ""] && r[0].why == "Hardest first", "room again: \(starts(r)) \(r.map { $0.why ?? "" })")
            r = TodoDoc.retimed([todo("p", "00:00", 60), todo("s", "09:00", 60)], from: nine, busy: [], dayEnd: at("09:30"), now: nine, pack: true)
            check(starts(r) == ["", ""] && r[0].why == "" && r[1].why == TodoDoc.noRoom,
                  "the plan box's 00:00 (no time yet) stays any time, a session says so: \(r.map { $0.why ?? "" })")
            var waiting = todo("w", "", 30); waiting.why = TodoDoc.noRoom
            r = TodoDoc.retimed([waiting, todo("t", "10:00", 30)], from: nine, busy: [], dayEnd: at("23:30"), now: nine)
            check(starts(r) == ["10:35", "10:00"], "one waiting for room never pushes a timed one: \(starts(r))")

            // After midnight today's finish is still last night's; tomorrow is timed around tomorrow's calendar.
            let lateNight = cal.date(bySettingHour: 0, minute: 30, second: 0, of: next)!
            try! json(["date": today(), "items": []]).write(to: Paths.todos)
            e.reloadTodos()
            check(e.bounds(.today, now: lateNight).end == at("23:30"), "today's finish after midnight: \(e.bounds(.today, now: lateNight).end)")
            try! json(["date": today(), "items": [], "shape": ["breaks": [], "finish": "01:00"],
                       "tomorrow": [["id": "t", "task": "t", "minutes": 60, "start": "12:00"]],
                       "tomorrow_shape": ["breaks": [["start": "12:30", "minutes": 60]], "finish": "18:00"]]).write(to: Paths.todos)
            e.reloadTodos()
            check(e.bounds(.today, now: lateNight).end == at("01:00"), "a 1am finish is tonight's")
            e.tomorrowEvents = [CalEvent(id: "m", title: "Meeting", start: parsePlanTime("13:30", day: next)!, end: parsePlanTime("14:00", day: next)!,
                                         allDay: false, recurring: false)]
            e.shiftPlan(from: next, day: .tomorrow)
            check(e.tomorrow.first?.start == "14:00", "past tomorrow's break and its meeting: \(starts(e.tomorrow))")
            e.tomorrowEvents = []

            // On the clock (from 5am to 10pm, so the times used stay inside today's plan day):
            if (Stats.dayStartsAt + 1..<22).contains(cal.component(.hour, from: Date())) {
                let base = Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 + 60) / 300).rounded(.up) * 300)
                func T(_ m: Int) -> Date { base.addingTimeInterval(Double(m) * 60) }
                func setToday(_ items: [Todo], finish: String = "03:00") {
                    var d = TodoDoc(date: today(), items: items); d.shape = DayShape(breaks: [], finish: finish)
                    d.sortItems(); d.save(); e.reloadTodos()
                }
                e.card = nil; e.block = nil

                // "Ignore today" frees the class's slot right away; back on the plan, sessions go around it again.
                let cls = CalEvent(id: "cls", title: "Class", start: T(60), end: T(120), allDay: false, recurring: true)
                e.events = [cls]
                setToday([todo("a", hhmm(T(5)), 45), todo("b", hhmm(T(120)), 45)])
                e.setSkipped(cls, true)
                check(start("b") == T(60), "ignoring a class moves the session behind it into its slot: \(starts(e.todos))")
                e.setSkipped(cls, false)
                check(start("b").map { $0 >= cls.end } == true, "back on the plan, it's planned around: \(starts(e.todos))")
                e.events = []

                // Deleting a session pulls up the one queued behind it; a to-do without a time stays that way.
                setToday([todo("a", hhmm(T(5)), 60), todo("b", hhmm(T(80)), 30), todo("x", "", 30)])
                e.deleteTodo("a")
                check(start("b").map { $0 <= T(5) } == true && e.todos.first { $0.id == "x" }?.start == "", "deleting pulls the plan up: \(starts(e.todos))")

                // Catching up after a missed start says how many sessions no longer fit before the finish.
                setToday([todo("m", hhmm(T(-15)), 30), todo("n", hhmm(T(30)), 30), todo("o", hhmm(T(70)), 30)], finish: hhmm(T(100)))
                e.flash = nil
                e.catchUp()
                check(e.todos.first { $0.id == "o" }.map { ($0.start ?? "").isEmpty && $0.why == TodoDoc.noRoom } == true
                      && e.flash?.text.contains("1 won't fit before") == true && e.planNote?.contains("won't fit before") == true,
                      "says what didn't fit: \(starts(e.todos)) \(e.flash?.text ?? "no flash")")

                // A time you set for tonight after midnight (finish 1am) isn't "this morning": it stays, and isn't next.
                setToday([todo("call", "00:15", 30, pinned: true), todo("p", hhmm(T(-15)), 30)], finish: "01:00")
                e.catchUp()
                check(e.todos.first { $0.id == "call" }.map { $0.start == "00:15" && $0.pinned == true } == true && e.nextTodo?.id == "p",
                      "tonight's call stays put: \(starts(e.todos)), next \(e.nextTodo?.id ?? "")")

                // Finished a 60-minute session after 20 minutes: the next one, planned after its break, moves up too.
                let began = Date().addingTimeInterval(-20 * 60)
                let after = Date(timeIntervalSince1970: ((began.timeIntervalSince1970 + 72 * 60) / 300).rounded(.up) * 300)
                setToday([todo("A", hhmm(began), 60), todo("B", hhmm(after), 30)])
                var b = ActiveBlock(kind: "focus", name: "A", task: "A", todoId: "A", started: began.timeIntervalSince1970,
                                    ends: began.timeIntervalSince1970 + 3600, minutes: 60, offSeconds: 0)
                b.activeSeconds = 1200; b.offlineSeconds = 0; b.idleSeconds = 0
                e.block = b
                e.stopBlock(completed: true, silent: true, how: "finished")
                check(start("B").map { $0 <= Date().addingTimeInterval(10 * 60) } == true, "no hole after finishing early: B at \(starts(e.todos))")
                e.card = nil; e.flash = nil
            }
            try! json(["date": today(), "items": []]).write(to: Paths.todos)
            e.reloadTodos()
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

            // Finishing its session (all of it) ticks it off the list; finishing it on the list takes the session off the plan.
            try! json(["date": today(), "items": []]).write(to: Paths.todos)
            var ta = task("a"), tb = task("b"); ta.minutes = 30; tb.minutes = 30
            TaskListDoc(tasks: [ta, tb]).save()
            e.reloadTodos()
            try! json(["date": today(), "items": [["id": "pa", "task": "a", "minutes": 30, "task_id": "a"],
                                                  ["id": "pb", "task": "b", "minutes": 30, "task_id": "b"]]]).write(to: Paths.todos)
            e.reloadTodos()
            e.setDone("pa", true)
            check(e.listTasks.first { $0.id == "a" }?.isDone == true, "a session done ticks its list task")
            e.setListDone("b", true)
            check(!e.todos.contains { $0.id == "pb" }, "a list task done takes its open session off the plan")
            e.setListDone("b", false)
            check(e.listTasks.first { $0.id == "b" }?.isDone == false, "and back")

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
            // 3.1: the energy picker is gone, so a level an older version saved doesn't shorten anything (typed lengths stay).
            e.addTodo(task: "Long essay", minutes: 60, start: "", day: .tomorrow)
            e.arrangeDay(.tomorrow)
            check(e.tomorrow.first { $0.task == "Long essay" }.map { $0.minutes == 60 && $0.full == nil } == true, "an old low level is ignored: \(e.tomorrow.map { "\($0.task) \($0.minutes)" })")
            check(e.tomorrow.first?.task == "Long essay", "hardest first")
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
            check(e.freeTimeEarned, "by default free time unlocks at the goal")
            e.cfg.earn_until = "plan"
            check(!e.freeTimeEarned && e.earnLeft.contains("Stats review"), "goal met but the plan isn't done: still earning (\(e.earnLeft))")
            e.noteMissed(e.todos[0], how: "ignored")
            check(e.todos[0].missed == 1 && Stats.load().missedCount(Stats.today) == 1, "a missed session is logged and marked")
            e.setDone("m1", true)
            check(e.freeTimeEarned, "plan done and goal met: free time")
            e.cfg.earn_until = nil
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
            check(PlanOps.direct("push leetcode to tomorrow", items: plan)?.map { "\($0.action) \($0.id)" } == ["tomorrow d"], "direct: tomorrow")
            check(PlanOps.direct("did stats and reading, add review notes 30", items: plan)?.map(\.action) == ["done", "done", "add"], "direct: several edits in one line")
            check(PlanOps.direct("do reading before stats", items: plan)?.map { "\($0.action) \($0.id) \($0.otherId)" } == ["before c b"], "direct: before")
            check(PlanOps.direct("put the hardest stuff first", items: plan) == nil, "priorities go to the model")
            check(PlanOps.direct("done physics", items: plan) == nil && PlanOps.direct("done leet", items: plan)?.first?.id == "d"
                  && PlanOps.direct("move reading to 9", items: plan)?.first?.time == "09:00", "strict: unknown names go to the model, short forms match")
            let said = "reading before stats"
            let swapped = PlanOps.apply(PlanOps.repair([PlanOp(action: "after", item: "Stats practice problems", other: "History reading")], text: said, items: plan), to: plan, list: [], text: said)
            check(swapped.items.map(\.id) == ["a", "c", "b", "d"], "the item named first moves: \(swapped.items.map(\.id))")
            let fixed = PlanOps.repair([PlanOp(action: "move", item: "LeetCode binary search", time: "16:45")], text: "push leetcode to tomorrow", items: plan)
            check(fixed.first?.action == "tomorrow", "their words fix the model's slip")
            check(PlanOps.apply([PlanOp(action: "add", item: "anything")], to: plan, list: [], text: "what should I do next?").items == plan, "questions change nothing")
            var lt = ListTask(id: "L", title: "Linear algebra exam review"); lt.minutes = 120
            let fromList = PlanOps.apply([PlanOp(action: "add", item: "lin alg exam review"), PlanOp(action: "add", item: "review notes")], to: plan, list: [lt], text: "")
            check(fromList.fromList.map(\.id) == ["L"] && fromList.items.contains { $0.task == "review notes" }, "list tasks come from the list; new ones stay new")
            let late = PlanClock(now: 18 * 60)
            check(PlanOps.time("8", clock: late) == "20:00" && PlanOps.time("08:00", clock: late) == "20:00" && PlanOps.time("21:15", clock: late) == "21:15"
                  && PlanOps.time("8am", clock: late, text: "at 8am") == "08:00", "evening times")
            let model = PlanOps.repair([PlanOp(action: "add", item: "gym", minutes: 45, time: "18:00"), PlanOp(action: "move", item: "History reading", time: "")],
                                       text: "add gym and do reading later", items: plan, clock: late)
            check(model.map { "\($0.action) \($0.time)" } == ["add ", "last "], "made-up times dropped, a timeless move is last: \(model)")
            // The model's near misses: an edit has to be about a plan item they named, by a word and by its number.
            let numbered = [Todo(id: "l7", task: "CS 3500 lecture 7", minutes: 60, start: "10:00"), Todo(id: "n15", task: "Chapter 15 notes", minutes: 45, start: "11:15")]
            check(PlanOps.repair([PlanOp(action: "done", item: "CS 3500 lecture 7")], text: "done lecture 8", items: numbered).isEmpty, "lecture 8 isn't lecture 7")
            check(PlanOps.repair([PlanOp(action: "remove", item: "Chapter 15 notes")], text: "remove chapter 16 notes", items: numbered).isEmpty, "chapter 16 isn't 15")
            check(PlanOps.repair([PlanOp(action: "done", item: "CS 3500 lecture 7")], text: "done 3500", items: numbered).count == 1, "its own number")
            check(PlanOps.repair([PlanOp(action: "move", item: "CS 3500 lecture 7", time: "15:00")], text: "push lecture back 30 min to 3", items: numbered).count == 1,
                  "lengths and times aren't names")
            check(PlanOps.repair([PlanOp(action: "done", item: "Stats practice problems")], text: "done physics", items: plan).isEmpty, "not named at all")
            check(PlanOps.repair([PlanOp(action: "done", item: "History reading")], text: "finished that", items: plan).count == 1, "\"that\": trust it")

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

        // The tick redraws only what shows a running time: Clock publishes it; Engine, which every view watches, doesn't.
        do {
            var engineFires = 0, clockFires = 0
            let a = e.objectWillChange.sink { _ in engineFires += 1 }, b = Clock.shared.objectWillChange.sink { _ in clockFires += 1 }
            for _ in 0..<3 { e.now = Date(); Clock.shared.now = e.now }
            check(engineFires == 0 && clockFires == 3, "the tick publishes on Clock, not Engine: Engine \(engineFires)x, Clock \(clockFires)x")
            a.cancel(); b.cancel()
        }

        // Settings pages save only what was edited on them: the window's copy (it lives as long as the app) doesn't put
        // back what setup or "Don't ask again" changed meanwhile, and reload() catches up without losing an edit.
        do {
            let saved = try! Data(contentsOf: Paths.config)
            let page = SettingsModel()
            editConfig { $0["lockin_apps"] = ["Zed"]; $0["ask_day_shape"] = false; $0["blocking"] = "cover" }   // setup, elsewhere
            page.statsGoal = 35
            page.save(includeKey: false)
            var c = Config.load()!
            check(c.lockin_apps == ["Zed"] && c.ask_day_shape == false && c.blocking == "cover" && c.stats_goal == 35,
                  "an old settings copy saves only its own edit: \(c.lockin_apps ?? []), \(String(describing: c.ask_day_shape)), \(c.blocking ?? "")")
            page.weekGoal = 6   // edited here, not saved yet
            editConfig { $0["morning_gate"] = false; $0["stats_week_goal"] = 3 }
            page.reload()
            check(page.lockinApps == ["Zed"] && !page.askDayShape && page.blocking == "cover" && !page.morningGate && page.weekGoal == 6,
                  "reload picks up changes from elsewhere and keeps the unsaved edit")
            page.save(includeKey: false)
            c = Config.load()!
            check(c.stats_week_goal == 6 && c.morning_gate == false && c.lockin_apps == ["Zed"], "the edit saves; the rest stays: \(String(describing: c.stats_week_goal))")
            try! saved.write(to: Paths.config); e.reloadConfig()
        }

        // "Clear today" takes the open sessions and the chat; what's done, habits and repeating sessions stay.
        do {
            try! json(["date": today(), "items": [["id": "o", "task": "Open one", "minutes": 30, "start": "10:00"],
                                                  ["id": "d", "task": "Done one", "minutes": 30, "done": true],
                                                  ["id": "r", "task": "Repeat", "minutes": 20, "source": "routine", "ref": "r1"],
                                                  ["id": "h", "task": "Habit", "minutes": 15, "source": "habit", "ref": "h1"]],
                       "chat": [["role": "user", "text": "plan my day"]]]).write(to: Paths.todos)
            e.reloadTodos()
            e.clearDay(.today)
            check(e.todos.map(\.id).sorted() == ["d", "h", "r"] && e.chat.isEmpty, "clear keeps done, habits and repeats: \(e.todos.map(\.id))")
            try! json(["date": today(), "items": []]).write(to: Paths.todos); e.reloadTodos()
        }

        // Breaks: taking one out pulls the session behind it into the freed time, and Skip isn't remembered as your
        // usual day (the next morning's form still starts from it). On tomorrow, so the time of day can't matter.
        do {
            try! json(["date": today(), "items": [],
                       "tomorrow": [["id": "m", "task": "Morning block", "minutes": 60, "start": "11:00"],
                                    ["id": "a", "task": "After lunch", "minutes": 30, "start": "13:05"]],
                       "tomorrow_shape": ["breaks": [["start": "12:00", "minutes": 60]]]]).write(to: Paths.todos)
            e.reloadTodos()
            let usual = DayShape(breaks: [.init(start: "12:30", minutes: 45)], finish: "18:00")
            DayShape.last = usual
            e.setShape(DayShape(), day: .tomorrow, remember: false)
            let after = e.tomorrow.first { $0.id == "a" }?.start ?? ""
            check(after < "13:05" && after >= "12:00", "a removed break's time gets used: \(e.tomorrow.map { $0.start ?? "" })")
            check(DayShape.last == usual, "Skip keeps your usual breaks for next time")
            // Nothing before the break: the afternoon moves up to where the break was, not to the start of the day.
            try! json(["date": today(), "items": [],
                       "tomorrow": [["id": "a", "task": "After lunch", "minutes": 30, "start": "13:05"],
                                    ["id": "c", "task": "Right behind it", "minutes": 30, "start": "13:40"],
                                    ["id": "z", "task": "Evening", "minutes": 30, "start": "19:00"]],
                       "tomorrow_shape": ["breaks": [["start": "12:00", "minutes": 60]]]]).write(to: Paths.todos)
            e.reloadTodos()
            e.setShape(DayShape(), day: .tomorrow, remember: false)
            let st = Dictionary(uniqueKeysWithValues: e.tomorrow.map { ($0.id, $0.start ?? "") })
            check(st["a"] == "12:00" && st["c"]! > "12:00" && st["c"]! < "13:40" && st["z"] == "19:00",
                  "the sessions behind a removed break move into it, the rest stay: \(st)")
            check(e.planNote?.hasPrefix("Moved 2 sessions") == true, "counts what moved: \(e.planNote ?? "")")
            UserDefaults.standard.removeObject(forKey: "lastDayShape")
            try! json(["date": today(), "items": []]).write(to: Paths.todos); e.reloadTodos()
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
            e.block?.started -= 180
            e.stopBlock(completed: false, silent: true); e.card = nil
            check(readLog().last { $0["type"] as? String == "block_end" }?["offline"] as? Bool == true, "logged for next time")
        }

        // The to-do list: typing tasks in the way people write them, a task finished only when its work is done, one
        // sitting at a time from the list, the week spread in real sessions, leftovers.
        do {
            e.weekPlanTask?.cancel(); e.weekPlanTask = nil
            let weekPlanWas = e.cfg.week_plan
            e.cfg.week_plan = false   // no re-planning of the week in the background while these run
            let wed = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15))!   // a Wednesday afternoon
            func one(_ s: String) -> ListTask? { TaskList.parse(s, now: wed).first }
            func show(_ t: ListTask?) -> String { t.map { "\($0.title)|\($0.due ?? "-")|\($0.due_at ?? "-")|\($0.minutes ?? 0)" } ?? "nil" }

            // A pasted list: markers come off, only a deeper line is notes, a line with just a date joins the task above
            // it, a header goes; "* " on every line is a bullet, not a star.
            let pasted = TaskList.parse("To do:\n- Read chapter 4\n- Problem set 3\n  Due Dec 15 at 11:59pm | 10 pts\n• Lab writeup 2h\n    measure the angles first\n1. essay draft due fri\n2) call mom", now: wed)
            check(pasted.map(\.title) == ["Read chapter 4", "Problem set 3", "Lab writeup", "essay draft", "call mom"], "a pasted list: \(pasted.map(\.title))")
            check(pasted.count == 5 && pasted[1].due == "2026-12-15" && pasted[1].due_at == "23:59" && pasted[0].notes == "" && pasted[1].notes == ""
                  && pasted[2].minutes == 120 && pasted[2].notes == "measure the angles first", "date lines and notes: \(pasted.map(show))")
            let bullets = TaskList.parse("* one 30m\n* two due fri", now: wed)
            check(bullets.map(\.title) == ["one", "two"] && !bullets.contains(where: \.isStarred), "bullets, not stars")
            // Commas split tasks that each have a date or length; punctuation after a date or length is fine.
            let two = TaskList.parse("physics midterm due thu 5h, essay due wed 9am 2h", now: wed)
            check(two.map(show) == ["physics midterm|2026-12-10|-|300", "essay|2026-12-16|09:00|120"], "two tasks on a line: \(two.map(show))")
            check(TaskList.parse("eggs, milk, bread due fri", now: wed).map(\.title) == ["eggs, milk, bread"], "commas in one task's title")
            check(show(one("essay due Dec 15, 2026")) == "essay|2026-12-15|-|0" && one("study 2h.")?.title == "study"
                  && one("study 30m, then rest")?.title == "study, then rest" && one("call mom, 15m")?.minutes == 15, "punctuation: \(show(one("study 2h.")))")
            // A date that doesn't exist isn't one; a few weeks back is overdue, months back is next year's.
            check(one("lab due 2/30")?.due == nil && one("lab due 4/31")?.due == nil, "no Feb 30, no Apr 31")
            check(one("reading due 11/20")?.due == "2026-11-20" && one("reading due 9/1")?.due == "2027-09-01", "overdue vs next year")
            // Times: a.m./p.m.; a weekday whose time went by today means next week; only a time is today, or tomorrow.
            check(show(one("quiz due wed 9 a.m.")) == "quiz|2026-12-16|09:00|0" && show(one("quiz due wed 8pm")) == "quiz|2026-12-09|20:00|0", "wed 9am went by")
            check(show(one("pset by 5pm")) == "pset|2026-12-09|17:00|0" && show(one("pset by 2pm")) == "pset|2026-12-10|14:00|0", "only a time")
            check(one("pset due fri at 11:59 p.m.")?.due_at == "23:59" && one("pset due mon at noon")?.due_at == "12:00"
                  && one("pset due fri midnight")?.due_at == "23:59", "p.m., noon, midnight")
            // Words only go when a length leaves them hanging.
            check(one("for loop practice 30m")?.title == "for loop practice" && one("jobs to apply for")?.title == "jobs to apply for"
                  && one("check in on grandma")?.title == "check in on grandma", "words away from a length stay")
            check(one("study for 2 hours")?.title == "study" && one("2 hours of reading")?.title == "reading", "words a length leaves hanging go")
            for (s, d) in [("pset due next fri", "2026-12-18"), ("pset due: fri", "2026-12-11"), ("pset (due fri)", "2026-12-11"), ("pset due on fri", "2026-12-11"),
                           ("pset due by fri", "2026-12-11"), ("pset by this fri", "2026-12-11"), ("pset due Dec 15th", "2026-12-15"),
                           ("pset due 15th of december", "2026-12-15"), ("pset due 12/15/2026", "2026-12-15"), ("pset due 12/15/26", "2026-12-15"),
                           ("pset due tmr", "2026-12-10"), ("pset due weds", "2026-12-09"), ("pset due eod", "2026-12-09"), ("pset due monday at 9", "2026-12-14"),
                           ("pset due the 15th", "2026-12-15"), ("pset due the 3rd", "2027-01-03")] {
                check(one(s)?.title == "pset" && one(s)?.due == d, "\(s): \(show(one(s)))")
            }
            for (s, m) in [("study 1h 30m", 90), ("study 1 hour 30 minutes", 90), ("study 1h30", 90), ("study 1h30m", 90), ("study ~2h", 120),
                           ("study (2h)", 120), ("study 1-2 hours", 120), ("study 12 hours", 720), ("study 3 min", 5)] {
                check(one(s)?.title == "study" && one(s)?.minutes == m, "\(s): \(show(one(s)))")
            }
            // No number crashes it: 25 digits is neither a length nor a date.
            let digits = String(repeating: "9", count: 25)
            for s in ["task \(digits)m", "task \(digits) hours", "task due \(digits)/12", "task due 12/\(digits)", "task due dec \(digits)"] {
                check(one(s).map { $0.minutes == nil && $0.due == nil } == true, "\(s): \(show(one(s)))")
            }
            check(Estimate.minutes("lectures 1-\(digits)") > 0, "a huge lecture range")
            // Exams and estimates go by whole words.
            check(ListTask.examLike("econ final") && ListTask.examLike("stats test") && !ListTask.examLike("final project") && !ListTask.examLike("final paper due")
                  && !ListTask.examLike("unit test the parser") && !ListTask.examLike("test drive"), "a final project or a unit test isn't an exam")
            do {
                // Deadline capture: "by fri", "due 12/15 5pm", and an exam's date without "due".
                check(show(one("pset by fri")) == "pset|2026-12-11|-|0" && show(one("lab report due 12/15 5pm")) == "lab report|2026-12-15|17:00|0", "by fri, due 12/15 5pm: \(show(one("lab report due 12/15 5pm")))")
                for (s, r) in [("exam thu", "exam|2026-12-10|-|0"), ("econ final dec 15", "econ final|2026-12-15|-|0"), ("chem midterm on fri 9am", "chem midterm|2026-12-11|09:00|0"),
                               ("Quiz 3 Dec 15", "Quiz 3|2026-12-15|-|0"), ("stats test tomorrow", "stats test|2026-12-10|-|0"), ("bio quiz wed 9am", "bio quiz|2026-12-16|09:00|0")] {
                    check(show(one(s)) == r, "\(s): \(show(one(s)))")
                }
                check(one("final project fri")?.due == nil && one("read sat morning notes")?.due == nil, "only an exam's line takes a bare date")
                let examLines = TaskList.parse("physics midterm thu, essay due wed 2h", now: wed)
                check(examLines.map(show) == ["physics midterm|2026-12-10|-|0", "essay|2026-12-09|-|120"], "an exam date splits a line: \(examLines.map(show))")
                // Calendar deadlines are suggestions: deadline-like, not repeating, within two weeks, not already listed or seen.
                func ev(_ title: String, _ days: Int, hour: Int = 9, recurring: Bool = false, allDay: Bool = false) -> CalEvent {
                    let st = cal.date(byAdding: .day, value: days, to: cal.date(bySettingHour: hour, minute: 0, second: 0, of: wed)!)!
                    return CalEvent(id: "\(title)\(days)", title: title, start: st, end: st.addingTimeInterval(3600), allDay: allDay, recurring: recurring)
                }
                let evs = [ev("Physics Final", 2), ev("Weekly quiz section", 1, recurring: true), ev("Dinner", 1), ev("Essay due", 3, allDay: true),
                           ev("Chem exam", 20), ev("Bio midterm", 4), ev("Old quiz", -2)]
                var listed = ListTask(id: "b", title: "study for bio midterm"); listed.due = "2026-12-13"
                let sug = DeadlineSuggest.suggestions(evs, tasks: [listed], seen: [], now: wed)
                check(sug.map(\.title) == ["Physics Final", "Essay due"] && sug[0].day == "2026-12-11" && sug[0].at == "09:00" && sug[1].at == nil,
                      "calendar suggestions: \(sug)")
                check(DeadlineSuggest.suggestions(evs, tasks: [listed], seen: [sug[0].id], now: wed).map(\.title) == ["Essay due"], "a dismissed one isn't offered again")
                let fromCal = DeadlineSuggest.task(sug[0], now: wed)
                check(fromCal.due == "2026-12-11" && fromCal.due_at == "09:00" && fromCal.isExam, "a suggestion taken is a dated exam")
                // Timed practice: "solved 696" schedules redos a day and three days on; solving again ticks one off.
                check(Practice.solved("solved 696") == "696" && Practice.solved("Solved two sum!") == "two sum" && Practice.solved("i just solved lc 42.") == "lc 42"
                      && Practice.solved("leetcode solved 696") == nil && Practice.solved("solved") == nil && Practice.solved("solved a, b") == nil, "reads solved X")
                let p1 = Practice.apply("696", to: [], now: wed)
                check(p1.tasks.map(\.title) == ["Redo 696", "Redo 696"] && p1.tasks.map { $0.due ?? "" } == ["2026-12-10", "2026-12-12"]
                      && p1.tasks.allSatisfy { $0.notes == "Trigger: …\nTechnique: …" && $0.steps == [] }, "two redos with the notes template: \(p1.tasks.map(show))")
                let p2 = Practice.apply("696", to: p1.tasks, now: wed)
                check(p2.added.isEmpty && p2.tasks.count == 2 && p2.tasks[0].isDone && !p2.tasks[1].isDone && p2.note.contains("1 more"), "solving again does the soonest redo")
                let ci = Practice.checkIns
                check(Practice.due(ci, elapsed: 9.5, length: 30, shown: []) == nil && Practice.due(ci, elapsed: 10, length: 30, shown: [])?.minutes == 10
                      && Practice.due(ci, elapsed: 21, length: 30, shown: [10])?.minutes == 20 && Practice.due(ci, elapsed: 25, length: 30, shown: [10, 20]) == nil
                      && Practice.due(ci, elapsed: 20, length: 10, shown: []) == nil, "check-ins at 10 and 20, once each, only inside the session")
                let tpl = Practice.template(taken: ["leetcode / practice problems"])
                check(tpl.name == "leetcode / practice problems 2" && tpl.check_ins?.map(\.minutes) == [10, 20], "the practice template")
                let enc = try! JSONDecoder().decode(Preset.self, from: JSONEncoder().encode(tpl))
                check(enc.check_ins == tpl.check_ins && (try? JSONDecoder().decode(Preset.self, from: Data(#"{"name":"x","minutes":30}"#.utf8)))?.check_ins == nil, "check-ins round-trip, optional")
            }
            check(Estimate.minutes("lectures 2-4") == Estimate.padded(90) && Estimate.minutes("get ready") == Estimate.padded(30)
                  && Estimate.minutes("final project") == Estimate.padded(90), "lectures 2-4 are three; \"ready\" isn't reading; a final project isn't an exam")

            // Finishing: one 90-minute sitting of a 2-hour task counts 90 minutes and leaves it open; the last 30 finish
            // it, and its other open sessions this week come off. Taking a tick back takes back exactly what it added.
            func session(_ id: String, _ tid: String, _ minutes: Int, auto: Bool = false) -> Any {
                var t = Todo(id: id, task: tid, minutes: minutes, start: "", task_id: tid); t.auto = auto ? true : nil
                return try! JSONSerialization.jsonObject(with: JSONEncoder().encode(t))
            }
            func listTask(_ id: String, _ minutes: Int) -> ListTask {
                var t = ListTask(id: id, title: id, created: today()); t.minutes = minutes; t.estimated = false; return t
            }
            func lt(_ id: String) -> ListTask? { e.listTasks.first { $0.id == id } }
            let d3 = PlanDay(3).key()
            TaskListDoc(tasks: [listTask("T", 120), listTask("U", 60), listTask("V", 60)]).save()
            try! json(["date": today(), "items": [session("t1", "T", 90), session("t2", "T", 30), session("u1", "U", 30)], "tomorrow": [session("t3", "T", 45)],
                       "later": [d3: [session("t4", "T", 40, auto: true), session("u2", "U", 30, auto: true)]]]).write(to: Paths.todos)
            e.reloadTodos()
            e.setDone("t1", true)
            check(lt("T").map { !$0.isDone && $0.worked == 90 } == true, "one sitting counts its minutes: \(String(describing: lt("T")?.worked))")
            e.setDone("t1", false)
            check(lt("T").map { !$0.isDone && ($0.worked ?? 0) == 0 } == true, "taken back: exactly what it added comes off")
            e.setDone("t1", true); e.setDone("t2", true)
            let week = TodoDoc.load().week.map(\.todo).filter { $0.task_id == "T" }
            check(lt("T").map { $0.isDone && $0.worked == 120 } == true, "the last of it finishes the task")
            check(week.map(\.id).sorted() == ["t1", "t2"] && week.allSatisfy(\.isDone), "its other open sessions come off, the week planner's too: \(week.map(\.id))")
            // Opened again, nothing else changes: the minutes stay, its sessions stay ticked, and they don't finish it again.
            e.setListDone("T", false)
            e.reloadTodos()
            check(lt("T").map { !$0.isDone && $0.worked == 120 } == true && e.todos.filter { $0.task_id == "T" }.allSatisfy(\.isDone), "opened again: \(show(lt("T")))")
            // Finished on the list: its open sessions come off every day, and nothing is counted as worked.
            e.setListDone("U", true)
            check(!TodoDoc.load().week.contains { $0.todo.task_id == "U" } && lt("U")?.worked == nil, "finished on the list")
            // Ticked off elsewhere (the AI planner writes the plan): counted the same, once; taken back there, taken back.
            try! json(["date": today(), "items": [session("v1", "V", 60)]]).write(to: Paths.todos)
            e.reloadTodos()
            var elsewhere = TodoDoc.load(); elsewhere.update("v1") { $0.done = true }; elsewhere.save()
            e.reloadTodos(); e.reloadTodos()
            check(lt("V").map { $0.isDone && $0.worked == 60 } == true, "ticked off by the AI planner, counted once: \(String(describing: lt("V")?.worked))")
            elsewhere = TodoDoc.load(); elsewhere.update("v1") { $0.done = false }; elsewhere.save()
            e.reloadTodos()
            check(lt("V").map { !$0.isDone && ($0.worked ?? 0) == 0 } == true, "and taken back there")

            // Planning from the list: one sitting (what's left, 90 minutes at most), timed today. An open session anywhere
            // this week means it's planned, except the week planner's on other days; a ticked-off one doesn't.
            TaskListDoc(tasks: [listTask("P", 150), listTask("Q", 60), listTask("R", 60)]).save()
            try! json(["date": today(), "items": [], "tomorrow": [session("r1", "R", 30)], "later": [d3: [session("q1", "Q", 30, auto: true)]]]).write(to: Paths.todos)
            e.reloadTodos()
            func plan(_ ids: [String]) {
                e.planFromList(e.listTasks.filter { ids.contains($0.id) }, day: .today)
                while e.planning { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            }
            let canTime = cal.isDate(Stats.day(of: Date()), inSameDayAs: Date()) && e.events.isEmpty && e.freeMinutes(.today) >= 150
            plan(["P", "Q", "R"])
            let p1 = e.todos.filter { $0.task_id == "P" }
            check(p1.map(\.minutes) == [45, 45], "one sitting of a 2.5-hour task is 90 minutes, in sweet-spot pieces: \(p1.map(\.minutes))")
            check(!e.todos.contains { $0.start == "00:00" } && (!canTime || p1.allSatisfy { !($0.start ?? "").isEmpty }), "timed: \(p1.map { $0.start ?? "" })")
            check(e.todos.contains { $0.task_id == "Q" } && !e.todos.contains { $0.task_id == "R" }, "a planner piece on another day isn't planned; your session tomorrow is")
            plan(["P"])
            check(e.todos.filter { $0.task_id == "P" }.count == 2 && e.planNote?.contains("already") == true, "planned already: not added twice")
            for s in p1 { e.setDone(s.id, true) }
            plan(["P"])
            let p2 = e.todos.filter { $0.task_id == "P" && !$0.isDone }
            check(p2.map(\.minutes) == [30, 30] && lt("P")?.isDone == false, "after a sitting, the next is what's left: \(p2.map(\.minutes))")
            let sixty = [listTask("A", 60), listTask("B", 60)]
            check(TaskList.fill(sixty, planned: [], minutes: 60).count == 1 && TaskList.fill(sixty, planned: [], minutes: 60, cap: 25).count == 2, "a low day's sittings are 25")
            var most = listTask("H", 200); most.worked = 170
            check(most.sitting == 30 && listTask("L", 300).sitting == 90, "a sitting: what's left, 90 at most")

            // Free time: two events at once take their time once.
            let nine = cal.date(bySettingHour: 9, minute: 0, second: 0, of: todayD)!
            func at(_ h: Double) -> Date { nine.addingTimeInterval(h * 3600) }
            let free = Engine.freeMinutes(from: at(0), to: at(8), busy: [(at(1), at(3)), (at(2), at(4)), (at(-2), at(0.5)), (at(7.5), at(9))])
            check(free == 240, "overlapping events count once: \(free)")

            // Cutting: a list or planner session over 90 minutes is cut on any day but a low one; what you typed only at high.
            var big = Todo(id: "big", task: "Thesis", minutes: 150, start: "", task_id: "X")
            let typed = Todo(id: "typed", task: "Typed", minutes: 150, start: "")
            check(TodoDoc.fit([big, typed], nil, sweet: false).map(\.minutes) == [75, 75, 150] && TodoDoc.fit([big, typed], .medium).count == 3, "a list session is cut, a typed one isn't")
            check(TodoDoc.fit([big, typed], nil).map(\.minutes) == [40, 40, 40, 30, 150], "sweet spot: 30-45 min pieces: \(TodoDoc.fit([big, typed], nil).map(\.minutes))")
            check(TodoDoc.fit([typed], .large).count == 2 && TodoDoc.fit([big], .small).first.map { $0.minutes == 25 && $0.full == 150 } == true, "high cuts all, low caps")
            big.task_id = nil; big.auto = true
            check(TodoDoc.fit([big], nil, sweet: false).count == 2, "the week planner's too")

            // The week: 2 hours of work is 3 sessions, not 7 slivers; work due later today only gets the time until then.
            var essay = listTask("es", 120); essay.due = ymd(cal.date(byAdding: .day, value: 6, to: todayD)!)
            let spread = WeekPlanner.plan([essay], capacity: Array(repeating: 240, count: 7))
            check(spread.placements.count == 3 && spread.placements.allSatisfy { $0.minutes == 40 }, "about a day per 45 minutes: \(spread.placements)")
            var report = listTask("rp", 180); report.due = "2026-12-09"; report.due_at = "17:00"
            let capped = WeekPlanner.plan([report], capacity: Array(repeating: 240, count: 7), now: wed)
            check(capped.placements == [WeekPlanner.Placement(taskId: "rp", day: 0, minutes: 120)] && capped.short["rp"] == 60, "due at 5, it's 3: \(capped)")
            // A daily repeat takes its time on every day, before it's on that day's plan.
            let routinesWas = e.cfg.routines
            e.cfg.routines = [Routine(id: "gym", task: "Gym", minutes: 60, start: "07:00", days: Array(1...7))]
            let room = e.weekCapacity(TodoDoc(date: today()))
            check(room.dropFirst().allSatisfy { $0 == e.weekCap - 60 }, "repeats on every day: \(room)")
            e.cfg.routines = routinesWas

            // Leftovers: a cut-up task goes back whole with what's left of each piece (a low day's at its full length), and
            // ten days away still reaches the list.
            var g1 = Todo(id: "g1", task: "Big essay (1/2)", minutes: 40, start: "", spent: 10); g1.group = "g"; g1.whole = "Big essay"; g1.part = 1; g1.parts = 2
            var g2 = Todo(id: "g2", task: "Big essay (2/2)", minutes: 25, start: ""); g2.group = "g"; g2.whole = "Big essay"; g2.part = 2; g2.parts = 2; g2.full = 50
            var away = TodoDoc(date: ymd(cal.date(byAdding: .day, value: -10, to: todayD)!), items: [g1, g2, Todo(id: "o", task: "Old errand", minutes: 20, start: "")])
            _ = away.rollover(routines: [])
            let back = away.backlog ?? []
            check(back.count == 2 && back.first { $0.task == "Big essay" }.map { $0.minutes == 80 && $0.part == nil } == true && back.contains { $0.task == "Old errand" },
                  "leftovers: \(back.map { "\($0.task) \($0.minutes)" })")
            try? FileManager.default.removeItem(at: Paths.tasks)
            var lowCut = Todo(id: "lc", task: "Low cut", minutes: 25, start: "", spent: 10); lowCut.full = 120
            TaskList.adopt([lowCut])
            check(TaskListDoc.load().tasks.first { $0.title == "Low cut" }?.minutes == 110, "a low day's cut goes back at its whole length, less what was done")

            // A habit is 4 hours at most.
            e.addHabit("stretch 300 min")
            if let r = e.routines.first(where: \.isHabit) { check(r.minutes == 240, "habit length: \(r.minutes)"); e.deleteHabit(r.id) } else { check(false, "habit added") }

            try? FileManager.default.removeItem(at: Paths.tasks); e.listTasks = []
            try! json(["date": today(), "items": []]).write(to: Paths.todos); e.reloadTodos()
            e.weekPlanTask?.cancel(); e.weekPlanTask = nil
            e.cfg.week_plan = weekPlanWas
        }

        // "Ignore today": the class stays on Today but the plan can go through it, and it's forgotten tomorrow.
        let classEv = CalEvent(id: "c1", title: "Linear Algebra", start: Date().addingTimeInterval(3600), end: Date().addingTimeInterval(7500), allDay: false, recurring: true)
        e.events = [classEv]
        let busyBefore = e.bounds(.today).busy.count
        e.setSkipped(classEv, true)
        check(e.isSkipped(classEv) && e.bounds(.today).busy.count == busyBefore - 1, "an ignored event isn't busy time today: \(e.isSkipped(classEv)) \(busyBefore) \(e.bounds(.today).busy.count) \(e.skippedEvents)")
        e.setSkipped(classEv, false)
        check(!e.isSkipped(classEv) && e.bounds(.today).busy.count == busyBefore, "back on the plan")
        e.events = []

        // The plan box, pure (fixed clock): each name settles to one session, and what can't be done says why.
        do {
            func t(_ id: String, _ task: String, _ m: Int, _ s: String, done: Bool = false) -> Todo { Todo(id: id, task: task, minutes: m, start: s, done: done) }
            let plan = [t("f", "Morning review", 20, "08:00", done: true), t("a", "Stats homework", 60, "14:00"), t("b", "Essay intro", 45, "15:15"),
                        t("c", "Essay outline", 30, "16:15"), t("d", "LeetCode", 45, "17:00"), t("e", "Call dentist", 15, "")]
            let noon = PlanClock(now: 12 * 60)
            func ops(_ s: String, strict: Bool = false, current: String? = nil) -> [String]? {
                PlanOps.direct(s, items: plan, clock: noon, lenient: !strict, current: current)?.map { o in
                    o.action == "note" ? "note: " + o.item.replacingOccurrences(of: "\u{202F}", with: " ")   // "6:00 PM" has a narrow space
                        : [o.action, o.id.isEmpty ? o.item : o.id, o.otherId, o.minutes != 0 ? String(o.minutes) : "", o.time,
                           o.due.isEmpty ? "" : "by " + o.due].filter { !$0.isEmpty }.joined(separator: " ")
                }
            }
            let cases: [(String, [String]?)] = [
                ("done essay", ["note: Which one: Essay intro or Essay outline?"]),
                ("done essay intro", ["done b"]),
                ("finished stats hw and leetcode", ["done a", "done d"]),
                ("essay intro not done", ["note: Essay intro isn't done yet"]),
                ("undo morning review", ["not_done f"]),
                ("done morning review", ["note: Morning review is already done"]),
                ("done physics", ["note: Nothing on the plan is called \u{201C}physics\u{201D}"]),
                ("move leetcode to 6", ["move d 18:00"]),
                ("leetcode at 9", ["move d 21:00"]),
                ("push leetcode back an hour", ["shift d 60"]),
                ("leetcode 30", ["resize d 30"]),
                ("stats hw at 3", ["move a 15:00"]),
                ("gym 45 at 6pm", ["add gym 45 18:00"]),
                ("review notes 30", ["add review notes 30"]),
                ("leetcode first", ["first d"]),
                ("laundry first", ["add laundry", "first laundry"]),
                ("do reading before stats", ["add reading", "before reading a"]),
                ("swap essay intro and leetcode", ["swap b d"]),
                ("push the rest to tomorrow", ["rest_tomorrow"]),
                ("push leetcode to tomorrow at 9", ["tomorrow d 09:00"]),
                ("physics tomorrow at 3", ["add_tomorrow physics 15:00"]),
                ("running 20 min late", ["shift_all 20"]),
                ("free at 8", ["free 20:00"]),
                ("make dinner at 7", ["add make dinner 19:00"]),
                ("drop off package at 4", ["add drop off package 16:00"]),
                ("study until 5", ["add study 300 12:00"]),
                ("what should I do next?", []),
                ("ok thanks", []),
                ("put the hardest stuff first", ["note: Planning by priority needs the AI planner (today and tomorrow). Say the order instead, like \u{201C}essay first\u{201D}"]),
                // Fuzz finds
                ("did it", ["done a"]),
                ("nvm leetcode", ["remove d"]),
                ("no leetcode today", ["remove d"]),
                ("don't do leetcode", ["remove d"]),
                ("leetcode cancelled", ["remove d"]),
                ("[x] leetcode", ["done d"]),
                ("leetcode ✓", ["done d"]),
                ("done w leetcode", ["done d"]),
                ("leetcode to 6", ["move d 18:00"]),
                ("give leetcode 15 more minutes", ["extend d 15"]),
                ("stats 30", ["resize a 30"]),
                ("stats", ["note: Stats homework is already on the plan. \u{201C}add stats\u{201D} makes another"]),
                ("also call dentist at 5", ["move e 17:00"]),
                ("running late", ["catch_up"]),
                ("start over at 5", ["free 17:00"]),
                ("physics by 5", ["add physics by 17:00"]),
                ("leetcode before 6", ["note: LeetCode already ends by 6:00 PM"]),
                ("leetcode before 5", ["first d"]),
                ("physics 45 chem 30", ["add physics 45", "add chem 30"]),
                ("1) physics 2) chem", ["add physics", "add chem"]),
                ("physics until 2 then chem until 3", ["add physics 120 12:00", "add chem 60 14:00"]),
                ("push essay intro, leetcode to tomorrow", ["tomorrow b", "tomorrow d"]),
                ("idk what to do", []),
            ]
            for (input, want) in cases { let got = ops(input); check(got == want, "\(input): \(got.map { "\($0)" } ?? "nil")") }
            check(ops("make it 30", current: "d") == ["resize d 30"], "it: the running session")
            check(ops("done essay", strict: true) == nil && ops("done physics", strict: true) == nil, "strict: ask the model")
            check(ops("done morning review", strict: true) == ["note: Morning review is already done"], "strict: a sure answer stays")
            check(ops("stats 30", strict: true) == ["resize a 30"] && ops("stats", strict: true)?.count == 1, "strict: a near name is settled without the model")
            check(ops("do essay intro after my 3-4:30 class") == ["move b 16:30"], "after a class: once it ends")
            check(ops("I have class 3 to 4:30, do essay intro after") == ["add class 90 15:00", "move b 16:30"], "the prompt's own example, without the model")
            check(ops("leetcode before my 3pm meeting") == ["move d 14:15"], "before a meeting: done by its start")
            check(ops("leetcode after gym") == ["note: Nothing on the plan is called \u{201C}gym\u{201D}"], "after something not on the plan: no new task")

            // Applied and timed, at noon (breaks of 5 minutes).
            let day = todayD, noonD = cal.date(bySettingHour: 12, minute: 0, second: 0, of: todayD)!
            let end = parsePlanTime("23:30", day: day)!
            func run(_ s: String, on items: [Todo] = plan) -> [String: String] {
                let o = PlanOps.apply(PlanOps.direct(s, items: items, clock: noon, lenient: true) ?? [], to: items, list: [], text: s, clock: noon,
                                      newId: { "n" + String(Int.random(in: 100...999)) })
                let r = o.retime ? PlanOps.timed(o, anchor: noonD, now: noonD, busy: [], end: end, keep: nil, day: day, breakAfter: { _ in 5 }).items : o.items
                return Dictionary(r.map { ($0.task, $0.start ?? "") }, uniquingKeysWith: { a, _ in a })
            }
            check(run("laundry 30")["laundry"] == "12:00", "a new task takes the soonest gap: \(run("laundry 30"))")
            check(run("laundry 3h")["laundry"] == "18:00" || run("laundry 3h")["laundry"] == "17:50", "a long one waits for a gap that fits: \(run("laundry 3h"))")
            let first = run("essay intro first")
            check(first["Essay intro"] == "14:00" && first["Stats homework"] == "14:50", "reordered from the first session: \(first)")
            let freed = run("free at 3pm")
            check(freed["Stats homework"] == "15:00" && freed["Call dentist"] == "18:20", "free at 3: everything left from then: \(freed)")
            let moved = run("move leetcode to 2:30")
            check(moved["LeetCode"] == "14:30" && moved["Stats homework"] == "15:20", "a set time stays; what overlaps moves after it: \(moved)")
            let late = run("running 30 min late")
            check(late["Stats homework"] == "14:30" && late["LeetCode"] == "17:30" && late["Call dentist"] == "", "late: everything shifts, gaps kept: \(late)")
            // Fuzz finds, timed
            func runNotes(_ s: String, on items: [Todo] = plan) -> [String] {
                PlanOps.apply(PlanOps.direct(s, items: items, clock: noon, lenient: true) ?? [], to: items, list: [], text: s, clock: noon).notes
                    .map { $0.replacingOccurrences(of: "\u{202F}", with: " ") }
            }
            check(run("physics at 9am")["physics"] == "12:00", "a time that's gone by: the next open slot: \(run("physics at 9am"))")
            check(runNotes("physics at 9am") == ["Added physics (9:00 AM has gone by, so it's in the next open slot)"], "says why: \(runNotes("physics at 9am"))")
            let ordered = run("laundry 3h then call mom 30")
            check(ordered["laundry"] == "17:50" && ordered["call mom"] == "20:55", "new tasks keep the order typed: \(ordered)")
            let due = run("physics 3h by 5")
            check(due["physics"] == "12:00" && due["Stats homework"] == "15:05", "by 5: moved up so it's done by then: \(due)")
            check(runNotes("physics before 10am") == ["Added physics (10:00 AM has gone by, so it's in the next open slot)"], "a deadline gone by: \(runNotes("physics before 10am"))")
            let behind = [t("x", "Reading", 30, "11:00"), t("y", "Gym", 60, "15:00")]
            let caught = run("running late", on: behind)
            check(caught["Reading"] == "12:00" && caught["Gym"] == "15:00", "running late: late ones from now, later ones stay: \(caught)")
            check(runNotes("running late") == ["Nothing's behind"], "running late with nothing behind")
            check(runNotes("free at 9am") == ["Re-timed from now"], "free at a time gone by: from now")
            let both = run("move essay intro and leetcode to 6")
            check(both["Essay intro"] == "18:00" && both["LeetCode"] == "18:50", "two to the same time: one after the other: \(both)")
            let chained = run("physics until 2 then chem until 3")
            check(chained["physics"] == "12:00" && chained["chem"] == "14:00", "until, then until: back to back: \(chained)")
            let full = [t("x", "Long block", 600, "12:00")]
            let o = PlanOps.apply(PlanOps.direct("essay 2h", items: full, clock: noon, lenient: true) ?? [], to: full, list: [], text: "", clock: noon)
            let r = PlanOps.timed(o, anchor: noonD, now: noonD, busy: [], end: end, keep: nil, day: day, breakAfter: { _ in 5 })
            check(r.unplaced == 1 && r.items.first { $0.task == "essay" }?.start == "", "no room: any time, and counted")

            // Prime time: a hard new session goes in your best hours while they're ahead; an easy one takes the soonest gap.
            let po = PlanOps.apply(PlanOps.direct("physics 90, reading 20", items: [], clock: noon, lenient: true) ?? [], to: [], list: [], text: "", clock: noon)
            let five = cal.date(bySettingHour: 17, minute: 0, second: 0, of: todayD)!
            let pr = PlanOps.timed(po, anchor: noonD, now: noonD, busy: [], end: end, keep: nil, day: day, breakAfter: { _ in 5 },
                                   prime: (five, five.addingTimeInterval(4 * 3600)))
            let pt = Dictionary(pr.items.map { ($0.task, $0.start ?? "") }, uniquingKeysWith: { a, _ in a })
            check(pt["physics"] == "17:00" && pt["reading"] == "12:00", "prime time: hard in the best hours, easy soonest: \(pt)")
            let np = PlanOps.timed(po, anchor: noonD, now: noonD, busy: [], end: end, keep: nil, day: day, breakAfter: { _ in 5 }).items
            check(np.first { $0.task == "physics" }?.start == "12:00", "no prime window: soonest as before")
            // Who sized it: a typed length (or "until") stays whole; a guessed one can be split.
            let sz = PlanOps.apply(PlanOps.direct("physics, chem 90, bio until 6pm", items: [], clock: noon, lenient: true) ?? [], to: [], list: [], text: "", clock: noon).items
            check(sz.first { $0.task == "physics" }?.sized == true && sz.first { $0.task == "chem" }?.sized == false
                  && sz.first { $0.task == "bio" }?.sized == false, "sized: \(sz.map { "\($0.task) \(String(describing: $0.sized))" })")
        }

        // 3.1 plan sizing: your usual day, trim to fit, light days, sweet-spot pieces, prime time.
        do {
            func dayAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: todayD)! }
            var hist: [Date: Int] = [:]
            for (i, m) in [173, 24, 265, 117, 19, 0, 168, 34, 51, 30, 142, 14, 51, 38].enumerated() { hist[dayAgo(i + 1)] = m }
            hist[todayD] = 500   // today doesn't count
            let u = Capacity.measure(days: hist, first: dayAgo(40), today: todayD)
            check(u == Capacity.Usual(typical: 45, best: 265, days: 14), "usual day: the median of 14 full days, zeros too: \(String(describing: u))")
            check(Capacity.measure(days: hist, first: dayAgo(4), today: todayD) == nil, "under 5 days of history: no usual day")
            check(Capacity.measure(days: hist, first: dayAgo(5), today: todayD)?.days == 5, "from the first day on")
            check(Capacity.cap(44) == 45 && Capacity.cap(10) == 30 && Capacity.weekCap(44) == 60 && Capacity.weekCap(100) == 105
                  && Capacity.weekCap(nil) == 240, "caps")

            func td(_ id: String, _ m: Int, effort: Int? = nil, pinned: Bool = false, source: String? = nil, task: String? = nil) -> Todo {
                var t = Todo(id: id, task: id, minutes: m, start: "", source: source, pinned: pinned ? true : nil, task_id: task, effort: effort)
                if source == "habit" { t.source = "habit" }
                return t
            }
            let day = [td("A", 30, pinned: true), td("B", 60, effort: 3), td("C", 30, effort: 1), td("D", 30, effort: 2), td("H", 20, source: "habit")]
            let r1 = Capacity.trim(day, budget: 90)
            check(r1.moved.map(\.id) == ["C", "D"] && r1.kept.map(\.id) == ["A", "B", "H"], "trim: easiest first until it fits: \(r1.moved.map(\.id))")
            let r2 = Capacity.trim(day, budget: 90) { $0.id == "D" ? 1 : nil }
            check(r2.moved.map(\.id) == ["B", "C"], "due soon stays: \(r2.moved.map(\.id))")
            check(Capacity.trim([td("X", 120)], budget: 30).moved.isEmpty, "the last session always stays")
            check(Capacity.trim(day, budget: 500).moved.isEmpty, "fits: nothing moves")

            // Prime time from the log: kept evening sessions, dropped mornings.
            var lines: [String] = []
            for i in 0..<6 {
                let end = cal.date(bySettingHour: 18, minute: 45, second: 0, of: dayAgo(i + 1))!
                lines.append(String(data: json(["type": "block_end", "ts": Stats.logTime.string(from: end), "elapsed_min": 45, "completed": true, "v": 2, "how": "timer"]), encoding: .utf8)!)
            }
            for i in 0..<4 {
                let end = cal.date(bySettingHour: 10, minute: 10, second: 0, of: dayAgo(i + 1))!
                lines.append(String(data: json(["type": "block_end", "ts": Stats.logTime.string(from: end), "elapsed_min": 10, "completed": false, "v": 2, "how": "stopped"]), encoding: .utf8)!)
            }
            let ss = PrimeTime.sessions(log: lines.joined(separator: "\n"))
            let w = PrimeTime.window(ss)
            check(ss.count == 10 && w.map { $0.from <= 18 && $0.to > 18 && $0.from > 10 } == true, "best hours: the evening: \(String(describing: w))")
            check(PrimeTime.window(Array(ss.prefix(7))) == nil, "under 8 sessions: no change")
            check(PrimeTime.wants(td("h", 20, effort: 3)) && PrimeTime.wants(td("l", 60)) && !PrimeTime.wants(td("e", 20, effort: 1)), "who gets the best hours")

            // Trim to fit on the real plan: easy ones to tomorrow (to-do list ones back to the list), and back again.
            let e = Engine.shared
            CapacityCache.usual = (today(), Capacity.Usual(typical: 45, best: 200, days: 14))
            try! json(["date": today(), "items": [["id": "x", "task": "Hard thing", "minutes": 60, "effort": 3],
                                                  ["id": "y", "task": "Easy thing", "minutes": 30, "effort": 1],
                                                  ["id": "z", "task": "List thing", "minutes": 30, "effort": 1, "task_id": "L77"]],
                       "tomorrow": []]).write(to: Paths.todos)
            e.reloadTodos()
            check(e.overCapacity(.today) == 45, "over your usual day: \(String(describing: e.overCapacity(.today)))")
            e.trimToFit(.today)
            check(e.todos.map(\.id) == ["x"] && e.tomorrow.map(\.id) == ["y"], "trimmed: \(e.todos.map(\.id)) / \(e.tomorrow.map(\.id))")
            e.restoreTrimmed(.today)
            check(Set(e.todos.map(\.id)) == ["x", "y", "z"] && e.tomorrow.isEmpty, "planned full again: \(e.todos.map(\.id)) / \(e.tomorrow.map(\.id))")

            // Light days: a toggle for tomorrow, "Plan it full" from the recap.
            UserDefaults.standard.removeObject(forKey: "lightDays")
            e.setLightDay(true, day: .tomorrow)
            check(e.isLight(.tomorrow), "light tomorrow")
            e.perform(.planFull)
            check(!e.isLight(.tomorrow), "plan it full")
            UserDefaults.standard.removeObject(forKey: "lightDays"); UserDefaults.standard.removeObject(forKey: "lightApplied")
            UserDefaults.standard.removeObject(forKey: "trimmedSessions")

            // The pieces chip: joined back, the session stays whole.
            try! json(["date": today(), "items": [["id": "p1", "task": "Essay (1/2)", "minutes": 30, "group": "g", "whole": "Essay", "part": 1, "parts": 2, "task_id": "L5"],
                                                  ["id": "p2", "task": "Essay (2/2)", "minutes": 30, "group": "g", "whole": "Essay", "part": 2, "parts": 2, "task_id": "L5"]],
                       "tomorrow": []]).write(to: Paths.todos)
            e.reloadTodos()
            check(e.loosePieces("g", day: .today).map(\.id) == ["p1", "p2"], "two loose pieces")
            e.joinPieces("g", day: .today)
            check(e.todos.count == 1 && e.todos[0].minutes == 60 && e.todos[0].task == "Essay" && e.todos[0].sized == false, "joined: \(e.todos.map { "\($0.task) \($0.minutes)" })")
            CapacityCache.usual = nil
        }

        do {   // 3.1: never-miss-twice streaks, restarts, travel, archives, snapshots (Streaks/Honest/Travel/History.swift)
            let base = cal.date(from: DateComponents(year: 2026, month: 3, day: 1))!
            func day(_ i: Int) -> Date { cal.date(byAdding: .day, value: i, to: base)! }
            func walk(_ mins: [Int], travel: Set<Int> = [], kept: Set<Int> = []) -> StreakState {
                let byDay = Dictionary(uniqueKeysWithValues: mins.enumerated().map { (day($0.offset), $0.element) })
                return StreakRule.walk(first: day(0), today: day(mins.count - 1), counts: { (byDay[$0] ?? 0) >= 25 || kept.contains(cal.dateComponents([.day], from: base, to: $0).day!) },
                                       big: { (byDay[$0] ?? 0) >= 120 }, travel: { travel.contains(cal.dateComponents([.day], from: base, to: $0).day!) })
            }
            check(walk([30, 30, 0, 30, 0]).current == 3, "one miss is forgiven, and today (0 so far) doesn't break it")
            check(walk([30, 30, 0, 0, 30, 0]).current == 1, "two misses in a row break it")
            check(walk([130, 0, 0, 30, 0]).current == 2 && walk([130, 0, 0, 30, 0]).freezes == 0, "a 2h day's freeze covers the second miss")
            check(walk([130, 130, 130, 0]).freezes == 2, "two freezes at most")
            check(walk([30, 0, 0, 0, 30, 0], travel: [2, 3]).current == 2, "travel days freeze the streak")
            check(walk([30, 5, 30, 0], kept: [1]).current == 3, "a kept session keeps the day")
            check(walk([30, 30, 0, 0]).rescue, "after a zero, today keeps it")
            check(walk([30, 30, 0, 30, 30, 30, 30, 0]).best == 6, "best run: \(walk([30, 30, 0, 30, 30, 30, 30, 0]).best)")

            // Restart: the first 2 minutes are a restart (once a session); 3.0.4 never sees a block_end for it.
            let before = readLog().count, restartsBefore = Stats.load().restartCount(Stats.today)
            e.startSession(task: "Restart test", minutes: 25)
            e.stopBlock(completed: false)
            let r = readLog().dropFirst(before)
            check(r.contains { $0["type"] as? String == "block_restart" } && !r.contains { $0["type"] as? String == "block_end" }, "an early stop is a restart: \(r.map { $0["type"] ?? "" })")
            check(r.allSatisfy { ($0["tz"] as? String)?.count == 6 }, "new lines carry a UTC offset")
            check(Stats.load().restartCount(Stats.today) == restartsBefore + 1, "Stats counts the restart")
            let before2 = readLog().count
            e.startSession(task: "Restart test", minutes: 25)
            e.stopBlock(completed: false)
            check(readLog().dropFirst(before2).contains { $0["type"] as? String == "block_end" }, "a second restart is a normal stop")

            // Travel: a skip saying flight, and "travel" lines, make travel days; missed sessions there don't count.
            check(Travel.isTravelReason("flight to Paris") && Travel.isTravelReason("Travel day") && !Travel.isTravelReason("sick"), "travel reasons")
            let tomorrowKey = ymd(cal.date(byAdding: .day, value: 1, to: todayD)!)
            Travel.mark(tomorrowKey)
            check(Travel.isTravel(tomorrowKey) && !Travel.isTravel(), "marked travel day")
            check(Stats.load().travel.contains(cal.date(byAdding: .day, value: 1, to: todayD)!), "Stats sees the travel day")
            check(e.takeTravel("travel \(tomorrowKey.suffix(5).replacingOccurrences(of: "-", with: "/"))") == "", "the plan box's travel line is taken")

            // Home time
            let ny = TimeZone(identifier: "America/New_York")!, paris = TimeZone(identifier: "Europe/Paris")!
            let at = ISO8601DateFormatter().date(from: "2027-01-12T14:00:00Z")!
            check(HomeTime.suffix(at, home: "America/New_York", current: paris).hasSuffix("9:00 AM ET") || HomeTime.suffix(at, home: "America/New_York", current: paris).contains("9:00"), "home time: \(HomeTime.suffix(at, home: "America/New_York", current: paris))")
            check(HomeTime.suffix(at, home: "America/New_York", current: ny) == "" && HomeTime.suffix(at, home: nil, current: paris) == "", "no home time at home")
            check(utcOffset(at, zone: paris) == "+01:00" && utcOffset(at, zone: ny) == "-05:00", "UTC offsets")

            // Archives: old lines count once, unsigned ones only from before signing; copies of the live log don't double.
            let live = Stats.load().total
            let arch = dir.appendingPathComponent("backup-test"); try? FileManager.default.createDirectory(at: arch, withIntermediateDirectories: true)
            try! (["{\"type\":\"block_end\",\"ts\":\"2025-01-05T10:00:00\",\"task\":\"old\",\"focused_min\":40,\"completed\":true}",
                   "{\"type\":\"block_end\",\"ts\":\"2025-01-05T10:00:00\",\"task\":\"old\",\"focused_min\":40,\"completed\":true}"].joined(separator: "\n") + "\n")
                .write(to: dir.appendingPathComponent("log.backup-2025.jsonl"), atomically: true, encoding: .utf8)
            try! FileManager.default.copyItem(at: Paths.log, to: arch.appendingPathComponent("log.jsonl"))
            let withOld = Stats.load()
            check(withOld.total == live + 40, "archives add old minutes once, live copies don't double: \(live) -> \(withOld.total)")
            check(withOld.first.map { ymd($0) } == "2025-01-05", "the heat map starts at the oldest archive")

            // Snapshot before a new version runs
            let snap = DataSnapshot.takeIfNewVersion(dir: dir, version: "9.9.9")
            check(snap.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("log.jsonl").path) } == true, "snapshot copies the log")
            check(DataSnapshot.takeIfNewVersion(dir: dir, version: "9.9.9") == nil, "once per version")
            check(Stats.load().total == live + 40, "a snapshot doesn't double count")
        }

        // 3.1: the morning screen's start time, first steps, stakes, the week reset.
        do {
            let day = Stats.day(of: Date())
            let base = cal.date(bySettingHour: 14, minute: 0, second: 0, of: day)!
            func item(_ id: String, _ task: String, _ start: String, done: Bool = false, tid: String? = nil) -> Todo {
                Todo(id: id, task: task, minutes: 45, start: start, done: done, task_id: tid)
            }
            let plan = [item("a", "Essay", "15:00"), item("b", "Done one", "14:20", done: true), item("c", "Reading", "17:00")]
            check(StartPlan.target(plan, now: base, day: day)?.todo.id == "a", "Start at: the first open planned start within 90 min")
            check(StartPlan.target([item("c", "Reading", "17:00")], now: base, day: day) == nil, "Start at: nothing within 90 min, so a picker")
            check(StartPlan.firstPlanned([item("c", "Reading", "17:00")], now: base, day: day)?.todo.id == "c", "the first planned start, however far")
            let hh = StartPlan.halfHours(now: cal.date(bySettingHour: 13, minute: 12, second: 0, of: day)!).map(hhmm)
            check(hh == ["13:30", "14:00", "14:30", "15:00"], "half hours to pick from: \(hh)")
            check(StartPlan.halfHours(now: cal.date(bySettingHour: 13, minute: 25, second: 0, of: day)!).map(hhmm).first == "14:00", "at least 10 minutes out")

            var lt = ListTask(id: "L", title: "Essay")
            check(StartPlan.firstStep(lt) == nil, "no step without one")
            lt.steps = [.init(task: "Open the doc and write one line", minutes: 5), .init(task: "Outline", minutes: 10)]
            check(StartPlan.firstStep(lt) == "Open the doc and write one line", "the breakdown's first step")
            lt.first_step = "Reread the prompt"
            check(StartPlan.firstStep(lt) == "Reread the prompt", "your own first step comes first")
            lt.worked = 7
            check(StartPlan.firstStep(lt) == "Outline", "after some work: the step it's reached")

            // Stakes: signed, fixed amounts, once each; an edited line doesn't count.
            let c = StartCommit(day: today(), todo: "a", task: "Essay", at: base.timeIntervalSince1970, stake: 50)
            var tally = StakeTally()
            tally.count(StartPlan.stakeLine("stake_won", c, xp: 25))
            tally.count(StartPlan.stakeLine("stake_won", c, xp: 25))
            check(tally.xp == 25 && tally.won == 1, "a stake pays once: \(tally.xp)")
            var forged = StartPlan.stakeLine("stake_won", StartCommit(day: today(), todo: "z", task: "X", at: 0), xp: 25)
            forged["xp"] = 500
            tally.count(forged)
            var wrong = StartPlan.stakeLine("stake_won", StartCommit(day: today(), todo: "y", task: "X", at: 0), xp: 500)
            tally.count(wrong); wrong["task"] = "x"; tally.count(wrong)
            tally.count(StartPlan.stakeLine("stake_lost", StartCommit(day: today(), todo: "q", task: "X", at: 0), xp: -50))
            check(tally.xp == -25 && tally.lost == 1, "edited or made-up amounts don't count; a loss is −50: \(tally.xp)")

            // The flow: commit, start on time, +25 in Rewards; a missed stake costs 50.
            try! json(["date": today(), "items": []]).write(to: Paths.todos); e.reloadTodos()
            e.addTodo(task: "Stake essay", minutes: 30, start: hhmm(Date().addingTimeInterval(1800)))
            let st = e.todos.first { $0.task == "Stake essay" }!
            var s0 = AppState.load(); s0.gate_again = today(); s0.save()   // no full-screen comeback in tests
            let xp0 = Rewards.load(goal: e.goal).xp
            e.commitStart(st, at: Date().addingTimeInterval(300), stake: true)
            check(AppState.load().commit?.todo == st.id && readLog().last?["type"] as? String == "start_at", "Start at is remembered and logged")
            e.startTodo(st)
            check(AppState.load().commit?.started == true && readLog().contains { $0["type"] as? String == "stake_won" }, "started on time: stake won")
            e.stopBlock(completed: false, silent: true)
            let xp1 = Rewards.load(goal: e.goal)
            check(xp1.stakeXP == 25, "Rewards counts the stake: \(xp1.stakeXP) (\(xp0) -> \(xp1.xp))")
            e.addTodo(task: "Late one", minutes: 30, start: hhmm(Date().addingTimeInterval(3600)))
            let late = e.todos.first { $0.task == "Late one" }!
            e.commitStart(late, at: Date().addingTimeInterval(-11 * 60), stake: true)
            e.checkStartCommit()
            check(AppState.load().commit?.settled == true && Rewards.load(goal: e.goal).stakeXP == -25, "not started 10 min after: −50")
            e.checkStartCommit()
            check(readLog().filter { $0["type"] as? String == "stake_lost" }.count == 1, "lost once")
            e.noteMissed(late, how: "skipped")
            check(AppState.load().commit?.missed == true, "Not today on a committed start: the morning screen is due back")
            check(e.brokenCommit?.todo == late.id, "the morning screen says which start was missed")

            // First step on the Up next card: from the to-do it came from.
            e.editList { $0.insert(ListTask(id: "fs1", title: "Stepped task", first_step: "Open the notes"), at: 0) }
            e.addTodo(task: "Stepped task", minutes: 25, start: "")
            check(e.firstStep(for: e.todos.first { $0.task == "Stepped task" }!) == "Open the notes", "a plan item's first step comes from its to-do")
            e.deleteListTask("fs1")

            // The week reset: due Monday to Wednesday, once a week, not on a comeback.
            var ws = AppState(); var wc = Config.empty; wc.weekly_reset = true
            let mon = WeekReset.monday(of: day)
            let monNoon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: mon)!
            check(WeekReset.isDue(cfg: wc, state: ws, now: monNoon), "due on Monday")
            check(!WeekReset.isDue(cfg: wc, state: ws, now: monNoon.addingTimeInterval(4 * 86400)), "not on Friday")
            ws.week_reset = ymd(mon)
            check(!WeekReset.isDue(cfg: wc, state: ws, now: monNoon), "once a week")
            ws.week_reset = nil; wc.weekly_reset = false
            check(!WeekReset.isDue(cfg: wc, state: ws, now: monNoon), "off in Settings")

            // Last week's numbers from the log.
            let ws0 = cal.date(byAdding: .day, value: -7, to: mon)!
            func at(_ d: Int, _ h: Int, _ m: Int = 0) -> String { logTimestamp(cal.date(bySettingHour: h, minute: m, second: 0, of: cal.date(byAdding: .day, value: d, to: ws0)!)!) }
            func l(_ o: [String: Any]) -> String { String(data: json(o), encoding: .utf8)! }
            let text = [
                l(["type": "gate_passed", "ts": at(0, 10), "planned": 3]), l(["type": "gate_passed", "ts": at(0, 15), "planned": 1]),
                l(["type": "gate_passed", "ts": at(1, 10), "planned": 2]),
                l(["type": "block_end", "ts": at(0, 18), "focused_min": 45, "elapsed_min": 45, "completed": true, "how": "timer"]),
                l(["type": "block_end", "ts": at(1, 19), "focused_min": 30, "elapsed_min": 60, "completed": false, "how": "stopped"]),
                l(["type": "block_end", "ts": at(2, 10), "focused_min": 10, "elapsed_min": 25, "completed": true, "how": "timer"]),
                l(["type": "blocked", "ts": at(0, 17, 30), "name": "Essay", "what": "iTerm2"]), l(["type": "drift", "ts": at(1, 18), "name": "Essay", "what": "iTerm2"]),
                l(["type": "blocked", "ts": at(1, 18), "name": "free time", "what": "youtube.com"]),
                l(["type": "blocked", "ts": at(9, 18), "name": "Essay", "what": "steam"]),   // this week: not counted
            ].joined(separator: "\n")
            var stats = Stats()
            stats.days[ws0] = 45; stats.kept[ws0] = 1; stats.days[cal.date(byAdding: .day, value: 1, to: ws0)!] = 40
            stats.endedEarly[cal.date(byAdding: .day, value: 1, to: ws0)!] = 1; stats.days[cal.date(byAdding: .day, value: -2, to: ws0)!] = 20
            let r = WeekReview.build(stats: stats, log: text, weekStart: ws0)
            check(r.minutes == 85 && r.prevMinutes == 20 && r.kept == 1 && r.ended == 2 && r.keptPct == 50, "week totals: \(r.minutes) \(r.prevMinutes) \(r.kept)/\(r.ended)")
            check(r.planned == 5, "planned: each day's first look: \(r.planned)")
            check(r.bestWindow?.label == "5–9 pm" && r.bestWindow?.keptPct == 50, "best window: \(String(describing: r.bestWindow))")
            check(r.topPull?.what == "iTerm2" && r.topPull?.count == 2, "top pull, free-time covers and other weeks left out: \(String(describing: r.topPull))")
        }

        v31FocusTests()   // park it, resume, learned apps, relaunch guard, menu countdown

        if failures == 0 { print("Engine: all tests passed") } else { print("Engine: \(failures) failed"); exit(1) }
    }
}

extension EngineTests {
    @MainActor static func v31FocusTests() {
        let cal = Calendar.current
        let now = Date()
        func daysAgo(_ n: Int) -> String { ymd(cal.date(byAdding: .day, value: -n, to: Stats.day(of: now))!) }

        // Park it: a parked to-do has no due date (not asked about), is marked with the day, and isn't auto-filled.
        let p = Engine.parkedTask("try a rust rewrite")
        check(p.parked == today() && p.due == "" && !p.needsAnswers && p.minutes != nil, "a parked idea: \(p)")
        var plain = ListTask(id: "n", title: "Essay draft", created: today()); plain.due = ""
        let filled = TaskList.fill([p, plain], planned: [], minutes: 600)
        check(filled.map(\.id) == ["n"], "fill from the list skips parked ideas: \(filled.map(\.title))")
        // 14 days untouched: archived (done, with a note); starred, dated, worked-on or recent ones stay.
        var old = Engine.parkedTask("old idea"); old.parked = daysAgo(14)
        var starred = old; starred.id = "s"; starred.starred = true
        var dated = old; dated.id = "d"; dated.due = daysAgo(-3)
        var worked = old; worked.id = "w"; worked.worked = 10
        var recent = old; recent.id = "r"; recent.parked = daysAgo(13)
        var list = [old, starred, dated, worked, recent, plain]
        let n = Engine.archiveParked(&list, now: now)
        check(n == 1 && list[0].isDone && (list[0].notes ?? "").contains("archived") && list.dropFirst().allSatisfy { !$0.isDone },
              "only the untouched 14-day-old parked idea is archived: \(list.map { ($0.id, $0.isDone) })")
        // Old versions' tasks.json (no "parked") still decode, and the key is left out when nil.
        let enc = String(data: try! JSONEncoder().encode(plain), encoding: .utf8)!
        check(!enc.contains("parked"), "no parked key on a normal to-do")
        let e = Engine.shared
        let before = TaskListDoc.load().tasks.count
        let added = e.parkIdea("  learn vim macros  ")
        check(added?.title == "learn vim macros" && TaskListDoc.load().tasks.count == before + 1 && TaskListDoc.load().tasks.first?.parked == today(),
              "parkIdea adds it to the top of the list")
        check(e.parkIdea("   ") == nil, "an empty idea isn't parked")
        check(readLog().contains { $0["type"] as? String == "parked" && $0["id"] as? String == added?.id }, "parking is logged")
        e.notePhonePull()
        check(readLog().contains { $0["type"] as? String == "phone" }, "a phone pull is logged")

        // One-click resume: host and path only, keyed by list task id else words; distractions never saved.
        check(ResumeStore.page("https://docs.google.com/document/d/abc/edit?usp=sharing&token=x#heading") == "docs.google.com/document/d/abc/edit", "query and fragment dropped")
        check(ResumeStore.page("about:blank") == nil && ResumeStore.page("chrome://newtab") == nil, "internal pages aren't spots")
        check(ResumeStore.key(taskId: "t1", task: "x") == "id:t1" && ResumeStore.key(taskId: nil, task: "Essay:  Intro") == "task:essay intro", "resume keys")
        let rc = Config.load()!
        let spot = ResumeStore.spot(from: [("Safari", "https://youtube.com/watch?v=1"), ("Safari", "https://leetcode.com/problems/two-sum/?x=1"), ("Xcode", "")], cfg: rc)
        check(spot?.app == "Safari" && spot?.page == "leetcode.com/problems/two-sum/", "skips a blocked site, keeps the next page: \(String(describing: spot))")
        check(ResumeStore.spot(from: [("Steam", "")], cfg: rc) == nil, "a distracting app isn't saved")
        ResumeStore.save(["task:essay": ResumeSpot(app: "Xcode", page: "", at: today())])
        check(ResumeStore.load()["task:essay"]?.app == "Xcode", "resume.json round-trips")

        // Learned tight allowlists: a rule's apps used 1+ min in 2+ similar sessions, plus its browsers.
        var cfg = Config.load()!
        cfg.blocks = [Preset(name: "Co-op (Acme)", minutes: 90, apps: ["iTerm2", "Dia", "Xcode", "Slack", "Figma"])]
        let hist = [TaskMatch.Past(task: "co-op api", apps: [], used: ["iTerm2": 30, "Dia": 5], name: "Co-op (Acme)"),
                    TaskMatch.Past(task: "co-op ui", apps: [], used: ["iTerm2": 12, "Figma": 3], name: "Co-op (Acme)")]
        check(TaskMatch.apps(for: "co-op: finish the web UI", cfg: cfg, history: Array(hist.prefix(1))).apps.count == 5, "one past session: the full list")
        let tight = TaskMatch.apps(for: "co-op: finish the web UI", cfg: cfg, history: hist)
        check(tight.apps == ["iTerm2", "Dia"] && tight.rule == "Co-op (Acme)", "two sessions: only what was used twice, plus the browser: \(tight.apps)")
        var off = cfg; off.learn_apps = false
        check(TaskMatch.apps(for: "co-op: finish the web UI", cfg: off, history: hist).apps.count == 5, "learning off: the full list")
        let item = Todo(id: "c", task: "co-op", block: "Co-op (Acme)", minutes: 30, apps: ["iTerm2", "Dia"])
        check(TaskMatch.fullList(for: item, cfg: cfg)?.count == 5, "a learned subset offers show all")
        var all = item; all.apps = cfg.blocks[0].apps
        check(TaskMatch.fullList(for: all, cfg: cfg) == nil, "the full list: no note")

        // Relaunch guard: never armed from tests or LOCKIN_DATA runs; the agent is a throttled watcher.
        check(!RelaunchGuard.allowed, "relaunch guard is off in tests")
        let armedBefore = RelaunchGuard.isArmed
        RelaunchGuard.arm()
        check(RelaunchGuard.isArmed == armedBefore, "arm() does nothing in tests")
        let pl = RelaunchGuard.plist(label: "com.x.lockin.relaunch", plistPath: "/p", appPath: "/A.app", exeName: "lockin", markerPath: "/m")
        check((pl["KeepAlive"] as? [String: Bool])?["SuccessfulExit"] == false && pl["ThrottleInterval"] as? Int == 30
              && (pl["ProgramArguments"] as? [String])?.first == "/bin/sh" && (pl["ProgramArguments"] as? [String])?.last == "/m", "agent plist: \(pl)")
        check(RelaunchGuard.label.contains("lockin") && RelaunchGuard.label.contains("relaunch"), "agent label")

        // Menu-bar countdown: within an hour of a planned start only.
        check(UpNext.shortName("Co-op: finish the web UI") == "Co-op" && UpNext.shortName("A really long task name here") == "A really long…", "short names: \(UpNext.shortName("A really long task name here"))")
        let day = Stats.day(of: now)
        let base = cal.date(bySettingHour: 14, minute: 0, second: 0, of: day)!
        let items = [Todo(id: "a", task: "Co-op: web UI", minutes: 30, start: "14:25"), Todo(id: "b", task: "Gym", minutes: 30, start: "16:00"),
                     Todo(id: "c", task: "Done", minutes: 30, start: "14:10", done: true)]
        check(UpNext.label(items, now: base, day: day) == "Co-op in 25m", "label: \(String(describing: UpNext.label(items, now: base, day: day)))")
        check(UpNext.label(Array(items.dropFirst()), now: base, day: day) == nil, "more than an hour away: nothing")

        // Recurring calendar events aren't asked about unless you opt in; Activity Monitor isn't always-fine by default.
        check(Config.empty.ask_recurring_events == false, "recurring events: off by default")
        let example = (try? String(contentsOf: URL(fileURLWithPath: "config.example.json"), encoding: .utf8)) ?? ""
        check(!example.isEmpty && !example.contains("Activity Monitor"), "Activity Monitor isn't in the example config")
    }
}
