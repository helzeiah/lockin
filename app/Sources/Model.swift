import AppKit
import Foundation
import Security

/// The app's own name as macOS reports it, so its windows never count as another app.
let selfAppName = NSRunningApplication.current.localizedName ?? ProcessInfo.processInfo.processName

// Data lives in ~/Library/Application Support/lockin (the same files the Python helper reads and writes), or in
// $LOCKIN_DATA when that's set (tests and screenshots run against demo data that way).
// The helper scripts and the calendar reader ship inside the app bundle (Contents/Resources).
enum Paths {
    static let dir: URL = {
        let fm = FileManager.default
        if let custom = ProcessInfo.processInfo.environment["LOCKIN_DATA"], !custom.isEmpty {
            let d = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
            return d
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // `./app/build.sh --dev` builds "lockin dev", which keeps its own folder (Info.plist LockinDataFolder).
        let folder = (Bundle.main.object(forInfoDictionaryKey: "LockinDataFolder") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "lockin"
        let d = support.appendingPathComponent(folder)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        if folder != "lockin", !fm.fileExists(atPath: d.appendingPathComponent("config.json").path) {
            // A dev build starts from your settings (read only), never from your log, plan or stats.
            let real = support.appendingPathComponent("lockin/config.json")
            try? fm.copyItem(at: fm.fileExists(atPath: real.path) ? real : resources.appendingPathComponent("config.example.json"),
                             to: d.appendingPathComponent("config.json"))
        }
        if !fm.fileExists(atPath: d.appendingPathComponent("config.json").path) {
            // First launch: copy data from an older install (the app used to be called Focus), else start from the
            // example config. The old folder is left in place.
            let legacy = [support.appendingPathComponent("Focus")]
            if let old = legacy.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("config.json").path) }) {
                for f in ["config.json", "todos.json", "state.json", "log.jsonl"] {
                    try? fm.copyItem(at: old.appendingPathComponent(f), to: d.appendingPathComponent(f))
                }
            } else {
                try? fm.copyItem(at: resources.appendingPathComponent("config.example.json"), to: d.appendingPathComponent("config.json"))
            }
        }
        return d
    }()
    static let config = dir.appendingPathComponent("config.json")
    static let log = dir.appendingPathComponent("log.jsonl")
    static let todos = dir.appendingPathComponent("todos.json")
    static let state = dir.appendingPathComponent("state.json")
    static let tasks = dir.appendingPathComponent("tasks.json")      // the running to-do list
    // build.sh copies these into Contents/Resources
    static let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
    static let coach = resources.appendingPathComponent("coach.py")
    static let calevents = resources.appendingPathComponent("calevents")
}

// The AI API key, kept in the login Keychain rather than in config.json.
enum Keychain {
    private static let service = "lockin AI API key"
    private static let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                             kSecAttrService as String: service, kSecAttrAccount as String: "default"]
    static func get() -> String? {
        var q = base; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ key: String?) {
        SecItemDelete(base as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var q = base; q[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// A task rule: tasks whose text mentions words from `name` get these apps, sites and Claude Code folders.
/// (Before v2 these were the "focus blocks" you picked by hand; old configs keep working as rules.)
struct Preset: Codable, Identifiable, Hashable {
    var name: String
    var minutes: Int
    var sites: [String]? = []
    var apps: [String]? = []
    var projects: [String]? = []
    var offline_ok: Bool? = false
    var any_claude: Bool? = false
    var terminal_ok: Bool? = true
    var strict: Bool? = false
    var id: String { name }
    var short: String { String(name.split(whereSeparator: { " /(".contains($0) }).first ?? Substring(name)) }
    var check_ins: [CheckIn]? = nil   // silent lines at set minutes into its sessions (see Practice); nil = none
}

/// A session that repeats: added to the plan on each of its days (1 = Sunday ... 7 = Saturday).
struct Routine: Codable, Identifiable, Hashable {
    var id: String
    var task: String
    var minutes: Int
    var start: String              // "HH:MM"
    var days: [Int]
    var apps: [String]? = nil
    var habit: Bool? = nil         // a daily habit (typing practice, Spanish): checked off each day, with its own streak
    var after_first: Bool? = nil   // a habit tied to "after my first session": offered on the session-end card
    var isHabit: Bool { habit ?? false }

    var daysLabel: String {
        let d = Set(days)
        if d.count == 7 { return "Every day" }
        if d == [2, 3, 4, 5, 6] { return "Weekdays" }
        if d == [1, 7] { return "Weekends" }
        let names = Calendar.current.shortWeekdaySymbols
        return days.sorted().compactMap { (1...7).contains($0) ? names[$0 - 1] : nil }.joined(separator: ", ")
    }
}

struct Distractions: Codable { var apps: [String]; var sites: [String] }
struct AISettings: Codable { var provider: String? }

struct Config: Codable {
    var drift_seconds: Double? = 30
    var renudge_seconds: Double? = 120
    var break_minutes: Int? = 5          // a break's length when it doesn't scale with the session
    var break_ratio: Int? = nil          // a break is the session's length ÷ this (3-6); 0 = always break_minutes
    var recap_at: String? = "21:00"
    var morning_hour: Int? = 5
    var idle_nudge_minutes: Double? = 40
    var active_hours: [Int]? = [8, 23]
    var away_seconds: Double? = 45
    var mac_away_seconds: Double? = 180
    var distractions: Distractions
    var block_sites: [String]
    var always_ok_apps: [String]? = []
    var blocks: [Preset]                 // task rules
    var ai: AISettings? = nil
    var blocking: String? = "hard"       // "hard" = Locked (no passes, blocked apps get hidden) | "cover" = Strict (passes)
    var cover_sound: Bool? = true
    var stats_goal: Int? = 25            // the daily goal: focused minutes for the ring, "today counts" and its +25 XP
    var streak_min: Int? = 25            // focused minutes that keep the streak (or one kept session); see Streaks.swift
    var home_tz: String? = nil           // home time zone ("America/New_York"): shown next to events and deadlines when away
    var stats_week_goal: Int? = 5        // days a week you want to hit that
    var sounds: Bool? = true
    var check_ins: Bool? = true          // "halfway" and "1 minute left" drop out of the notch
    var streak_reminder: String? = "20:00"
    // v2
    var lockin_apps: [String]? = []      // the apps every session allows unless a task rule or history says otherwise
    var morning_gate: Bool? = true       // the full-screen "start your day" screen, once a day
    var earn_free_time: Bool? = true     // outside sessions, distractions stay covered until today counts
    var free_passes: Int? = 3            // 5-minute passes a day while earning free time (Strict only)
    var auto_start: Bool? = true         // remind you when a planned session's time comes (it never starts by itself)
    var calendar_mode: String? = "ask"   // "ask": offer to lock in when an event starts | "off"
    var calendar_ignore: [String]? = []  // event titles never asked about
    var day_end: String? = "23:30"       // planned sessions that don't fit before this lose their time
    var routines: [Routine]? = []
    var earn_until: String? = "goal"     // free time unlocks when "goal" (goal only) or "plan" (today's plan done + goal; habits never block it)
    var ask_day_shape: Bool? = false     // the morning screen asks about breaks and a finish time (off: never asks)
    var week_hours: Double? = 4          // 3.0.x: the week planner's daily cap (hours). Ignored since 3.1: it follows your usual day (Engine.weekCap)
    var week_plan: Bool? = true          // re-plan the week from your deadlines each morning and when they change
    var weekly_reset: Bool? = true       // Monday's morning screen starts with a review of last week (see WeekReset.swift)
    var xp_stakes: Bool? = false         // the morning screen offers to stake 50 XP on starting on time (opt-in)
    var ask_recurring_events: Bool? = false   // "Lock in?" for repeating calendar events (classes) too; off: one-off events only
    var learn_apps: Bool? = true         // a task rule's session allows only the apps you really used on similar tasks
    var resume_last_spot: Bool? = true   // a task's next session reopens the page or app you last worked in
    var relaunch_guard: Bool? = true     // Locked sessions: lockin comes back if it's force-quit or crashes
    var menu_countdown: Bool? = true     // "Co-op in 25m" by the menu-bar ring within an hour of a planned start
    var capacity_guard: Bool? = true     // say when a day's plan is bigger than your usual day, and offer Trim to fit
    var light_after_big: Bool? = true    // after a 2 hr+ day, the next day is planned light (capped at your usual day)
    var sweet_spot: Bool? = true         // sessions lockin sized itself over 50 min split into 30-45 min pieces
    var island_shape: String? = "auto"   // the notch island's look: "auto" (detect), "island" (Dynamic Island pill) or "notch"
    var prime_time: Bool? = true         // hard or often-missed sessions go in the hours you keep sessions best

    var aiOn: Bool { !["", "none"].contains(ai?.provider ?? "none") }
    /// Breaks scale with the session: its length ÷ this, or 0 for a fixed length. Configs from before this setting
    /// keep a break length you changed by hand; everyone else gets ÷ 5 (a 5-minute break after 25 minutes).
    var breakRatio: Int { break_ratio ?? ((break_minutes ?? 5) == 5 ? 5 : 0) }
    /// The break after a session this many minutes long. At least a minute.
    func breakAfter(_ minutes: Int) -> Int {
        breakRatio > 0 ? max(1, Int((Double(minutes) / Double(breakRatio)).rounded())) : max(1, break_minutes ?? 5)
    }
    var locked: Bool { (blocking ?? "hard") == "hard" }

    static func load() -> Config? {
        guard let d = try? Data(contentsOf: Paths.config) else { return nil }
        return try? JSONDecoder().decode(Config.self, from: d)
    }
    static let empty = Config(distractions: Distractions(apps: [], sites: []), block_sites: [], blocks: [])
}

/// Edits config.json in place, keeping keys the app doesn't know about.
func editConfig(_ change: (inout [String: Any]) -> Void) {
    var raw = (try? JSONSerialization.jsonObject(with: Data(contentsOf: Paths.config))) as? [String: Any] ?? [:]
    change(&raw)
    if let d = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: Paths.config) }
}

struct Todo: Codable, Identifiable, Hashable {
    var id: String
    var task: String
    var block: String = ""           // the task rule it matched, if any (shown, used for stats)
    var minutes: Int
    var start: String? = ""
    var done: Bool? = false
    var why: String? = ""
    var from: String? = nil          // backlog items: the day they were planned for
    var spent: Int? = 0              // minutes already worked on it in earlier, unfinished sessions
    var apps: [String]? = nil        // the apps this session allows; nil = decided when it starts
    var source: String? = nil        // "routine" (repeats) or "calendar"
    var ref: String? = nil           // the routine's id or the calendar event's id
    var pinned: Bool? = nil          // a time you set yourself: the plan flows around it until it goes by
    var task_id: String? = nil       // the to-do list task it came from
    var effort: Int? = nil           // how hard it is to get into: 1 easy, 2 medium, 3 hard (from the to-do list)
    // A piece of a bigger task, cut up for the day's commitment level: shared group, the task's name, which piece.
    var group: String? = nil
    var whole: String? = nil
    var part: Int? = nil
    var parts: Int? = nil
    var missed: Int? = nil           // times its reminder went unanswered or got "Not today"
    var full: Int? = nil             // its length before a low-energy day shortened it
    var auto: Bool? = nil            // put there by the week planner from a deadline; planning the week again replaces it
    var sized: Bool? = nil           // true: lockin picked its length (sweet-spot sizing may split it); false: you typed it
    var isDone: Bool { done ?? false }
    var isAuto: Bool { auto ?? false }
    /// A daily habit (see Routine.habit): shown in the habits row, not on the timeline.
    var isHabit: Bool { source == "habit" }
    var left: Int { max(1, minutes - (spent ?? 0)) }
    var isRoutine: Bool { source == "routine" || source == "habit" }

    static func newId() -> String { String(UUID().uuidString.prefix(8)).lowercased() }

    init(id: String, task: String, block: String = "", minutes: Int, start: String? = "", done: Bool? = false, why: String? = "",
         from: String? = nil, spent: Int? = 0, apps: [String]? = nil, source: String? = nil, ref: String? = nil, pinned: Bool? = nil, task_id: String? = nil, effort: Int? = nil) {
        self.id = id; self.task = task; self.block = block; self.minutes = minutes; self.start = start; self.done = done
        self.why = why; self.from = from; self.spent = spent; self.apps = apps; self.source = source; self.ref = ref
        self.pinned = pinned; self.task_id = task_id; self.effort = effort
    }

    /// Tolerant: only id, task and minutes have to be there (the helper script and older versions write fewer fields).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        task = try c.decode(String.self, forKey: .task)
        minutes = (try? c.decode(Int.self, forKey: .minutes)) ?? Int((try? c.decode(Double.self, forKey: .minutes)) ?? 45)
        block = (try? c.decodeIfPresent(String.self, forKey: .block)) ?? ""
        start = (try? c.decodeIfPresent(String.self, forKey: .start)) ?? ""
        done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? false
        why = (try? c.decodeIfPresent(String.self, forKey: .why)) ?? ""
        from = try? c.decodeIfPresent(String.self, forKey: .from)
        spent = (try? c.decodeIfPresent(Int.self, forKey: .spent)) ?? 0
        apps = try? c.decodeIfPresent([String].self, forKey: .apps)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        ref = try? c.decodeIfPresent(String.self, forKey: .ref)
        pinned = try? c.decodeIfPresent(Bool.self, forKey: .pinned)
        task_id = try? c.decodeIfPresent(String.self, forKey: .task_id)
        effort = try? c.decodeIfPresent(Int.self, forKey: .effort)
        group = try? c.decodeIfPresent(String.self, forKey: .group)
        whole = try? c.decodeIfPresent(String.self, forKey: .whole)
        part = try? c.decodeIfPresent(Int.self, forKey: .part)
        parts = try? c.decodeIfPresent(Int.self, forKey: .parts)
        auto = try? c.decodeIfPresent(Bool.self, forKey: .auto)
        missed = try? c.decodeIfPresent(Int.self, forKey: .missed)
        full = try? c.decodeIfPresent(Int.self, forKey: .full)
        sized = try? c.decodeIfPresent(Bool.self, forKey: .sized)
    }
}

struct ChatMsg: Codable, Hashable { var role: String; var text: String }

/// The shape of a day you're asked about when you plan it: longer breaks to keep free, and when work stops.
/// Sessions are only timed inside it. Saved with the plan, so having one at all means you've answered.
struct DayShape: Codable, Hashable {
    struct Break: Codable, Hashable { var start: String; var minutes: Int }   // "HH:MM"
    var breaks: [Break] = []
    var finish: String? = nil        // "HH:MM"; nil = the day_end setting

    /// The breaks as (start, end) on `day`.
    func busy(on day: Date) -> [(Date, Date)] {
        breaks.compactMap { b in parseHHMM(b.start, on: day).map { ($0, $0.addingTimeInterval(Double(b.minutes) * 60)) } }
    }
    /// "Lunch 12:30 PM for 1 hr · done by 6:00 PM", for the summary line.
    var summary: String {
        let br = breaks.map { "\(clockLabel($0.start)) for \(fmtMinutes($0.minutes))" }
        let parts = (br.isEmpty ? ["No long break"] : ["Break " + br.joined(separator: ", ")])
            + (finish.map { ["done by \(clockLabel($0))"] } ?? [])
        return parts.joined(separator: " · ")
    }

    /// Your last answer, offered as the starting point next time.
    static var last: DayShape? {
        get { UserDefaults.standard.data(forKey: "lastDayShape").flatMap { try? JSONDecoder().decode(DayShape.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "lastDayShape") }
    }
}

/// A day you can plan: today, tomorrow, or later this week (up to 6 days out). Today and tomorrow get timed and cut to
/// the day's level; later days hold sessions until they come up, and the week planner fills them from your deadlines.
struct PlanDay: Hashable, Identifiable {
    let offset: Int
    init(_ offset: Int) { self.offset = min(max(offset, 0), PlanDay.span - 1) }
    static let span = 7
    static let today = PlanDay(0), tomorrow = PlanDay(1)
    static var week: [PlanDay] { (0..<span).map(PlanDay.init) }
    var id: Int { offset }
    var isLater: Bool { offset >= 2 }
    /// The plan day's date (midnight), counted from the 4am day boundary.
    func date(_ now: Date = Date()) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: Stats.day(of: now)) ?? now }
    func key(_ now: Date = Date()) -> String { DateFormatter.ymd.string(from: date(now)) }
    /// "today" / "tomorrow" / "yyyy-MM-dd": for the log and the helper script.
    var rawValue: String { offset == 0 ? "today" : offset == 1 ? "tomorrow" : key() }
    /// "Today", "Tomorrow", "Thursday".
    var name: String { offset == 0 ? "Today" : offset == 1 ? "Tomorrow" : date().formatted(.dateTime.weekday(.wide)) }
    /// "today", "tomorrow", "Thursday", for the middle of a sentence.
    var phrase: String { offset <= 1 ? name.lowercased() : name }
    /// The plan day a date falls on, if it's this week.
    static func of(_ d: Date, now: Date = Date()) -> PlanDay? {
        guard let n = Calendar.current.dateComponents([.day], from: Stats.day(of: now), to: Calendar.current.startOfDay(for: d)).day,
              (0..<span).contains(n) else { return nil }
        return PlanDay(n)
    }
}

struct TodoDoc: Codable {
    var date: String? = ""
    var items: [Todo] = []
    var chat: [ChatMsg]? = []
    var backlog: [Todo]? = []
    var tomorrow: [Todo]? = []
    var shape: DayShape? = nil            // today's breaks and finish time, once asked
    var tomorrow_shape: DayShape? = nil
    var level: Commitment? = nil          // how much you can commit to today; nil = you didn't say (sessions stay as planned)
    var tomorrow_level: Commitment? = nil
    var later: [String: [Todo]]? = nil    // days after tomorrow, by "yyyy-MM-dd" (up to 6 days out)
    var skip_events: [String]? = nil      // today's calendar events the plan goes through ("title|HH:MM"), "Ignore today"

    init(date: String? = "", items: [Todo] = [], chat: [ChatMsg]? = [], backlog: [Todo]? = [], tomorrow: [Todo]? = []) {
        self.date = date; self.items = items; self.chat = chat; self.backlog = backlog; self.tomorrow = tomorrow
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try? c.decodeIfPresent(String.self, forKey: .date)
        items = (try? c.decodeIfPresent([Todo].self, forKey: .items)) ?? []
        chat = try? c.decodeIfPresent([ChatMsg].self, forKey: .chat)
        backlog = try? c.decodeIfPresent([Todo].self, forKey: .backlog)
        tomorrow = try? c.decodeIfPresent([Todo].self, forKey: .tomorrow)
        shape = try? c.decodeIfPresent(DayShape.self, forKey: .shape)
        tomorrow_shape = try? c.decodeIfPresent(DayShape.self, forKey: .tomorrow_shape)
        level = try? c.decodeIfPresent(Commitment.self, forKey: .level)
        tomorrow_level = try? c.decodeIfPresent(Commitment.self, forKey: .tomorrow_level)
        later = try? c.decodeIfPresent([String: [Todo]].self, forKey: .later)
        skip_events = try? c.decodeIfPresent([String].self, forKey: .skip_events)
    }

    static func load() -> TodoDoc {
        let data = try? Data(contentsOf: Paths.todos)
        if let data, var doc = try? JSONDecoder().decode(TodoDoc.self, from: data) {
            if doc.date != today(), doc.rollover(routines: Config.load()?.routines ?? []) { doc.save() }
            if !(doc.backlog ?? []).isEmpty { TaskList.adopt(doc.backlog ?? []); doc.backlog = []; doc.save() }
            return doc
        }
        // Unreadable (not missing): keep a copy rather than lose it, then start fresh.
        if let data { try? data.write(to: Paths.dir.appendingPathComponent("todos.unreadable.json")) }
        var doc = TodoDoc(date: today())
        doc.addRoutines(Config.load()?.routines ?? [])
        doc.save()
        return doc
    }

    /// New day: unfinished sessions go to your to-do list (via `backlog`, which TodoDoc.load empties into it), tomorrow's plan
    /// becomes today's, the next later day becomes tomorrow, and today's repeating sessions are added.
    mutating func rollover(routines: [Routine], now: Date = Date()) -> Bool {
        let t = today(now)
        guard let d = date, !d.isEmpty else { date = t; addRoutines(routines, now: now); return true }
        guard d != t else { return false }
        var back = Dictionary((backlog ?? []).map { ($0.wholeTask.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        // Plans for a day that already went by (away for a few days) land in the backlog too.
        let nextDay = DateFormatter.ymd.date(from: d).flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }
        let tomorrowIsToday = nextDay.map { DateFormatter.ymd.string(from: $0) == t } ?? false
        var laterDays = later ?? [:]
        let stale = laterDays.filter { $0.key < t }.flatMap(\.value)
        // To-do list tasks aren't leftovers: they're still on the list (the week planner places them again).
        let leftovers = (items.filter { !$0.isDone && $0.source == nil } + (tomorrowIsToday ? [] : (tomorrow ?? [])) + stale.filter { !$0.isDone })
            .filter { $0.task_id == nil }
        // A task cut into pieces goes back as one: the whole task, with what's left of every piece (a low day's cut
        // counting its full length).
        var whole: [String: Todo] = [:]
        for var item in leftovers {
            item.start = ""; item.why = ""; item.from = d
            guard let g = item.group else { back[item.task.lowercased()] = item; continue }
            let left = max(0, (item.full ?? item.minutes) - (item.spent ?? 0))
            if whole[g] != nil { whole[g]!.minutes += left; continue }
            item.task = item.wholeTask; item.minutes = left; item.spent = 0; item.full = nil
            item.group = nil; item.whole = nil; item.part = nil; item.parts = nil
            whole[g] = item
        }
        for item in whole.values { back[item.task.lowercased()] = item }
        // However long you were away: all of it reaches the to-do list.
        backlog = back.values.sorted { ($0.from ?? "") > ($1.from ?? "") }
        items = tomorrowIsToday ? (tomorrow ?? []) : (laterDays[t] ?? [])
        shape = tomorrowIsToday ? tomorrow_shape : nil
        level = tomorrowIsToday ? tomorrow_level : nil
        skip_events = nil
        let next = DateFormatter.ymd.string(from: Calendar.current.date(byAdding: .day, value: 1, to: Stats.day(of: now)) ?? now)
        tomorrow = laterDays[next] ?? []
        laterDays = laterDays.filter { $0.key > next }
        later = laterDays.isEmpty ? nil : laterDays
        tomorrow_shape = nil; tomorrow_level = nil; chat = []; date = t
        addRoutines(routines, now: now)
        sortItems()
        return true
    }

    /// Today's repeating sessions that aren't on the plan yet.
    mutating func addRoutines(_ routines: [Routine], now: Date = Date()) {
        let weekday = Calendar.current.component(.weekday, from: Stats.day(of: now))
        for r in routines where r.days.contains(weekday) && !items.contains(where: { $0.ref == r.id }) {
            items.append(Todo(id: Todo.newId(), task: r.task, minutes: r.minutes, start: r.start, apps: r.apps,
                              source: r.isHabit ? "habit" : "routine", ref: r.id))
        }
        sortItems()
    }

    /// By start time; finished items without a time first, unscheduled to-dos last.
    mutating func sortItems() {
        items = TodoDoc.sorted(items)
        tomorrow = TodoDoc.sorted(tomorrow ?? [])
    }
    static func sorted(_ list: [Todo]) -> [Todo] {
        // Times in plan-day order (see parsePlanTime), so tonight's 00:15 comes after 23:55, not first.
        let day = Stats.day(of: Date())
        func key(_ t: Todo) -> (Int, Double) {
            guard let s = t.start, !s.isEmpty else { return (t.isDone ? 0 : 2, 0) }
            return (1, parsePlanTime(s, day: day)?.timeIntervalSince1970 ?? .infinity)
        }
        return list.enumerated().map { (key: key($0.element), offset: $0.offset, todo: $0.element) }
            .sorted { ($0.key.0, $0.key.1, $0.offset) < ($1.key.0, $1.key.1, $1.offset) }.map(\.todo)
    }
    func list(_ day: PlanDay) -> [Todo] {
        switch day.offset { case 0: return items; case 1: return tomorrow ?? []; default: return later?[day.key()] ?? [] }
    }
    func shape(_ day: PlanDay) -> DayShape? { day == .today ? shape : day == .tomorrow ? tomorrow_shape : nil }
    func level(_ day: PlanDay) -> Commitment? { day == .today ? level : day == .tomorrow ? tomorrow_level : nil }
    mutating func edit(_ day: PlanDay, _ change: (inout [Todo]) -> Void) {
        switch day.offset {
        case 0: change(&items)
        case 1: var t = tomorrow ?? []; change(&t); tomorrow = t
        default:
            var all = later ?? [:], t = all[day.key()] ?? []
            change(&t)
            all[day.key()] = t.isEmpty ? nil : TodoDoc.sorted(t)
            later = all.isEmpty ? nil : all
        }
        sortItems()
    }
    /// Every planned session this week, with its day.
    var week: [(day: PlanDay, todo: Todo)] { PlanDay.week.flatMap { d in list(d).map { (d, $0) } } }
    /// Finds a session on any day this week.
    func day(of id: String) -> PlanDay? { PlanDay.week.first { list($0).contains { $0.id == id } } }
    /// Changes one session wherever it is this week.
    mutating func update(_ id: String, _ change: (inout Todo) -> Void) {
        guard let d = day(of: id) else { return }
        edit(d) { list in if let i = list.firstIndex(where: { $0.id == id }) { change(&list[i]) } }
    }
    mutating func remove(_ id: String) { for d in PlanDay.week { edit(d) { $0.removeAll { $0.id == id } } } }

    /// What a session that lost its time says (its `why`, ahead of the note it had): it no longer fits before the
    /// finish. Unlike other to-dos without a time, it gets one again as soon as there's room, and its note back.
    static let noRoom = "No room left"

    /// The plan follows the day: today's open sessions re-timed in order, none before `from` (rounded up to 5 minutes),
    /// with a break after each (`breakAfter` its minutes) and around `busy` (calendar events). Repeats, calendar sessions and times you
    /// set yourself (while still ahead) keep their time and count as busy too. A session moves later only as far as it
    /// has to, so gaps in the plan absorb a delay. `freed` is the slot a session that finished or started early was
    /// planned for: the sessions queued right behind it (after its break) move up, until the first real gap. `last` (a
    /// session ended early) goes after the rest. Ones that no longer fit before `dayEnd` lose their time and say so
    /// (`noRoom`) until there's room again; `keep` (the running session) and other to-dos without a time aren't touched.
    /// Times are read on the plan day `dayEnd` falls in (see parsePlanTime), so tonight's 00:30 comes after 23:00.
    static func retimed(_ items: [Todo], from: Date, busy: [(Date, Date)], dayEnd: Date, now: Date = Date(),
                        freed: (start: Date, end: Date)? = nil, keep: String? = nil, last: String? = nil,
                        breakAfter: (Int) -> Int = { _ in 5 }, pack: Bool = false) -> [Todo] {
        let day = Stats.day(of: dayEnd)   // `now` can't say: tomorrow's is its midnight, which belongs to today
        func at(_ t: Todo) -> Date? { parsePlanTime(t.start ?? "", day: day) }
        func roundUp(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 300).rounded(.up) * 300) }
        func fixed(_ t: Todo) -> Bool { t.source != nil || ((t.pinned ?? false) && (at(t).map { $0 >= now } ?? false)) }
        func waiting(_ t: Todo) -> Bool { (t.why ?? "").hasPrefix(noRoom) && at(t) == nil }
        var taken = busy
        for t in items where !t.isDone && t.id != keep && fixed(t) {
            if let a = at(t) { taken.append((a, a.addingTimeInterval(Double(t.left + breakAfter(t.left)) * 60))) }
        }
        // Pieces of a cut-up task are timed even before they have a time (right after the piece before them), and so
        // are sessions waiting for room; other untimed to-dos stay "any time".
        var queue = items.indices.filter { !items[$0].isDone && items[$0].id != keep && !fixed(items[$0])
                                           && (at(items[$0]) != nil || items[$0].part != nil || items[$0].isAuto || waiting(items[$0])) }
        if let last, let i = queue.firstIndex(where: { items[$0].id == last }) { queue.append(queue.remove(at: i)) }
        // Sliding along, the ones waiting for room only take what's left over: they never push a timed one later.
        if !pack { queue = queue.filter { !waiting(items[$0]) } + queue.filter { waiting(items[$0]) } }
        // The next session was planned after the freed one's break, so the freed slot runs to the end of that break.
        var pull = freed.map { f -> (start: Date, end: Date) in
            (f.start, f.end.addingTimeInterval(Double(breakAfter(Int((f.end.timeIntervalSince(f.start) / 60).rounded()))) * 60))
        }
        var out = items, cursor = roundUp(from)
        for i in queue {
            let t = items[i], old = at(t) ?? cursor, len = Double(t.left) * 60, gap = Double(breakAfter(t.left)) * 60
            var s = pack ? cursor : max(old, cursor)   // pack: one after another in the order given, from `from`
            if let p = pull, t.id != last, old >= p.start {
                if old <= p.end.addingTimeInterval(600) { s = cursor; pull = (old, old.addingTimeInterval(len + gap)) }
                else { pull = nil }   // a real gap: everything after it stays where it is
            }
            var clear = false
            while !clear {
                clear = true
                for (a, b) in taken where s < b && s.addingTimeInterval(len) > a { s = roundUp(b); clear = false }
            }
            if s.addingTimeInterval(len) > dayEnd {
                out[i].start = ""; out[i].pinned = nil
                // Pieces and deadline sessions get retried anyway, and "00:00" is the plan box's "no time yet" (applyEdits),
                // which stays "any time". Others say so, ahead of the planner's note.
                if t.part == nil && !t.isAuto && t.start != "00:00" && !(t.why ?? "").hasPrefix(noRoom) {
                    out[i].why = [noRoom, t.why ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                }
                continue
            }
            if hhmm(s) != t.start { out[i].start = hhmm(s); out[i].pinned = nil }
            cursor = roundUp(s.addingTimeInterval(len + gap))   // starts stay on 5-minute marks whatever the break
        }
        // "No room left" only stays on open sessions still waiting for room; the note they had comes back.
        for i in out.indices where (out[i].why ?? "").hasPrefix(noRoom) && (out[i].isDone || at(out[i]) != nil) {
            let rest = (out[i].why ?? "").dropFirst(noRoom.count)
            out[i].why = String(rest.hasPrefix(" · ") ? rest.dropFirst(3) : rest)
        }
        return out
    }

    func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        if let d = try? enc.encode(self) { try? d.write(to: Paths.todos) }
    }
}

struct ActiveBlock: Codable {
    var kind: String          // "focus" | "break"
    var name: String          // what the time counts toward in Stats: the task rule, else the task
    var task: String?
    var todoId: String?
    var started: Double
    var ends: Double
    var minutes: Int
    var offSeconds: Double
    var apps: [String]? = nil   // the apps this session allows
    var snoozes: Int? = nil     // 5-minute passes used on covers this session
    var rule: String? = nil     // the task rule it matched, for its sites and Claude Code folders
    // What the time was actually spent on (seconds), so only real work counts:
    var activeSeconds: Double? = nil    // on task, with a key press, click or scroll in the last 90 seconds
    var offlineSeconds: Double? = nil   // away from the Mac on a task that allows it (paper, iPad)
    var idleSeconds: Double? = nil      // here, but nothing happening
    var pausedAt: Double? = nil         // paused since then: the timer, covers and drift checks stop
    var pausedSeconds: Double? = nil    // time spent paused before, which isn't time locked in
    var offline: Bool? = nil            // working off the Mac counts this session (paper, a book): away isn't drifting
    var breakEnds: Double? = nil        // on a mid-session break until then (paused); the session comes back after it
    var used: [String: Double]? = nil   // active seconds in each app (on task or neutral): what the task really needs
    var taskId: String? = nil           // its plan item's to-do list task, so its minutes reach it even after 4am moves the item
    var day: String? = nil              // the plan day ("yyyy-MM-dd") its counted time since the last carry was done on
    var carry: [String: Double]? = nil  // counted seconds done on earlier plan days (paused overnight, or past 4am)
    /// Minutes that count: active, plus away time on offline-ok tasks.
    var countedMinutes: Int { Int((((activeSeconds ?? 0) + (offlineSeconds ?? 0)) / 60).rounded()) }
    var tracked: Bool { activeSeconds != nil || offlineSeconds != nil || idleSeconds != nil }
    var isPaused: Bool { pausedAt != nil }
    /// Seconds locked in so far: since it started, less the time paused.
    func lockedSeconds(at t: Double) -> Double { max(0, min(t, pausedAt ?? t) - started - (pausedSeconds ?? 0)) }
    /// When it ends: while paused, the time it had left counts from `t`.
    func endsAt(_ t: Double) -> Double { pausedAt.map { t + (ends - $0) } ?? ends }
    /// Focused minutes as they're logged (Stats and the day goal go by them): counted minutes, never more than the time
    /// locked in, which leaves out paused time and time after it ran out. Untracked (old) sessions: locked-in time less
    /// time off task.
    func focusedMinutes(at t: Double) -> Int {
        let elapsed = Int(lockedSeconds(at: min(t, endsAt(t))) / 60)
        return tracked ? min(elapsed, countedMinutes) : max(0, elapsed - Int(offSeconds / 60))
    }
    /// Those minutes by the plan day they were done on: what was carried to earlier days, the rest on `day` (or `today`).
    func minutesByDay(at t: Double, today: String) -> [String: Int] {
        var left = focusedMinutes(at: t), out: [String: Int] = [:]
        for (d, seconds) in (carry ?? [:]).sorted(by: { $0.key < $1.key }) {
            let m = min(left, Int((seconds / 60).rounded()))
            if m > 0 { out[d, default: 0] += m; left -= m }
        }
        if left > 0 || out.isEmpty { out[day ?? today, default: 0] += left }
        return out
    }
}

/// The plan day as "yyyy-MM-dd". A day runs 4am to 4am, the same as Stats, so a late night belongs to the day before.
func today(_ now: Date = Date()) -> String { DateFormatter.ymd.string(from: Stats.day(of: now)) }
func tomorrowDate(_ now: Date = Date()) -> Date { PlanDay.tomorrow.date(now) }

func logTimestamp(_ d: Date = Date()) -> String {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX")
    return f.string(from: d)
}

func appendLog(_ ev: [String: Any]) {
    var e = ev
    if e["ts"] == nil { e["ts"] = logTimestamp() }
    if e["tz"] == nil { e["tz"] = utcOffset((e["ts"] as? String).flatMap(Stats.logTime.date(from:)) ?? Date()) }   // "ts" stays local time
    guard let d = try? JSONSerialization.data(withJSONObject: e), var line = String(data: d, encoding: .utf8) else { return }
    line += "\n"
    if let h = try? FileHandle(forWritingTo: Paths.log) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else { try? line.write(to: Paths.log, atomically: true, encoding: .utf8) }
}

// Small persistent state: the running session, the day the morning screen was passed, when lockin last quit mid-session.
struct AppState: Codable {
    var active: ActiveBlock?
    var plan_shown: String?
    var quit_at: Double?
    var commit: StartCommit? = nil    // the morning screen's "Start at 4:00" (see StartPlan.swift)
    var gate_again: String? = nil     // the day the morning screen came back for a broken start time (once a day)
    var week_reset: String? = nil     // the Monday ("yyyy-MM-dd") whose week review was shown
    static func load() -> AppState {
        guard let d = try? Data(contentsOf: Paths.state), let s = try? JSONDecoder().decode(AppState.self, from: d) else { return AppState() }
        return s
    }
    func save() { if let d = try? JSONEncoder().encode(self) { try? d.write(to: Paths.state) } }
}

func fmtTime(_ sec: Double) -> String {
    let s = max(0, Int(sec.rounded(.up)))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

// Runs the Python helper (plan text, recap text, the AI planner) with an environment Claude can log in from.
func runCoach(_ args: [String], input: String? = nil) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = [Paths.coach.path] + args
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let user = NSUserName()
    // PATH covers the usual install spots of the `claude` CLI (npm global, Homebrew, the native installer).
    var env = ["PATH": "\(home)/.local/bin:\(home)/.claude/local:\(home)/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
               "HOME": home, "USER": user, "LOGNAME": user, "LANG": "en_US.UTF-8", "TERM": "xterm",
               "FOCUS_DATA": Paths.dir.path, "FOCUS_CALEVENTS": Paths.calevents.path, "FOCUS_TODAY": today(),
               "PYTHONDONTWRITEBYTECODE": "1"]   // never write __pycache__ into the signed app bundle
    if ["todos", "test", "breakdown", "tiny"].contains(args.first ?? ""), let key = Keychain.get() { env["FOCUS_AI_KEY"] = key }  // only calls that reach the AI
    p.environment = env
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    let inp = Pipe(); p.standardInput = inp
    do { try p.run() } catch { return "" }
    if let input { inp.fileHandleForWriting.write(input.data(using: .utf8)!) }
    try? inp.fileHandleForWriting.close()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

/// Soonest start today ("HH:MM") for a session this long: after now, around calendar events and anything already
/// scheduled. "" if nothing fits before the end of the day. Runs the helper script, so call it off the main thread.
func soonestSlot(minutes: Int, skip: String? = nil) -> String {
    let out = runCoach(["slot", String(minutes)] + (skip.map { [$0] } ?? []))
    let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any]
    return obj?["start"] as? String ?? ""
}

extension DateFormatter {
    static let ymd: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()
}

func parseHHMM(_ s: String, on day: Date = Date()) -> Date? {
    let p = s.split(separator: ":").compactMap { Int($0) }
    guard p.count == 2, (0...23).contains(p[0]), (0...59).contains(p[1]) else { return nil }
    return Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: day)
}
/// A plan's "HH:MM" on its plan day, `day` being that day's date (Stats.day(of:), PlanDay.date()). A plan day runs 4am
/// to 4am (Stats.dayStartsAt), so a time before 4am is that night after midnight, not that morning: on Tuesday's plan
/// "00:30" is early Wednesday. Use it for times on the plan; parseHHMM reads a time on the calendar date it's given.
func parsePlanTime(_ s: String, day: Date = Stats.day(of: Date())) -> Date? {
    guard let t = parseHHMM(s, on: day) else { return nil }
    guard Calendar.current.component(.hour, from: t) < Stats.dayStartsAt else { return t }
    return Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: day)).flatMap { parseHHMM(s, on: $0) }
}
func hhmm(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}
/// "9:30 AM" for "09:30" ("" for no time).
func clockLabel(_ s: String?) -> String {
    guard let s, let d = parseHHMM(s) else { return "" }
    return d.formatted(date: .omitted, time: .shortened)
}
