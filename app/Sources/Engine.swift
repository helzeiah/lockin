import AppKit
import Combine
import Foundation

enum CardAction: Hashable {
    case dismiss, backToIt, snoozeDrift, startBreak, startNext, startTen, openPlanner, stop, confirmStop, addFive, startGoal, openStats
    case planTomorrow, planWeek
    case planFull                        // "Plan it full": tomorrow isn't planned light after a big day
    case startTodo(String), snoozeTodo(String), equipSkin(String)
    case lockInEvent(String), skipEvent(String), neverEvent(String)
    case planListTask(String), planListTaskTomorrow(String), startListTask(String)   // a to-do list task, by id
    case pause, resume
    case skipTodo(String)                // "Not today" on an Up next reminder: on the record
    case requestStop, takeBreak, stopForToday
    case phonePull                       // "Phone" on the away card: a phone pull, counted in the recap
    case workingOffline                  // "I'm on paper": away from the Mac counts for the rest of the session   // the stop button asks: finished, a break, or done for now
    case quitAnyway                      // quitting lockin mid-session, confirmed: the session ends as broken
    case moreTime(Int), finishSession   // "Time's up": keep going N more minutes, or call it done
}

/// A short message that drops out of the notch for a few seconds (check-ins). Never steals focus, never needs a click.
struct Flash: Equatable {
    let id = UUID()
    var text: String
    var icon: String
    var tint: String = "green"
}

/// What the cover is over: a distracting site or app, an app outside the session, or (outside sessions, before today
/// counts) a distraction you haven't earned yet.
struct Blocked: Equatable {
    enum Kind { case site, app, strict, earn }
    var site: String
    var app: String
    var frame: NSRect?
    var kind: Kind
    var strict: Bool { kind == .strict }
}

struct CardLine: Hashable { var text: String; var trailing: String = ""; var deadline = false; var bullet = true; var time = ""; var calendar = false }
struct CardButton: Hashable {
    var label: String; var action: CardAction; var primary = false
    /// Press and hold to confirm (Locked mode's way to end early), never one click.
    var hold = false
}
struct Card: Identifiable, Equatable {
    let id = UUID()
    var icon: String           // SF Symbol name
    var tint: String = "white" // white | green | orange | red | blue
    var title: String
    var subtitle: String = ""
    var lines: [CardLine] = []
    var buttons: [CardButton] = []
    var autoClose: Double? = nil
    var countdown: Date? = nil       // shows "in 12s" and runs onTimeout when it reaches zero
    var onTimeout: CardAction? = nil
    var xp: XPGain? = nil            // after a session: the XP bar fills from before to after
}

/// The once-a-second clock. Only views that show a running time observe it, so the tick doesn't redraw the whole
/// lockin window every second (that alone kept SwiftUI busy at about half a CPU core).
@MainActor
final class Clock: ObservableObject {
    static let shared = Clock()
    @Published var now = Date()   // set every second by tick() while something counts down
}

/// Has log.jsonl changed? Its size and modification time, checked with one stat call, so anything read from the log
/// (stats, XP, history) is worked out again only after a new line is written.
enum LogStamp {
    static func current() -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: Paths.log.path)
        return "\((a?[.size] as? NSNumber)?.intValue ?? 0)-\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }
}

@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()

    @Published var cfg: Config
    @Published var block: ActiveBlock? { didSet { if block != nil { breakEarned = false } } }
    /// The session that just ended offered a break (its card's "Break N min"): the Live Activity's Break button and
    /// lockin://break only work then, so a stop 30 seconds in can't buy an uncovered break.
    private(set) var breakEarned = false
    /// Set every second by tick() but not published, or every view on Engine would redraw every second: running times
    /// observe Clock. Engine publishes once a minute instead (see tick), for what's shown to the minute.
    var now = Date()
    private var shownMinute = 0
    @Published var drifting = false
    @Published var card: Card?
    /// The stats drop-down under the notch.
    @Published var statsShown = false
    @Published var plannerTab: PlannerTab = .plan
    /// The theme on right now (and Classic's color). Views key themselves to it, so equipping one redraws everything
    /// (see Skin.equip).
    @Published var skinId = Skin.current.key
    @Published var planDay: PlanDay = .today
    @Published var flash: Flash?
    private var flashTask: DispatchWorkItem?
    private var checkedIn: (half: Double, last: Double) = (0, 0)   // the session (by start time) each check-in already ran for
    @Published var todos: [Todo] = []
    @Published var tomorrow: [Todo] = []
    @Published var later: [String: [Todo]] = [:]   // days after tomorrow, by "yyyy-MM-dd"
    @Published var weekShort: [(String, Int)] = []    // deadline work that didn't fit this week: task, minutes
    @Published var habitHistory: [String: Set<String>] = [:]   // days each habit was done
    var weekPlanTask: DispatchWorkItem?
    @Published var chat: [ChatMsg] = []
    @Published var todayShape: DayShape?       // today's breaks and finish time, once you've answered
    @Published var tomorrowShape: DayShape?
    @Published var skippedEvents: Set<String> = []   // today's calendar events the plan goes through ("Ignore today")
    @Published var todayLevel: Commitment?     // how much you can commit to: sessions get cut to its size
    @Published var tomorrowLevel: Commitment?
    @Published var listTasks: [ListTask] = []  // the running to-do list
    @Published var listError: String?
    @Published var breakingDown: String?       // the list task the AI is breaking into steps
    @Published var events: [CalEvent] = []
    @Published var upNext: String? = nil   // "Co-op in 25m" by the menu-bar ring, within an hour of a planned start (UpNext.swift)
    @Published var tomorrowEvents: [CalEvent] = []   // tomorrow's calendar, so its plan is timed around it too
    private var lastDay = today()
    @Published var planning = false
    @Published var weekPlanning = false   // Plan my week is working (separate from the AI planner)
    @Published var planError: String?
    /// What the last typed edit did, shown under the plan box for a few seconds ("Done: LeetCode · Essay → 3:00 PM").
    @Published var planNote: String?
    private var planNoteTask: DispatchWorkItem?
    @Published var blocked: Blocked? = nil
    @Published var gateShown = false
    /// Focused minutes today (finished sessions), refreshed when a session ends and once a minute.
    @Published var todayMinutes = 0
    /// The app you were last in, other than lockin itself (the menu's popover makes lockin the front app).
    @Published var lastExternalApp = ""

    private var timers: [Timer] = []
    var driftSince: Date?
    var lastNudge: Date?
    private var snoozeUntil = Date.distantPast
    private var snoozedSites: [String: Date] = [:]
    private var lastOnTask: (app: String, url: String)?
    /// Where the work was this session, newest first: apps and browser tabs you were on task in (a few, so one you've
    /// closed since has a fallback). "Back to work" goes to the first one that's still there.
    var recentWork: [(app: String, url: String)] = []

    private var lastIdleNudge = Date().addingTimeInterval(-30 * 60)
    private var lastBlockEnd = Date.distantPast
    private(set) var nextBreakMinutes = 5      // what the last session earned (Config.breakAfter)
    private var timeUp: (ends: Double, card: UUID, deadline: Date)?   // the "Time's up" card asked for the running session
    private(set) var answered = Set<UUID>()   // "Up next" cards answered (Start, In 10 min, Not today): not missed
    @Published private(set) var coverShownAt = Date.distantPast
    private var lastCoverSound = Date.distantPast
    private var closeTask: DispatchWorkItem?
    private var checking = false
    private var askedEvents = Set<String>()
    private var promptedTodos = Set<String>()
    private var minuteCount = 0
    private var lastEval: Date?
    /// Real work needs a key press, click or scroll this recently (reading and thinking get some slack).
    static let activeWindow: Double = 90

    /// The running session's rules: only its apps (plus always-fine ones), its task rule's sites and Claude folders.
    var preset: Preset? {
        guard let b = block, b.kind == "focus" else { return nil }
        let rule = (b.rule ?? (b.apps == nil ? b.name : nil)).flatMap { r in cfg.blocks.first { $0.name == r } }
        let apps = b.apps ?? rule?.apps ?? cfg.lockin_apps ?? []
        let terminal = apps.contains { Detect.terminals.contains($0) }
        var p = rule ?? Preset(name: b.name, minutes: b.minutes)
        p.apps = apps
        p.strict = true
        p.terminal_ok = terminal
        if b.offline == true { p.offline_ok = true }   // "on paper" for this session
        p.any_claude = (rule?.projects ?? []).isEmpty ? terminal : false   // no folder rule: any Claude session counts
        return p
    }
    var isBreak: Bool { block?.kind == "break" }
    var remaining: Double { (block?.endsAt(now.timeIntervalSince1970) ?? 0) - now.timeIntervalSince1970 }
    var isPaused: Bool { block?.isPaused ?? false }
    var progress: Double {
        guard let b = block else { return 0 }
        return min(1, max(0, 1 - remaining / Double(b.minutes * 60)))
    }
    var nextTodo: Todo? { todos.first { !$0.isDone && !$0.isHabit } ?? todos.first { !$0.isDone } }   // sessions before habits
    var goal: Int { cfg.stats_goal ?? 25 }
    var todayCounts: Bool { todayMinutes >= goal }

    // Passes: "Give me 5 min" waits a few seconds (friction), runs out, and doesn't exist in Locked mode.
    static let snoozesPerBlock = 2
    static let snoozeWait = 10.0
    static let lockedHideDelay = 3.0   // Locked mode: a covered app is hidden this long after the cover goes up
    /// Seconds until Locked mode hides the covered app (for the cover's countdown).
    var hideIn: Int { max(0, Int((Engine.lockedHideDelay - Date().timeIntervalSince(coverShownAt)).rounded(.up))) }
    var locked: Bool { cfg.locked }
    /// Free time is earned: today counts, and (unless it's set to the goal only) everything on today's plan is done.
    var freeTimeEarned: Bool {
        guard todayCounts else { return false }
        return (cfg.earn_until ?? "goal") == "goal" || todos.allSatisfy { $0.isDone || $0.isHabit }   // habits never block it
    }
    /// What's still between you and your free time, for the cover.
    var earnLeft: String {
        if !todayCounts { let need = max(1, goal - todayMinutes); return "\(need) more focused minute\(need == 1 ? "" : "s") today" }
        let open = todos.filter { !$0.isDone && !$0.isHabit }
        return open.count == 1 ? "\(open[0].task), the last thing on today's plan," : "the \(open.count) things left on today's plan"
    }
    /// Earning free time: outside sessions, distractions stay covered until it's earned.
    var earning: Bool { (cfg.earn_free_time ?? true) && !freeTimeEarned && !SetupWindow.needed }
    /// Quitting lockin mid-session was confirmed (see App.applicationShouldTerminate).
    var quitConfirmed = false
    private var lastBreakAsk = 0.0   // when "Break's over" last asked
    private var freePassesKey: String { "freePasses-" + today() }
    var freePassesUsed: Int { UserDefaults.standard.integer(forKey: freePassesKey) }
    var passesLeft: Int {
        if locked { return 0 }
        if blocked?.kind == .earn { return max(0, (cfg.free_passes ?? 3) - freePassesUsed) }
        return max(0, Engine.snoozesPerBlock - (block?.snoozes ?? 0))
    }
    /// Seconds until a pass (or "Add to this session") can be clicked on the current cover.
    var snoozeWaitLeft: Int { max(0, Int((Engine.snoozeWait - now.timeIntervalSince(coverShownAt)).rounded(.up))) }
    /// An app outside the session that isn't a distraction can be added to it (it's logged).
    var canAddBlockedApp: Bool {
        guard let b = blocked, b.kind == .strict, block?.kind == "focus" else { return false }
        return anyIn(b.app, cfg.distractions.apps) == nil
    }

    init() {
        DataSnapshot.takeIfNewVersion()   // first launch of a new version: the data folder is copied before anything migrates
        cfg = Config.load() ?? .empty
        reloadTodos()
        restoreSession()
        noteRelaunch(); syncRelaunchGuard()   // RelaunchGuard.swift
        todayMinutes = finishedToday()
        habitHistory = Habits.history()
    }

    /// Picks the running session back up after a restart (a paused one waits, however long lockin was quit). One that
    /// ran out meanwhile, whether lockin quit with the Mac (logout, restart) or crashed, ends the way it would have:
    /// done, dated at its end, its plan item ticked off. Never dropped, and never logged as a quit it wasn't.
    func restoreSession() {
        noteKeyReset()
        var s = AppState.load()
        guard let a = s.active else { if s.quit_at != nil { s.quit_at = nil; s.save() }; return }
        s.quit_at = nil
        if a.isPaused || a.ends > Date().timeIntervalSince1970 { s.save(); block = a; return }
        s.active = nil; s.save()
        guard a.kind == "focus" else { return }
        block = a
        stopBlock(completed: true, silent: true, at: a.ends)
    }

    /// The signing key was lost from both its places, so a new one was made (see Integrity.loadKey): said once, rather
    /// than XP quietly starting over.
    private func noteKeyReset() {
        Integrity.prepare()
        guard Integrity.wasReset else { return }
        show(Card(icon: "exclamationmark.shield.fill", tint: "orange", title: "Your XP key was reset",
                  subtitle: "lockin's signing key was missing, so XP from before now can't be checked and starts again. Your minutes and streak still count.",
                  buttons: [CardButton(label: "OK", action: .dismiss, primary: true)]), close: 20)
    }

    func start() {
        archiveStaleParked(); updateUpNext()
        LiveIsland.start(self)   // the session as a real Live Activity on macOS 27.3+ (no-op in other builds)
        timers = [
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in Task { @MainActor in self.tick() } },
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in Task { @MainActor in self.check() } },
            Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in self.minute() } },
        ]
        let nc = NSWorkspace.shared.notificationCenter
        lastExternalApp = Detect.frontApp() == selfAppName ? "" : Detect.frontApp()
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            let name = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.localizedName ?? ""
            Task { @MainActor in
                if !name.isEmpty, name != selfAppName { self.lastExternalApp = name }
                self.check()   // switching apps gets covered right away, not on the next 2-second check
            }
        }
        for n in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Task { @MainActor in self.morningCheck() } }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            Task { @MainActor in self.morningCheck() }
        }
        refreshEvents()
        planWeekIfDue()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.morningCheck() }
    }

    func reloadConfig() { if let c = Config.load() { cfg = c; statsCache = nil } }
    func reloadTodos() {
        let d = TodoDoc.load()      // rolls yesterday's leftovers onto the to-do list, tomorrow into today
        todos = d.items
        tomorrow = d.tomorrow ?? []
        later = d.later ?? [:]
        chat = d.chat ?? []
        todayShape = d.shape
        tomorrowShape = d.tomorrow_shape
        todayLevel = d.level
        tomorrowLevel = d.tomorrow_level
        skippedEvents = Set(d.skip_events ?? [])
        syncListFromPlan(d)
    }
    func list(_ day: PlanDay) -> [Todo] {
        switch day.offset { case 0: return todos; case 1: return tomorrow; default: return later[day.key()] ?? [] }
    }
    func shape(_ day: PlanDay) -> DayShape? { day == .today ? todayShape : day == .tomorrow ? tomorrowShape : nil }
    /// 3.1: the energy picker is gone (sweet-spot sizing and the Light day toggle replaced it), so a level an older
    /// version saved no longer reshapes the day.
    func level(_ day: PlanDay) -> Commitment? { nil }

    /// How much you can commit to on a day, saved the moment you pick it: the day is re-cut to its size and re-ordered
    /// hardest first. Picking the same one again clears it (sessions then stay as they are).
    func setLevel(_ level: Commitment?, day: PlanDay) {
        guard !day.isLater else { return }
        var d = TodoDoc.load()
        if day == .today { d.level = level } else { d.tomorrow_level = level }
        d.save(); reloadTodos()
        appendLog(["type": "commitment", "day": day.rawValue, "level": level?.rawValue ?? ""])
        arrangeDay(day, recut: true)
        showPlanNote(level.map { "\($0.title) energy: \($0.blurb.prefix(1).lowercased() + $0.blurb.dropFirst())" } ?? "Energy cleared: sessions as planned")
    }

    /// Whether the morning screen asks about breaks and a finish time.
    func setAskDayShape(_ on: Bool) {
        editConfig { $0["ask_day_shape"] = on }
        reloadConfig()
    }

    func refreshEvents() {
        guard (cfg.calendar_mode ?? "ask") != "off" else { events = []; tomorrowEvents = []; return }
        DispatchQueue.global(qos: .utility).async {
            let ev = CalendarFeed.events(), next = CalendarFeed.events(on: tomorrowDate())
            Task { @MainActor in self.events = ev; self.tomorrowEvents = next }
        }
    }

    // MARK: planning (works without any AI)

    /// The plan box's clock for a day (see PlanClock): today from now, or after the running session and its break;
    /// another day from your active hours' start. Work stops at the day's finish time (see bounds).
    func planClock(_ day: PlanDay) -> PlanClock {
        let end = PlanClock.minutes(of: bounds(day).end)
        guard day == .today else { return PlanClock(now: nil, start: (cfg.active_hours ?? [8, 23])[0] * 60, end: end) }
        let now = PlanClock.minutes(of: Date())
        return PlanClock(now: now, start: max(PlanClock.roundUp(PlanClock.minutes(of: planAnchor)), PlanClock.roundUp(now)), end: end)
    }

    /// What you typed into the plan box, without any AI (see PlanOps.direct): new tasks get a time and their apps, and
    /// edits change the session they mean ("done leetcode", "essay at 3pm", "push emails to tomorrow", "make essay 30
    /// min", "free at 8"). What it can't do, the plan note says. Later days always come here; other days with the AI off.
    func applyTyped(_ text: String, day: PlanDay) {
        let rest = splitHabits(text)
        guard rest.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        let ops = PlanOps.direct(rest, items: list(day), clock: planClock(day), lenient: true,
                                 current: day == .today ? block?.todoId : nil, today: day == .today) ?? []
        applyEdits(ops, text: rest, reply: "", day: day, list: openListTasks(day), chat: false)
    }

    /// "typing practice 15 daily": the daily habits in what you typed (see addHabit), and the rest as it was.
    static func habitParts(_ text: String) -> (habits: [String], rest: String) {
        var habits: [String] = [], rest = "", part = ""
        func flush(_ sep: String) {
            // "read 20 min every day", "gym daily at 7", "meditate every morning" (not "review daily notes")
            if let r = part.range(of: #"(?i)\s+(?:daily|every\s?day|each\s+day|every\s+(?:morning|night|evening))(?=\s*[.!]*\s*$|\s+(?:at|@|from|for|around|\d))"#, options: .regularExpression),
               part[..<r.lowerBound].contains(where: \.isLetter) {
                habits.append((String(part[..<r.lowerBound]) + String(part[r.upperBound...]))
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".!"))))
            } else { rest += part + sep }
            part = ""
        }
        for ch in text { if ch == "\n" || ch == "," || ch == ";" { flush(String(ch)) } else { part.append(ch) } }
        flush("")
        return (habits, rest)
    }
    /// Adds the habits in what you typed; the rest comes back.
    private func splitHabits(_ text: String) -> String {
        let parts = Engine.habitParts(takeTravel(text))   // "travel jan 12" marks a travel day (Travel.swift)
        for h in parts.habits { addHabit(h) }
        return parts.rest
    }

    /// To-do list tasks not on the day's plan yet: what the planner can add by name.
    func openListTasks(_ day: PlanDay) -> [ListTask] {
        let items = list(day)
        return listTasks.filter { t in !t.isDone && !items.contains { $0.task_id == t.id } }
    }

    func showPlanNote(_ text: String) {
        planNoteTask?.cancel()
        planNote = text
        let w = DispatchWorkItem { [weak self] in Task { @MainActor in self?.planNote = nil } }
        planNoteTask = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
    }

    /// The plan follows the day (see TodoDoc.retimed): today's open sessions re-timed from `from` around the calendar
    /// and your breaks, ending by your finish time. Returns how many moved; the plan note says if some no longer fit.
    /// Today not between midnight and 4am, when the clock and the plan day disagree. Tomorrow's sessions only move out
    /// of the way of its calendar, breaks and finish time.
    @discardableResult func shiftPlan(from: Date, freed: (start: Date, end: Date)? = nil, last: String? = nil, day: PlanDay = .today) -> Int {
        let r = retimeDay(from: from, freed: freed, last: last, day: day)
        if r.dropped > 0 { showPlanNote(wontFitNote(r.dropped, day: day)) }
        return r.moved
    }
    /// shiftPlan's work, quietly: how many sessions moved, and how many of those lost their time (no room left).
    private func retimeDay(from: Date, freed: (start: Date, end: Date)? = nil, last: String? = nil, day: PlanDay = .today) -> (moved: Int, dropped: Int) {
        let (now, busy, end) = bounds(day)
        if day.isLater { return (0, 0) }
        if day == .today { guard Calendar.current.isDate(Stats.day(of: now), inSameDayAs: now) else { return (0, 0) } }
        var d = TodoDoc.load()
        let list = d.list(day)
        let new = TodoDoc.retimed(list, from: from, busy: busy, dayEnd: end, now: now, freed: freed,
                                  keep: day == .today ? block?.todoId : nil, last: last, breakAfter: cfg.breakAfter)
        guard new != list else { return (0, 0) }   // a note changing alone is saved too
        d.edit(day) { $0 = new }; d.save(); reloadTodos()
        let pairs = zip(list, new)
        return (pairs.filter { $0.start != $1.start }.count, pairs.filter { !($0.start ?? "").isEmpty && ($1.start ?? "").isEmpty }.count)
    }
    /// "2 sessions won't fit before 11:30 PM. Shorten or move them".
    func wontFitNote(_ n: Int, day: PlanDay) -> String {
        "\(n) session\(n == 1 ? "" : "s") won't fit before \(finishLabel(day)). Shorten or move \(n == 1 ? "it" : "them")"
    }
    /// When work stops that day, "11:30 PM": your finish time, else the day_end setting.
    func finishLabel(_ day: PlanDay) -> String { clockLabel(shape(day)?.finish ?? cfg.day_end ?? "23:30") }

    /// What a day's sessions fit around: its "now" (tomorrow: its start), calendar events and your breaks, and when
    /// work stops (your finish time, else the day_end setting). All on the plan day: after midnight, today's finish
    /// is still last night's, and "done by 12:30 AM" means the night after the day, not that morning.
    func bounds(_ day: PlanDay, now clock: Date = Date()) -> (now: Date, busy: [(Date, Date)], end: Date) {
        let date = day.date(clock), now = day == .today ? clock : date
        let shape = self.shape(day)
        let cal = day == .today ? events.filter { !isSkipped($0) } : day == .tomorrow ? tomorrowEvents : []
        let busy = cal.filter { !$0.allDay }.map { ($0.start, $0.end) } + (shape?.busy(on: date) ?? [])
        let end = parsePlanTime(shape?.finish ?? cfg.day_end ?? "23:30", day: date) ?? parsePlanTime("23:30", day: date) ?? date
        return (now, busy, end)
    }

    /// Your answer to "when are your breaks, and when do you finish?" for a day: saved with the plan, remembered as the
    /// starting point next time (not a Skip: that isn't your usual day), and the plan moves to fit it.
    func setShape(_ shape: DayShape, day: PlanDay, remember: Bool = true) {
        guard !day.isLater else { return }
        var d = TodoDoc.load()
        let on = day == .today ? Date() : day.date()   // where bounds() puts the breaks
        let before = (day == .today ? d.shape : d.tomorrow_shape)?.busy(on: on) ?? [], after = shape.busy(on: on)
        let was = Dictionary(d.list(day).map { ($0.id, $0.start ?? "") }, uniquingKeysWith: { a, _ in a })
        if day == .today { d.shape = shape } else { d.tomorrow_shape = shape }
        if remember { DayShape.last = shape }
        // A break taken out or cut short frees its time (the earliest such stretch: the rest of the day queues behind
        // it). The session right behind it moves up to where that time starts, or as close as the plan allows, and the
        // ones queued behind it follow (shiftPlan's pull, from its old slot). The pull alone would put it straight
        // after the session before it, so free time ahead of the break would swallow it too: at 9am, with nothing
        // planned before lunch, the afternoon would move to 9am.
        func uncovered(_ a: Date, _ b: Date) -> (start: Date, end: Date)? {   // the first part of a...b no break covers now
            var s = a
            for (x, y) in after.sorted(by: { $0.0 < $1.0 }) where x < b && y > s {
                if x > s { return (s, x) }
                s = y
            }
            return s < b ? (s, b) : nil
        }
        var pull: (start: Date, end: Date)?
        let shifts = day != .today || Calendar.current.isDate(Stats.day(of: on), inSameDayAs: on)   // shiftPlan sits out 12-4am
        if shifts, let f = before.compactMap({ uncovered($0.0, $0.1) }).min(by: { $0.start < $1.start }) {
            let to = Date(timeIntervalSince1970: (f.start.timeIntervalSince1970 / 300).rounded(.up) * 300)
            let keep = day == .today ? block?.todoId : nil
            // the first session after it that shiftPlan moves: open, not running, not a repeat or calendar session,
            // not a time you set
            if let x = d.list(day).first(where: { t in !t.isDone && t.source == nil && !(t.pinned ?? false) && t.id != keep
                                                   && (parsePlanTime(t.start ?? "", day: day.date()).map { $0 >= f.start } ?? false) }),
               let old = parsePlanTime(x.start ?? "", day: day.date()), old > to, old <= f.end.addingTimeInterval(600) {
                d.edit(day) { l in if let i = l.firstIndex(where: { $0.id == x.id }) { l[i].start = hhmm(to) } }
                pull = (old, old.addingTimeInterval(Double(x.left + cfg.breakAfter(x.left)) * 60))
            }
        }
        d.save(); reloadTodos()
        let timed = Set(list(day).filter { !$0.isDone && !($0.start ?? "").isEmpty }.map(\.id))
        shiftPlan(from: day == .today ? planAnchor : day.date(), freed: pull, day: day)
        let n = list(day).filter { ($0.start ?? "") != was[$0.id] }.count
        let dropped = list(day).filter { timed.contains($0.id) && ($0.start ?? "").isEmpty }.count
        appendLog(["type": "day_shape", "day": day.rawValue, "breaks": shape.breaks.map { "\($0.start)+\($0.minutes)" }, "finish": shape.finish ?? ""])
        if dropped > 0 { showPlanNote("\(dropped) session\(dropped == 1 ? "" : "s") won't fit before \(clockLabel(shape.finish ?? cfg.day_end ?? "23:30")). Shorten or move \(dropped == 1 ? "it" : "them")") }
        else if n > 0 { showPlanNote("Moved \(n) session\(n == 1 ? "" : "s") around your day") }
    }
    /// When the next session can start: after the running one (and its break), else now.
    var planAnchor: Date {
        guard let b = block else { return Date() }
        return Date(timeIntervalSince1970: b.endsAt(Date().timeIntervalSince1970) + (b.kind == "focus" ? Double(cfg.breakAfter(b.minutes)) * 60 : 0))
    }
    /// The slot a to-do on today's plan was set for.
    func slot(of id: String) -> (start: Date, end: Date)? {
        guard let t = todos.first(where: { $0.id == id }), let a = parsePlanTime(t.start ?? "") else { return nil }
        return (a, a.addingTimeInterval(Double(t.left) * 60))
    }

    func addTodo(task: String, minutes: Int, start: String, day: PlanDay = .today, apps: [String]? = nil, rule: String? = nil, pinned: Bool = false) {
        var d = TodoDoc.load()
        d.edit(day) { $0.append(Todo(id: Todo.newId(), task: task, block: rule ?? "", minutes: minutes, start: start, apps: apps,
                                     pinned: pinned && !start.isEmpty ? true : nil)) }
        d.save(); reloadTodos()
    }

    /// Edits a session wherever it is this week. Only the fields passed change. A new time is one
    /// you chose, so the plan flows around it (pinned) until it goes by.
    func updateTodo(_ id: String, task: String? = nil, start: String? = nil, minutes: Int? = nil, apps: [String]? = nil) {
        var d = TodoDoc.load()
        func apply(_ t: inout Todo) {
            if let task { t.task = task }
            if let start, start != t.start { t.start = start; t.pinned = start.isEmpty ? nil : true; t.auto = nil }
            if let minutes, minutes != t.minutes { t.minutes = minutes; t.auto = nil; t.full = nil; t.sized = false }   // yours now: re-planning leaves it
            if let apps { t.apps = apps }
        }
        let onToday = d.items.contains { $0.id == id }
        if d.day(of: id) != nil { d.update(id, apply) }
        else { return }
        d.sortItems(); d.save(); reloadTodos()
        if onToday, start != nil || minutes != nil { shiftPlan(from: planAnchor) }   // anything it now overlaps moves out of the way
        if var b = self.block, b.todoId == id {      // edited while it's running
            if let task { b.task = task }
            if let apps { b.apps = apps }
            self.block = b; persist()
        }
    }
    /// Removing an open session from today frees its slot: the ones queued right behind it move up.
    func deleteTodo(_ id: String) {
        let freed = todos.contains { $0.id == id && !$0.isDone } && block?.todoId != id ? slot(of: id) : nil
        var d = TodoDoc.load()
        d.remove(id)
        d.save(); reloadTodos()
        if let freed { shiftPlan(from: planAnchor, freed: freed) }
    }
    /// Moves a session to another day this week. It keeps its time between today and tomorrow; later days are untimed.
    /// Moved by hand, it's yours: the week planner won't move it again.
    func move(_ id: String, to day: PlanDay) {
        var d = TodoDoc.load()
        guard var t = d.week.first(where: { $0.todo.id == id })?.todo else { return }
        d.remove(id)
        t.auto = nil
        if day.isLater { t.start = ""; t.pinned = nil }
        d.edit(day) { $0.append(t) }
        d.save(); reloadTodos()
    }
    /// "Clear today": the day's open sessions go, and today's AI chat. Done ones stay on the record, and habits and
    /// repeating sessions stay, since their copies only come back at the next rollover.
    func clearDay(_ day: PlanDay = .today) {
        var d = TodoDoc.load()
        d.edit(day) { $0.removeAll { !$0.isDone && !$0.isRoutine } }
        if day == .today { d.chat = [] }
        d.save(); reloadTodos()
    }

    // MARK: repeating sessions

    var routines: [Routine] { cfg.routines ?? [] }
    func routine(for t: Todo) -> Routine? { t.isRoutine ? routines.first { $0.id == t.ref } : nil }

    /// Makes a to-do repeat on these days (1 = Sunday), or stop repeating with nil/empty.
    func setRepeat(_ t: Todo, days: [Int]?) {
        var list = routines
        var d = TodoDoc.load()
        func mark(_ source: String?, _ ref: String?) { d.update(t.id) { $0.source = source; $0.ref = ref; $0.auto = nil } }
        if let days, !days.isEmpty {
            let id = t.isRoutine ? (t.ref ?? Todo.newId()) : Todo.newId()
            let r = Routine(id: id, task: t.task, minutes: t.minutes, start: (t.start ?? "").isEmpty ? "09:00" : t.start!, days: days.sorted(), apps: t.apps)
            if let i = list.firstIndex(where: { $0.id == id }) { list[i] = r } else { list.append(r) }
            mark("routine", id)
        } else if let ref = t.ref {
            list.removeAll { $0.id == ref }
            mark(nil, nil)
        }
        d.save()
        saveRoutines(list)
        reloadTodos()
    }
    func deleteRoutine(_ id: String) { saveRoutines(routines.filter { $0.id != id }) }
    func saveRoutines(_ list: [Routine]) {
        let arr = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(list))) ?? []
        editConfig { $0["routines"] = arr }
        reloadConfig()
    }

    // MARK: sessions

    /// Starts a session. Its apps come from the to-do, else a task rule, else what you used last time, else your
    /// lock-in apps. Everything else gets covered until it ends.
    func startSession(task: String?, minutes: Int, apps: [String]? = nil, rule: String? = nil, todoId: String? = nil) {
        if block?.kind == "focus" { stopBlock(completed: false, silent: true, how: "replaced") }
        let m = min(max(minutes, 1), 480)
        var allowed = apps
        var ruleName = rule
        if allowed == nil, let rule, let r = cfg.blocks.first(where: { $0.name == rule }), !(r.apps ?? []).isEmpty { allowed = r.apps }
        if allowed == nil, let task, !task.isEmpty {
            let match = TaskMatch.apps(for: task, cfg: cfg)
            allowed = match.apps; ruleName = ruleName ?? match.rule
        }
        let apps = allowed ?? cfg.lockin_apps ?? []
        let t = Date().timeIntervalSince1970
        block = ActiveBlock(kind: "focus", name: ruleName ?? task ?? "Focus", task: task, todoId: todoId, started: t,
                            ends: t + Double(m * 60), minutes: m, offSeconds: 0, apps: apps, rule: ruleName)
        driftSince = nil; lastNudge = nil; snoozeUntil = .distantPast; snoozedSites = [:]; lastOnTask = nil; recentWork = []; drifting = false; blocked = nil
        block?.activeSeconds = 0; block?.offlineSeconds = 0; block?.idleSeconds = 0; lastEval = nil
        block?.day = today()
        block?.taskId = todoId.flatMap { id in TodoDoc.load().week.first { $0.todo.id == id }?.todo.task_id }   // 4am can move the item; not its task
        if let task, TaskMatch.offline(for: task, history: TaskMatch.history()) { block?.offline = true }   // paper work, as before
        appendLog(["type": "block_start", "name": block!.name, "minutes": m, "task": task ?? "", "apps": apps])
        persist()
        if let todoId, todos.contains(where: { $0.id == todoId }) {   // started early or late: the rest of today moves to fit
            let planned = slot(of: todoId)
            var d = TodoDoc.load()
            if let i = d.items.firstIndex(where: { $0.id == todoId }) { d.items[i].start = hhmm(Date()); d.items[i].pinned = nil; d.save() }
            reloadTodos()
            shiftPlan(from: planAnchor, freed: planned)
        }
        if AppState.load().plan_shown != today() { passGate(how: "session") }   // starting work counts as starting the day
        let names = apps.prefix(3).joined(separator: ", ") + (apps.count > 3 ? " +\(apps.count - 3)" : "")
        show(Card(icon: "lock.fill", tint: "green", title: task ?? "Locked in",
                  subtitle: "\(m) min · " + (apps.isEmpty ? "only your always-fine apps" : names)), close: 2.6)
        play("Tink", volume: 0.35)
        noteSessionStarted(todoId: todoId, task: task)   // its first step in the notch; a start time kept (StartPlan.swift)
        resumeLastSpot()   // reopens where you left off on this task (Resume.swift)
    }

    /// A plan item's session. A shorter one ("Just 10 min", "Lock in 25 min") stays linked too: its minutes count
    /// toward the item, which it finishes only if it covers what's left (see stopBlock).
    func startTodo(_ t: Todo, minutes: Int? = nil) {
        startSession(task: t.task, minutes: minutes ?? t.left, apps: t.apps, rule: t.block.isEmpty ? nil : t.block, todoId: t.id)
    }
    /// No task, just a length: your lock-in apps only.
    func startQuick(minutes: Int) { startSession(task: nil, minutes: minutes, apps: cfg.lockin_apps ?? []) }
    /// lockin://start?block=Name: a task rule by name (kept from v1).
    func startBlock(_ p: Preset, minutes: Int? = nil, task: String? = nil) {
        startSession(task: task ?? p.name, minutes: minutes ?? p.minutes, apps: (p.apps ?? []).isEmpty ? nil : p.apps, rule: p.name)
    }
    func presetFor(_ name: String) -> Preset? {
        let n = name.lowercased()
        guard !n.isEmpty else { return nil }
        return cfg.blocks.first { $0.name.lowercased() == n } ?? TaskMatch.rule(for: name, in: cfg.blocks)
    }

    /// A break as long as the last session earned (see Config.breakAfter).
    func startBreak() {
        let m = nextBreakMinutes, t = Date().timeIntervalSince1970
        block = ActiveBlock(kind: "break", name: "Break", task: nil, todoId: nil, started: t, ends: t + Double(m * 60), minutes: m, offSeconds: 0)
        blocked = nil; persist()
    }

    /// "+5 min" from the menu or the notch: the same as "+5" on the "Time's up" card, so a card still counting down
    /// can't end the session anyway.
    func addFive() { moreTime(5) }

    /// Pauses the session: the timer stops, covers come down and drift isn't checked until you resume. Paused time
    /// doesn't count as locked in.
    func pause() {
        guard var b = block, b.kind == "focus", !b.isPaused else { return }
        b.pausedAt = Date().timeIntervalSince1970
        block = b; blocked = nil; drifting = false; driftSince = nil; lastNudge = nil; persist()
        appendLog(["type": "paused", "task": b.task ?? "", "left_min": Int((remaining / 60).rounded())])
        showFlash("Paused · \(fmtTime(remaining)) left", icon: "pause.fill", tint: "white")
    }
    /// Picks the session back up with the time it had left.
    func resume() {
        guard var b = block, let at = b.pausedAt else { return }
        b.breakEnds = nil
        let away = Date().timeIntervalSince1970 - at
        b.ends += away; b.pausedSeconds = (b.pausedSeconds ?? 0) + away; b.pausedAt = nil
        block = b; lastEval = nil; persist()
        appendLog(["type": "resumed", "task": b.task ?? "", "paused_min": Int(away / 60)])
        showFlash("Back to it · \(fmtTime(remaining)) left", icon: "play.fill", tint: "green")
    }

    /// Ends the session. `completed` = its time ran out, or you finished it; anything else is ending early (it still
    /// counts its minutes). `at`: when it ended, if that was earlier (it ran out while lockin wasn't running).
    func stopBlock(completed: Bool, silent: Bool = false, how: String = "stopped", at end: Double? = nil) {
        guard let b = block else { return }
        if b.kind == "focus" { rememberResumeSpot(b) }   // one-click resume next time (Resume.swift)
        let t = min(end ?? .infinity, Date().timeIntervalSince1970), ended = Date(timeIntervalSince1970: t)
        block = nil; blocked = nil; drifting = false; lastBlockEnd = ended; statsCache = nil; persist()
        if b.kind == "break" {
            if !silent {
                let n = nextTodo
                show(Card(icon: "cup.and.saucer.fill", tint: "orange", title: "Break's over",
                          subtitle: n.map { "Next: \($0.task)" } ?? "Ready for another session?",
                          buttons: [CardButton(label: "Not yet", action: .dismiss)] + (n != nil ? [CardButton(label: "Lock in", action: .startNext, primary: true)] : [CardButton(label: "Plan", action: .openPlanner, primary: true)])))
            }
            return
        }
        // Paused time isn't locked in, and nor is time after it ran out (asleep, or the "Time's up" card waiting).
        let lockedTo = min(t, b.endsAt(t))
        let elapsed = Int(b.lockedSeconds(at: lockedTo) / 60)
        nextBreakMinutes = cfg.breakAfter(elapsed)   // the break scales with how long you were locked in
        // Only real work counts: active minutes, plus away time on offline-ok tasks. (Old sessions: elapsed minus off-task.)
        let focused = b.focusedMinutes(at: t)
        let idleMin = Int(((b.idleSeconds ?? 0) / 60).rounded())
        let activeMin = Int(((b.activeSeconds ?? 0) / 60).rounded()), offlineMin = Int(((b.offlineSeconds ?? 0) / 60).rounded())
        let how = completed ? (how == "stopped" ? "timer" : how) : how
        let item = b.todoId.flatMap { id in TodoDoc.load().week.first { $0.todo.id == id }?.todo }
        if restartIfEarly(b, at: t, completed: completed, how: how, silent: silent) { return }   // the first 2 minutes: a restart
        let rBefore = rewards(), minutesBefore = todayMinutes   // read before this session is in the log
        var entry: [String: Any] = ["type": "block_end", "v": Integrity.version, "ts": logTimestamp(ended), "name": b.name, "task": b.task ?? "",
                                    "completed": completed, "how": how, "planned_min": b.minutes, "elapsed_min": elapsed, "focused_min": focused,
                                    "active_min": activeMin, "offline_min": offlineMin, "idle_min": idleMin, "apps": b.apps ?? [],
                                    "offline": b.offline ?? false, "goal": goal]   // the goal in force today, for its +25
        if let id = b.todoId { entry["todo"] = id }   // finishing pays +10 once per plan item
        // Minutes done on an earlier plan day (paused overnight, or across 4am) count for the day they were done on.
        let endDay = today(ended), days = b.minutesByDay(at: t, today: endDay)
        if days.keys.contains(where: { $0 != endDay }) { entry["days"] = days }
        // The apps that actually had your attention (a minute or more), so the next similar task gets those.
        let used = (b.used ?? [:]).filter { $0.value >= 60 }.mapValues { Int($0 / 60) }
        if !used.isEmpty { entry["used"] = used }
        entry["sig"] = Integrity.sign(entry)
        appendLog(entry)
        let rLogged = rewards()   // what the session itself earned, for its card
        let st = stats()
        todayMinutes = st.todayMinutes   // before the plan item is ticked off, so "today counts" (checkDayDone) sees it
        // Its minutes count toward its to-do list task, through the task it started with (4am can move the plan item).
        if let tid = b.taskId ?? item?.task_id, focused > 0 { updateListTask(tid) { $0.worked = ($0.worked ?? 0) + focused } }
        if let item {
            // Done when it finished the plan item: "Finished", or its time ran out and it covered what was left. A
            // shorter one ("Just 10 min", a 5-minute first step) adds its minutes instead, like ending early.
            if completed && (how == "finished" || b.minutes >= item.left) || habitReachedFloor(item, focused: focused) { setDone(item.id, true, shift: false, credit: false) }   // credited above
            else { addSpent(item.id, Int((b.lockedSeconds(at: lockedTo) / 60).rounded())) }   // resume with what's left
        }
        // The rest of today moves to fit, after a break, into the slot this session leaves (quick sessions too; paused,
        // it was to end later than first planned). What's left of a plan item ended early goes after the others.
        let freed = (start: b.todoId.flatMap { slot(of: $0)?.start } ?? Date(timeIntervalSince1970: b.started), end: Date(timeIntervalSince1970: b.endsAt(t)))
        shiftPlan(from: max(Date(), ended.addingTimeInterval(Double(nextBreakMinutes) * 60)), freed: freed, last: completed ? nil : item?.id)
        if !silent { checkDayDone(); if completed { _ = perfectDay() } }   // now that it's logged and ticked off, so this card shows them too
        let rAfter = rewards()
        guard !silent else { return }
        let xp = xpGain(rBefore, rLogged, rAfter, sig: entry["sig"] as? String)
        let hitGoal = st.todayMinutes >= goal && minutesBefore < goal   // this session made today count
        let tied = tiedHabitButton(after: item?.id)   // a habit tied to "after my first session"
        let breakButtons = (tied.map { [$0] } ?? []) + [CardButton(label: "Skip break", action: .startNext), CardButton(label: "Break \(nextBreakMinutes) min", action: .startBreak, primary: true)]
        Skin.noteLevel(rAfter.level)
        // Everything this stop earned goes on one card (a level, badges, a streak milestone), so none hides another:
        // the biggest leads, the rest are lines under it.
        let badges = rAfter.badges.filter { nb in nb.earned != nil && rBefore.badges.contains { $0.id == nb.id && $0.earned == nil } }
        breakEarned = completed || rAfter.level > rBefore.level || !badges.isEmpty   // the cards below with breakButtons
        let streak = completed && hitGoal ? milestone(st.streak) : nil
        var lines = badges.map { CardLine(text: "Badge: \($0.name)", trailing: $0.how) }
        if let s = streak { lines.append(CardLine(text: "\(st.streak)-day streak. \(s)")) }
        if rAfter.level > rBefore.level {   // the card plays the fanfare when its bar crosses into the new level
            let skin = Skin.all.last { $0.level > rBefore.level && $0.level <= rAfter.level }
            show(Card(icon: "emblem:\(rAfter.level)", tint: "green", title: "Level \(rAfter.level) · \(rAfter.title)",
                      subtitle: skin.map { "Unlocked the \($0.name) theme" } ?? "", lines: lines,
                      buttons: (skin.map { [CardButton(label: "Equip \($0.name)", action: .equipSkin($0.id))] } ?? [CardButton(label: "See rewards", action: .openStats)])
                        + breakButtons, xp: xp))
            return
        }
        if let badge = badges.first {
            play("Hero", volume: 0.5)
            show(Card(icon: badge.icon, tint: "orange", title: "Badge: \(badge.name)", subtitle: badge.how, lines: Array(lines.dropFirst()),
                      buttons: [CardButton(label: "See badges", action: .openStats)] + breakButtons, xp: xp))
            return
        }
        if let s = streak {
            play("Hero", volume: 0.55)
            show(Card(icon: "flame.fill", tint: "orange", title: "\(st.streak)-day streak", subtitle: s, buttons: breakButtons, xp: xp))
            return
        }
        if completed {
            // With theme sounds on, the theme's own (Tide's bottle, Vault's dial); else the usual.
            let themed = Skin.soundsOn ? Skin.current.sound : nil
            play(themed ?? (hitGoal ? "Hero" : "Glass"), volume: hitGoal ? 0.5 : 0.45)
            let idleNote = idleMin >= 2 ? " · \(idleMin) idle min didn't count" : ""
            let line = hitGoal ? "Today counts · \(st.streak)-day streak" : "\(fmtMinutes(st.todayMinutes)) today" + (st.todayMinutes < goal ? " · \(goal - st.todayMinutes) min to make today count" : "")
            show(Card(icon: hitGoal ? "flame.fill" : "checkmark.circle.fill", tint: hitGoal ? "orange" : "green",
                      title: hitGoal ? "Today counts. \(b.task ?? "Session") done" : (b.task ?? "Session done"),
                      subtitle: "\(focused) min focused\(idleNote) · \(line)", buttons: breakButtons, xp: xp))
        } else if focused >= 5 {
            let habit = item.map { $0.isHabit && focused >= Engine.habitFloor } ?? false
            show(Card(icon: "stop.circle.fill", tint: "white", title: habit ? "\(b.task ?? "Habit") done for today" : "Ended early",
                      subtitle: "\(focused) of \(b.minutes) min. The minutes still count · \(fmtMinutes(st.todayMinutes)) today",
                      buttons: tied.map { [$0, CardButton(label: "OK", action: .dismiss, primary: true)] } ?? [], xp: xp), close: tied != nil ? 10 : xp == nil ? 3.5 : 6)
        } else {
            show(Card(icon: "stop.circle.fill", tint: "white", title: "Ended early", subtitle: "Restarting is the skill. Try 10 minutes next.", xp: xp),
                 close: xp == nil ? 3 : 5.5)
        }
    }

    /// The XP a stop earned and where it came from: the session itself, as Rewards counted its log line (worked
    /// minutes, +10 for finishing, +25 if it made today count), then what it set off (the whole plan done, a habit
    /// ticked). Nil when it earned nothing.
    private func xpGain(_ before: Rewards, _ logged: Rewards, _ after: Rewards, sig: String?) -> XPGain? {
        guard after.xp > before.xp else { return nil }
        var parts: [String] = []
        if let s = logged.last, s.sig == sig {
            if s.worked > 0 { parts.append("\(s.worked) min on task") }
            if s.finished { parts.append("+10 finished") }
            if s.today { parts.append("+25 today counts") }
        }
        if after.planXP > logged.planXP { parts.append("+\(after.planXP - logged.planXP) plan done") }
        if after.habitXP > logged.habitXP { parts.append("+\(after.habitXP - logged.habitXP) habit") }
        return XPGain(from: before.xp, to: after.xp, parts: parts)
    }

    /// A streak milestone worth its own card (once per run of the streak), with its line.
    private func milestone(_ streak: Int) -> String? {
        let lines = [3: "Three days in a row. It's turning into a habit.", 7: "A full week. Keep it going.",
                     14: "Two weeks straight.", 30: "A month of showing up.", 50: "Fifty days.", 100: "A hundred days in a row.",
                     200: "Two hundred days.", 365: "A whole year."]
        guard let line = lines[streak], UserDefaults.standard.integer(forKey: "milestone-" + today()) != streak else { return nil }
        UserDefaults.standard.set(streak, forKey: "milestone-" + today())
        return line
    }
    /// Every session planned today is done (two or more), once a day. Signed, so a typed-in line doesn't earn the badge.
    private func perfectDay() -> Bool {
        let key = "perfect-" + today()
        guard todos.count >= 2, todos.allSatisfy(\.isDone), !UserDefaults.standard.bool(forKey: key) else { return false }
        UserDefaults.standard.set(true, forKey: key)
        var e: [String: Any] = ["type": "perfect_day", "v": Integrity.version, "ts": logTimestamp(), "day": today(), "sessions": todos.count]
        e["task"] = "perfect_day:\(today())"
        e["sig"] = Integrity.sign(e)
        appendLog(e)
        return true
    }

    private func persist() {
        noteDayTurn()
        var s = AppState.load(); s.active = block; s.save()
        syncRelaunchGuard()
    }

    /// 4am went by during the session (it ran past it, or sat paused overnight; persist runs every minute): what it
    /// counted so far stays with the day it was done on, so it's credited by when the work happened.
    private func noteDayTurn() {
        guard var b = block, b.kind == "focus" else { return }
        let d = today()
        guard let was = b.day else { block?.day = d; return }
        guard was != d else { return }
        let counted = (b.activeSeconds ?? 0) + (b.offlineSeconds ?? 0), carried = (b.carry ?? [:]).values.reduce(0, +)
        if counted > carried { b.carry = (b.carry ?? [:]).merging([was: counted - carried], uniquingKeysWith: +) }
        b.day = d
        block = b
    }

    /// lockin quit while a session runs (the Mac logging out or restarting; quitting it yourself ends the session
    /// first): noted for the recap. On relaunch the session picks back up, or ends as done if it ran out meanwhile.
    func noteQuit() {
        guard let b = block, b.kind == "focus" else { return }
        var s = AppState.load(); s.quit_at = Date().timeIntervalSince1970; s.active = b; s.save()
        appendLog(["type": "quit_during_session", "name": b.name, "task": b.task ?? ""])
    }

    // MARK: the morning screen

    func passGate(how: String, reason: String? = nil) {
        var s = AppState.load(); s.plan_shown = today(); s.save()
        var ev: [String: Any] = ["type": how == "skip" ? "gate_skipped" : "gate_passed", "how": how, "planned": todos.filter { !$0.isDone }.count]
        if let reason { ev["reason"] = String(reason.prefix(300)) }
        appendLog(ev)
    }

    // MARK: cards

    func show(_ c: Card, close: Double? = nil) {
        closeTask?.cancel()
        statsShown = false
        card = c
        if let close = close ?? c.autoClose {
            let w = DispatchWorkItem { [weak self] in Task { @MainActor in if self?.card?.id == c.id { self?.card = nil } } }
            closeTask = w
            DispatchQueue.main.asyncAfter(deadline: .now() + close, execute: w)
        }
    }

    func perform(_ a: CardAction) {
        switch a {   // an "Up next" reminder answered from its card isn't missed, even once the card's gone
        case .startTodo, .snoozeTodo, .skipTodo: if let c = card, c.buttons.contains(where: { $0.action == a }) { answered.insert(c.id) }
        default: break
        }
        card = nil
        switch a {
        case .dismiss, .backToIt: break
        case .snoozeDrift: snoozeUntil = Date().addingTimeInterval(300); driftSince = nil; lastNudge = nil; drifting = false
        case .startBreak: startBreak()
        case .startNext: if let t = nextTodo { startTodo(t) } else { Planner.shared.open() }
        case .startTen: if let t = nextTodo { startTodo(t, minutes: 10) }
        case .openPlanner: Planner.shared.open()
        case .planTomorrow: planDay = .tomorrow; Planner.shared.open(day: .tomorrow)
        case .planWeek: planWeek()
        case .planFull: setLightDay(false, day: .tomorrow)
        case .stop: stopBlock(completed: false)
        case .requestStop: requestStop()
        case .workingOffline: setOffline(true)
        case .phonePull: notePhonePull()
        case .takeBreak: takeBreak()
        case .stopForToday: if locked { perform(.confirmStop) } else { stopBlock(completed: false) }
        case .confirmStop:
            show(Card(icon: "exclamationmark.lock.fill", tint: "red", title: "End this session early?",
                      subtitle: "It counts as ended early in your stats. \(fmtTime(remaining)) left.",
                      buttons: [CardButton(label: "End it", action: .stop), CardButton(label: "Keep going", action: .dismiss, primary: true)]), close: 10)
        case .addFive: addFive()
        case .openStats: Planner.shared.open(tab: .stats)
        case .startGoal:
            let m = streakReminderText(stats())?.minutes ?? 25   // what keeps the streak (see streakReminderText)
            if let t = nextTodo { startTodo(t, minutes: m) } else { startQuick(minutes: m) }
        case .startTodo(let id): if let t = todos.first(where: { $0.id == id }) { startTodo(t) }
        case .snoozeTodo(let id):
            if let t = todos.first(where: { $0.id == id }) {
                appendLog(["type": "postponed", "task": t.task, "minutes": 10])
                promptedTodos.remove(id)
                updateTodo(id, start: hhmm(Date().addingTimeInterval(600)))
            }
        case .equipSkin(let id): Skin.equip(id)
        case .skipTodo(let id): if let t = todos.first(where: { $0.id == id }) { noteMissed(t, how: "skipped") }
        case .quitAnyway:
            stopBlock(completed: false, silent: true, how: "quit")
            quitConfirmed = true
            NSApp.terminate(nil)
        case .pause: pause()
        case .resume: resume()
        case .moreTime(let m): moreTime(m)
        case .finishSession: let early = remaining > 1; timeUp = nil; stopBlock(completed: true, how: early ? "finished" : "stopped")
        case .planListTask(let id): if let t = listTasks.first(where: { $0.id == id }) { planFromList([t], day: .today) }
        case .planListTaskTomorrow(let id): if let t = listTasks.first(where: { $0.id == id }) { planFromList([t], day: .tomorrow) }
        case .startListTask(let id): if let t = listTasks.first(where: { $0.id == id }) { startFromList(t) }
        case .lockInEvent(let id):
            if let ev = events.first(where: { $0.id == id }) {
                startSession(task: ev.title, minutes: max(5, Int(ev.end.timeIntervalSince(Date()) / 60)))
            }
        case .skipEvent(let id):
            if let ev = events.first(where: { $0.id == id }) { appendLog(["type": "event_skipped", "what": ev.title]) }
        case .neverEvent(let id):
            if let ev = events.first(where: { $0.id == id }) { ignoreEvent(ev.title) }
        }
    }

    /// The stop button: did you finish, or is it a break? Finishing ends it as done (its plan item too; the +10 is
    /// for running its planned length), a break pauses it until the break's over, and stopping for now ends it early
    /// (worked minutes still earn XP, no finish bonus; Locked mode asks once more). In Locked mode every way here is
    /// a hold (the menu, Today, the notch), so it isn't a one-click way out.
    func requestStop() {
        guard let b = block else { return }
        if b.kind == "break" { stopBlock(completed: false); return }
        let breakMin = cfg.breakAfter(max(5, Int(b.lockedSeconds(at: Date().timeIntervalSince1970) / 60)))
        show(Card(icon: "hand.raised.fill", tint: "green", title: "Stopping \(b.task ?? "this session")?",
                  subtitle: "\(fmtTime(remaining)) left. Finished it, or taking a \(breakMin)-minute break?",
                  buttons: [CardButton(label: "Stop for now", action: .stopForToday), CardButton(label: "Break \(breakMin) min", action: .takeBreak),
                            CardButton(label: "Finished", action: .finishSession, primary: true)]), close: 20)
    }

    /// Working off the Mac (paper, a book): time away counts for the rest of this session (at half XP, like any away
    /// time), and the next similar task starts that way.
    func setOffline(_ on: Bool) {
        guard block?.kind == "focus" else { return }
        block?.offline = on ? true : nil; persist()
        driftSince = nil; lastNudge = nil; drifting = false
        appendLog(["type": "offline", "task": block?.task ?? "", "on": on])
        showFlash(on ? "On paper: time away counts" : "Back on the Mac", icon: on ? "doc.text.fill" : "laptopcomputer", tint: "green")
    }

    /// A break in the middle of a session: it's paused (the clock stops, covers come down) until the break's up. Then
    /// lockin asks you back every couple of minutes, and 10 minutes after the break should have ended the session
    /// carries on by itself, covers and all. The break is saved with the session, so a restart doesn't make it endless.
    func takeBreak() {
        guard let b = block, b.kind == "focus" else { return }
        let m = cfg.breakAfter(max(5, Int(b.lockedSeconds(at: Date().timeIntervalSince1970) / 60)))
        pause()
        let ends = Date().addingTimeInterval(Double(m * 60))
        block?.breakEnds = ends.timeIntervalSince1970; persist()
        appendLog(["type": "mid_break", "task": b.task ?? "", "minutes": m])
        showFlash("Break · back at \(ends.formatted(date: .omitted, time: .shortened))", icon: "cup.and.saucer.fill", tint: "orange")
    }
    var onBreak: Bool { block?.breakEnds != nil && isPaused }

    /// The break's over: back to it (asked again every 2 minutes), and after 10 more minutes it resumes by itself.
    func breakOver() {
        guard let b = block, let endsAt = b.breakEnds, b.isPaused else { return }
        let now = Date().timeIntervalSince1970
        guard now >= endsAt else { return }
        if now >= endsAt + 600 {
            if card?.title == "Break's over" { card = nil }
            resume()
            showFlash("Break's over. Back to \(b.task ?? "it")", icon: "lock.fill", tint: "green")
            return
        }
        guard card == nil, now - lastBreakAsk >= 120 else { return }
        lastBreakAsk = now
        play("Glass", volume: 0.45)
        show(Card(icon: "cup.and.saucer.fill", tint: "orange", title: "Break's over",
                  subtitle: "Back to \(b.task ?? "it")? \(fmtTime(remaining)) left. It starts again by itself in \(max(1, Int((endsAt + 600 - now) / 60))) min.",
                  buttons: [CardButton(label: "Stop for now", action: .stopForToday), CardButton(label: "Back to it", action: .resume, primary: true)]))
    }

    /// A planned session that didn't happen: logged (it shows in Stats, the recap and tomorrow's morning screen) and
    /// marked on the plan. It stays on the plan; the day moves on around it.
    func noteMissed(_ t: Todo, how: String) {
        if Travel.isTravel() { return }   // travel day: no misses
        appendLog(["type": "missed", "task": t.task, "how": how, "planned": t.start ?? ""])
        var d = TodoDoc.load()
        d.update(t.id) { $0.missed = ($0.missed ?? 0) + 1 }
        d.save(); reloadTodos(); statsCache = nil
        showFlash(how == "skipped" ? "Skipped \(t.task). It's on the record" : "Missed \(t.task). It's on the record", icon: "xmark.circle", tint: "orange")
        noteCommitMissed(t)   // a start time you committed to: the morning screen comes back
    }
    /// A planned session's "Up next" card, a few minutes on: missed if it was left alone (still up, or closed) and the
    /// session didn't happen. Answered (Start, In 10 min, Not today), it isn't, even with the card gone.
    func missedIfUnanswered(_ c: Card, _ t: Todo) {
        guard answered.remove(c.id) == nil, card?.id == c.id || card == nil, block?.todoId != t.id,
              todos.first(where: { $0.id == t.id }).map({ !$0.isDone }) == true, block == nil else { return }
        noteMissed(t, how: "ignored")
    }

    /// lockin was asked to quit during a session (⌘Q, the Quit button, the menu): ask first. Quitting counts as
    /// breaking the session. Logging out or shutting down is never stopped.
    func askToQuit() {
        show(Card(icon: "exclamationmark.lock.fill", tint: "red", title: "Quit in the middle of \(block?.task ?? "a session")?",
                  subtitle: "It ends as broken: no XP, and it's on your record. \(fmtTime(remaining)) left.",
                  buttons: [CardButton(label: "Quit anyway", action: .quitAnyway), CardButton(label: "Keep going", action: .dismiss, primary: true)]), close: 15)
    }

    func ignoreEvent(_ title: String) {
        editConfig { raw in
            var list = raw["calendar_ignore"] as? [String] ?? []
            if !list.contains(where: { $0.caseInsensitiveCompare(title) == .orderedSame }) { list.append(title) }
            raw["calendar_ignore"] = list
        }
        reloadConfig()
    }
    /// "Ignore today": the plan goes through this event today (it's still shown), and it isn't asked about.
    func isSkipped(_ ev: CalEvent) -> Bool { skippedEvents.contains(ev.skipKey) }
    func setSkipped(_ ev: CalEvent, _ skip: Bool) {
        var d = TodoDoc.load()
        var list = d.skip_events ?? []
        list.removeAll { $0 == ev.skipKey }
        if skip { list.append(ev.skipKey) }
        d.skip_events = list.isEmpty ? nil : list
        d.save(); reloadTodos()
        // The day re-times around it, or through it: ignored, its slot is freed and the sessions behind it move up.
        let r = retimeDay(from: planAnchor, freed: skip ? (ev.start, ev.end) : nil)
        showPlanNote((skip ? "Planning through \(ev.title) today" : "\(ev.title) is back on the plan")
                     + (r.dropped > 0 ? " · " + wontFitNote(r.dropped, day: .today) : ""))
    }
    func isIgnored(_ ev: CalEvent) -> Bool { (cfg.calendar_ignore ?? []).contains { $0.caseInsensitiveCompare(ev.title) == .orderedSame } }

    func showStats() { card = nil; statsShown = true }

    func showFlash(_ text: String, icon: String, tint: String = "green", seconds: Double = 4.5) {
        guard card == nil, !statsShown else { return }
        flashTask?.cancel()
        let f = Flash(text: text, icon: icon, tint: tint)
        flash = f
        let w = DispatchWorkItem { [weak self] in Task { @MainActor in if self?.flash?.id == f.id { self?.flash = nil } } }
        flashTask = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Soft system sounds, quiet by default. One switch in Settings turns them all off.
    func play(_ name: String, volume: Float = 0.4) {
        guard cfg.sounds ?? true, let s = NSSound(named: name) else { return }
        s.volume = volume; s.play()
    }

    /// Stats for the views, worked out again only when the log changes (or, during a session, once a minute for its
    /// live minutes, or when the day turns over).
    var statsCache: (key: String, value: Stats)?
    func stats() -> Stats {
        let key = "\(LogStamp.current())|\(block?.started ?? 0)|\(block == nil ? 0 : Int(Date().timeIntervalSince1970 / 60))|\(today())|\(goal)"
        if let c = statsCache, c.key == key { return c.value }
        let s = Stats.load(goal: goal, weekGoal: cfg.stats_week_goal ?? 5, live: block)
        statsCache = (key, s)
        return s
    }
    private var finishedCache: (key: String, value: Int)?
    /// Today's minutes from finished sessions only (what "today counts" and earning free time go by).
    func finishedToday() -> Int {
        let key = "\(LogStamp.current())|\(today())|\(goal)"
        if let c = finishedCache, c.key == key { return c.value }
        let m = Stats.load(goal: goal, weekGoal: cfg.stats_week_goal ?? 5, live: nil).todayMinutes
        finishedCache = (key, m)
        return m
    }
    private var rewardsCache: (key: String, value: Rewards)?
    /// XP, level and badges: read from the log (checking every signature) only when it has changed.
    func rewards() -> Rewards {
        let key = "\(LogStamp.current())|\(goal)"
        if let c = rewardsCache, c.key == key { return c.value }
        let r = Rewards.load(goal: goal)
        rewardsCache = (key, r)
        return r
    }

    func tapIsland() {
        if card != nil { card = nil; return }
        sessionCard()
    }

    /// The session's quick card: pause or resume, +5, stop. Opened by tapping the notch island or the system
    /// Dynamic Island's Live Activity, and by the Live Activity's Stop in Locked mode.
    func sessionCard() {
        guard let b = block else { return }
        // Locked: stopping takes a hold, never one click, and there's no pause.
        let stop = isBreak || !locked ? [CardButton(label: "Stop", action: isBreak ? .stop : .requestStop)]
            : [CardButton(label: "Hold to stop", action: .requestStop, hold: true)]
        if b.isPaused {
            show(Card(icon: "pause.fill", tint: "white", title: b.task ?? "Paused", subtitle: "Paused · \(fmtTime(remaining)) left",
                      buttons: stop + [CardButton(label: "Resume", action: .resume, primary: true)]), close: 8)
            return
        }
        let controls = isBreak || locked ? stop : stop + [CardButton(label: "Pause", action: .pause)]
        show(Card(icon: isBreak ? "cup.and.saucer.fill" : "lock.fill", tint: isBreak ? "orange" : (drifting ? "red" : "green"),
                  title: isBreak ? "Break" : (b.task ?? "Locked in"), subtitle: "\(fmtTime(remaining)) left" + (isBreak ? "" : " · \((b.apps ?? []).prefix(3).joined(separator: ", "))"),
                  buttons: controls + [CardButton(label: "+5 min", action: .addFive), CardButton(label: "Keep going", action: .dismiss, primary: true)]), close: 6)
    }

    // MARK: loop

    private func tick() {
        now = Date()
        if block != nil || blocked != nil || card?.countdown != nil { Clock.shared.now = now }   // nothing to count down: no redraw
        // Minutes still move on screen: today's total during a session, the morning screen's upcoming events and
        // "reminds you at", which go by Date(). One redraw on each new minute instead of one every second.
        let minute = Int(now.timeIntervalSince1970 / 60)
        if minute != shownMinute { shownMinute = minute; objectWillChange.send() }
        if isPaused, let t = timeUp {   // paused while "Time's up" was asking: it waits for the resume
            if card?.id == t.card { card = nil }
            timeUp = nil
        }
        if let c = card, let at = c.countdown, now >= at, let action = c.onTimeout { perform(action); return }
        if let b = block, !b.isPaused, now.timeIntervalSince1970 >= b.ends {
            guard b.kind == "focus" else { stopBlock(completed: false); return }
            // Time's up: ask whether it's finished before ending it. Unanswered for a minute, it's done. If something
            // else closed the card in the meantime (the window, the notch, another card), it comes back to ask.
            if timeUp?.ends != b.ends { askTimeUp(b) }
            else if let t = timeUp, now >= t.deadline { stopBlock(completed: true) }
            else if card == nil, let t = timeUp { askTimeUp(b, until: t.deadline) }
            return
        }
        checkIns()
        if block?.breakEnds != nil { breakOver() }
    }

    /// "Time's up. Not finished?": add 5, 10 or 30 minutes to the same session, or call it done. Unanswered for a
    /// minute, it's done.
    private func askTimeUp(_ b: ActiveBlock, until deadline: Date? = nil) {
        if deadline == nil { play("Glass", volume: 0.4) }
        let deadline = deadline ?? Date().addingTimeInterval(60)
        let c = Card(icon: "hourglass", tint: "green", title: b.task ?? "Time's up", subtitle: "Time's up. Not finished? Add a few minutes",
                     buttons: [CardButton(label: "+5", action: .moreTime(5)), CardButton(label: "+10", action: .moreTime(10)),
                               CardButton(label: "+30 min", action: .moreTime(30)), CardButton(label: "Done", action: .finishSession, primary: true)],
                     countdown: deadline, onTimeout: .finishSession)
        timeUp = (b.ends, c.id, deadline)
        card = nil; show(c)
    }

    /// More time on the running session, counted from now (paused: from the pause, so it's added to what was left); it
    /// asks again when that runs out. A "Time's up" card still up goes, or its countdown would end the session anyway.
    func moreTime(_ minutes: Int) {
        guard var b = block else { return }
        let t = b.pausedAt ?? Date().timeIntervalSince1970
        b.ends = max(b.ends, t) + Double(minutes * 60); b.minutes += minutes
        if let up = timeUp, card?.id == up.card { card = nil }
        block = b; timeUp = nil; persist()
        if b.kind == "focus" { appendLog(["type": "more_time", "task": b.task ?? "", "minutes": minutes]) }
        showFlash("+\(minutes) min · \(fmtTime(remaining)) left", icon: "plus.circle.fill")
    }

    /// Halfway and last-minute check-ins: a line drops out of the notch for a few seconds. Silent on purpose.
    private func checkIns() {
        if practiceCheckIn() { return }   // a task rule's own check-ins (see Practice)
        guard cfg.check_ins ?? true, let b = block, b.kind == "focus", !b.isPaused, b.minutes >= 15, card == nil else { return }
        if progress >= 0.5, checkedIn.half != b.started {
            checkedIn.half = b.started
            let focused = b.tracked ? b.countedMinutes : max(0, Int((now.timeIntervalSince1970 - b.started - b.offSeconds) / 60))
            showFlash(drifting ? "Halfway. Come back to \(b.task ?? "it")" : "Halfway · \(focused) min focused so far",
                      icon: "circle.lefthalf.filled", tint: drifting ? "red" : "green")
        } else if remaining <= 60, checkedIn.last != b.started {
            checkedIn.last = b.started
            showFlash("Last minute. Finish the sentence you're on", icon: "hourglass", tint: "orange")
        }
    }

    func check() {
        guard !checking, !gateShown else { if gateShown { blocked = nil }; return }
        if let b = block, b.kind == "focus", !b.isPaused, let p = preset {   // paused: no covers, no drift
            checking = true
            DispatchQueue.global(qos: .userInitiated).async {
                let ctx = Detect.context()
                let idle = Detect.idleSeconds()
                let realIdle = Detect.secondsSinceRealInput()
                let frame = Detect.windowFrame(of: ctx.app)
                Task { @MainActor in self.evaluate(ctx, idle: idle, realIdle: realIdle, frame: frame, preset: p); self.checking = false }
            }
        } else if (block == nil || (isPaused && !onBreak)), earning {
            checking = true
            DispatchQueue.global(qos: .userInitiated).async {
                let ctx = Detect.context(terminals: false)
                let frame = Detect.windowFrame(of: ctx.app)
                Task { @MainActor in self.evaluateFree(ctx, frame: frame); self.checking = false }
            }
        } else if blocked != nil { blocked = nil }
    }

    private func classify(_ c: FrontContext, _ p: Preset) -> (String, String?) {
        if anyIn(c.app, cfg.distractions.apps) != nil, anyIn(c.app, p.apps) == nil { return ("off", c.app) }
        if Detect.browsers[c.app] != nil {
            if anyIn(c.url + " " + c.title, p.sites) != nil { return ("on", nil) }   // the rule's own sites first
            if let hit = anyIn(c.url + " " + c.title, cfg.distractions.sites) { return ("off", hit) }
            return ("neutral", nil)
        }
        if let proj = c.project {
            if p.any_claude == true || anyIn(proj, p.projects) != nil { return ("on", nil) }
            return ("off", "Claude session in \((proj as NSString).lastPathComponent)")
        }
        if Detect.terminals.contains(c.app) {
            return p.terminal_ok ?? true ? ("on", nil) : ("off", "\(c.app) isn't part of this session")
        }
        if anyIn(c.app, p.apps) != nil || anyIn(c.app, cfg.always_ok_apps) != nil { return ("on", nil) }
        return ("neutral", nil)
    }

    private func evaluate(_ c: FrontContext, idle: Double, realIdle: Double, frame: NSRect?, preset p: Preset) {
        guard var b = block, b.kind == "focus" else { return }
        let dt = min(10, Date().timeIntervalSince(lastEval ?? Date().addingTimeInterval(-2)))
        lastEval = Date()
        // A site the rule explicitly allows wins over the cover (e.g. a NeetCode video on YouTube during LeetCode).
        let allowed = anyIn(c.url + " " + c.title, p.sites) != nil
        var (state, what) = classify(c, p)
        let appSnoozed = (snoozedSites["app:" + c.app] ?? .distantPast) >= Date()
        if Detect.browsers[c.app] != nil, !allowed, let site = anyIn(c.url, cfg.block_sites), (snoozedSites[site] ?? .distantPast) < Date() {
            cover(Blocked(site: site, app: c.app, frame: frame, kind: .site))
        } else if isDistractingApp(c.app, p), !appSnoozed {
            cover(Blocked(site: "", app: c.app, frame: frame, kind: .app))
        } else if strictViolation(c, p, state), !appSnoozed {
            cover(Blocked(site: "", app: c.app, frame: frame, kind: .strict))
            if state != "off" { state = "off"; what = "\(c.app) isn't part of this session" }
        } else if blocked != nil { blocked = nil }

        if state == "on", anyIn(c.app, cfg.always_ok_apps) == nil { lastOnTask = (c.app, c.url) }
        // Work happens in allowed browsers too (docs, LeetCode): any page there that isn't a distraction is work.
        let worky = state == "on" || (state == "neutral" && anyIn(c.app, p.apps) != nil)
        // A blank or internal browser page (new tab, settings) isn't where the work was.
        let realPage = Detect.browsers[c.app] == nil || (c.url.contains(".") && !c.url.hasPrefix("about:") && !c.url.contains("://newtab") && !c.url.hasPrefix("chrome:"))
        if worky, realPage, blocked == nil, !neverCover(c.app) || anyIn(c.app, p.apps) != nil, c.app != selfAppName, !Detect.systemApps.contains(c.app) {
            recentWork.removeAll { $0.app == c.app && $0.url == c.url }
            recentWork.insert((c.app, c.url), at: 0)
            if recentWork.count > 6 { recentWork.removeLast() }
        }
        if p.offline_ok == true {
            if idle > (cfg.away_seconds ?? 45), state == "off" { state = "on" }
        } else if idle > (cfg.mac_away_seconds ?? 180) {
            state = "off"; what = "Away from your Mac for \(Int(idle / 60)) min"
        } else if idle > (cfg.away_seconds ?? 45), state == "off" { state = "neutral" }

        // What this moment earns: on task with real input lately counts; away on an offline-ok task counts; just
        // being here (or a mouse jiggler) doesn't.
        if state != "off" {
            if realIdle < Engine.activeWindow {
                b.activeSeconds = (b.activeSeconds ?? 0) + dt
                if !c.app.isEmpty, c.app != selfAppName { b.used = b.used ?? [:]; b.used![c.app, default: 0] += dt }   // learned from next time
            }
            else if p.offline_ok == true { b.offlineSeconds = (b.offlineSeconds ?? 0) + dt }
            else { b.idleSeconds = (b.idleSeconds ?? 0) + dt }
            block = b
        }
        guard state == "off", Date() >= snoozeUntil else {
            if state != "off" { driftSince = nil; lastNudge = nil; drifting = false }
            return
        }
        b.offSeconds += dt; block = b
        if driftSince == nil { driftSince = Date() }
        let away = what?.hasPrefix("Away") ?? false
        let offFor = Date().timeIntervalSince(driftSince!)
        drifting = offFor >= (away ? 0 : (cfg.drift_seconds ?? 30))
        let due = lastNudge == nil ? drifting : Date().timeIntervalSince(lastNudge!) >= (cfg.renudge_seconds ?? 120)
        if due, blocked == nil {
            if lastNudge == nil { appendLog(["type": "drift", "name": b.name, "what": what ?? ""]); play("Bottle", volume: 0.3) }
            lastNudge = Date()
            if away {   // likely reading or writing on paper: one tap makes away time count
                show(Card(icon: "moon.zzz.fill", tint: "red", title: what ?? "Away",
                          subtitle: "\(fmtTime(remaining)) left in \(b.task ?? "this session"). Working on paper or a book?",
                          buttons: [CardButton(label: "Phone", action: .phonePull), CardButton(label: "I'm on paper", action: .workingOffline, primary: true), CardButton(label: "Back to it", action: .backToIt)]), close: 30)
            } else {
                show(Card(icon: "eye.fill", tint: "red", title: what ?? "Off task",
                          subtitle: "\(fmtTime(remaining)) left in \(b.task ?? "this session")",
                          buttons: [CardButton(label: "5 more min", action: .snoozeDrift), CardButton(label: "Back to it", action: .backToIt, primary: true)]), close: 8)
            }
        }
    }

    /// Outside sessions, before today counts: distracting sites and apps get the cover.
    private func evaluateFree(_ c: FrontContext, frame: NSRect?) {
        guard block == nil, earning else { if blocked != nil { blocked = nil }; return }
        if Detect.browsers[c.app] != nil, let site = anyIn(c.url, cfg.block_sites), (snoozedSites[site] ?? .distantPast) < Date() {
            cover(Blocked(site: site, app: c.app, frame: frame, kind: .earn))
        } else if !neverCover(c.app), anyIn(c.app, cfg.distractions.apps) != nil, (snoozedSites["app:" + c.app] ?? .distantPast) < Date() {
            cover(Blocked(site: "", app: c.app, frame: frame, kind: .earn))
        } else if blocked != nil { blocked = nil }
    }

    /// Shows the cover, or moves it along with its window. A new cover is logged (the recap counts it) and plays a
    /// soft sound, at most every 30 seconds. In Locked mode a covered app gets hidden a moment later.
    private func cover(_ new: Blocked) {
        let fresh = blocked?.app != new.app || blocked?.site != new.site || blocked?.kind != new.kind
        if fresh {
            appendLog(["type": "blocked", "name": block?.name ?? "free time", "what": new.site.isEmpty ? new.app : new.site])
            coverShownAt = Date()
            if cfg.sounds ?? true, cfg.cover_sound ?? true, Date().timeIntervalSince(lastCoverSound) > 30, let s = NSSound(named: "Funk") {
                lastCoverSound = Date(); s.volume = 0.5; s.play()
            }
        }
        blocked = new
        if fresh, locked, new.site.isEmpty, new.kind != .site {
            let app = new.app
            // Long enough to read the cover (it counts down), so the app vanishing doesn't look like a glitch.
            DispatchQueue.main.asyncAfter(deadline: .now() + Engine.lockedHideDelay) { [weak self] in
                guard let self, self.blocked?.app == app, self.blocked?.site.isEmpty == true else { return }
                self.hideBlockedApp()
            }
        }
    }

    /// Apps that can never be covered: lockin itself, macOS's own UI, and the always-fine list.
    private func neverCover(_ app: String) -> Bool {
        app.isEmpty || app == selfAppName || Detect.systemApps.contains(app) || anyIn(app, cfg.always_ok_apps) != nil
    }

    /// An app on the distracting list that this session doesn't explicitly allow.
    private func isDistractingApp(_ app: String, _ p: Preset) -> Bool {
        !neverCover(app) && anyIn(app, cfg.distractions.apps) != nil && anyIn(app, p.apps) == nil
    }

    /// Is the front app outside the session's apps? A browser you allowed is fine on any page that isn't a
    /// distraction; lockin's own windows, system UI and always-fine apps never count.
    private func strictViolation(_ c: FrontContext, _ p: Preset, _ state: String) -> Bool {
        guard state != "on", !neverCover(c.app) else { return false }
        if Detect.browsers[c.app] != nil, state == "neutral", anyIn(c.app, p.apps) != nil { return false }
        return true
    }

    // MARK: cover actions

    /// "Give me 5 min": after the wait, while passes last. Logged either way.
    func takePass() {
        guard let b = blocked, passesLeft > 0, snoozeWaitLeft == 0 else { return }
        let key = b.site.isEmpty ? "app:" + b.app : b.site
        snoozedSites[key] = Date().addingTimeInterval(300)
        appendLog(["type": "pass", "what": b.site.isEmpty ? b.app : b.site, "during": b.kind == .earn ? "free time" : (block?.name ?? "")])
        if b.kind == .earn { UserDefaults.standard.set(freePassesUsed + 1, forKey: freePassesKey) }
        else if var a = block { a.snoozes = (a.snoozes ?? 0) + 1; block = a; persist() }
        blocked = nil
    }
    /// A work app you need that wasn't part of the session: added for the rest of it (and remembered for the task).
    func addBlockedAppToSession() {
        guard canAddBlockedApp, snoozeWaitLeft == 0, let b = blocked, var a = block else { return }
        let apps = (a.apps ?? []) + [b.app]
        a.apps = apps; block = a; persist()
        appendLog(["type": "app_added", "app": b.app, "task": a.task ?? ""])
        if let id = a.todoId { updateTodo(id, apps: apps) }
        blocked = nil
    }
    /// Hides the covered app (it keeps running) and goes back to the last on-task app.
    func hideBlockedApp() {
        guard let app = blocked?.app else { return }
        Detect.hide(app)
        backToWork()
    }
    /// ⌘Q on the cover: quits the covered app. Over a site the browser may be one you need, so the tab closes instead.
    func quitBlocked() {
        guard let b = blocked else { return }
        if !b.site.isEmpty, Detect.browsers[b.app] != nil { closeBlockedTab(); return }
        guard !neverCover(b.app), let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == b.app }) else { return }
        appendLog(["type": "quit_blocked", "app": b.app, "during": block?.name ?? "free time"])
        app.terminate()
        backToWork()
    }
    /// ⌘W on the cover: closes the covered tab, or hides the covered app.
    func closeOrHideBlocked() {
        guard let b = blocked else { return }
        if !b.site.isEmpty, Detect.browsers[b.app] != nil { closeBlockedTab() } else { hideBlockedApp() }
    }
    func closeBlockedTab() {
        guard let app = blocked?.app else { return }
        Detect.osa(Detect.browsers[app] == "safari" ? "tell application \"Safari\" to close current tab of front window"
                                                   : "tell application \"\(Detect.escape(app))\" to close active tab of front window")
        blocked = nil
    }
    /// "Back to work": takes you to where you were working, not just away from the distraction.
    /// 1. The last work page or app this session that's still open (a browser tab is found in any window).
    /// 2. A task rule's site, if one's open.
    /// 3. In the same browser: its first tab that isn't a distraction, else a new tab.
    /// 4. One of the session's apps (opened if it isn't running).
    /// A covered app is hidden on the way (it isn't part of this). Covers wait a moment while the switch happens.
    func backToWork() {
        let covered = blocked
        let app = covered?.app ?? Detect.frontApp()
        let isBrowser = Detect.browsers[app] != nil
        // The cover stays up until you're really somewhere else: the next check clears it once the front app or tab
        // changes. (Taking it down first let the distraction through whenever the switch didn't happen.)
        let work = recentWork, sites = preset?.sites ?? [], apps = preset?.apps ?? cfg.lockin_apps ?? []
        let avoid = cfg.block_sites + cfg.distractions.sites
        if let c = covered, c.site.isEmpty, !isBrowser, !neverCover(c.app) { Detect.hide(c.app) }   // not part of this: out of the way
        appendLog(["type": "back_to_work", "from": covered.map { $0.site.isEmpty ? $0.app : $0.site } ?? app])
        DispatchQueue.global(qos: .userInitiated).async {
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.localizedName))
            // 1. Where you were working: that exact tab if it's still open, else that app.
            for w in work where running.contains(w.app) {
                if Detect.browsers[w.app] != nil, !w.url.isEmpty {
                    if Detect.selectTab(w.app, url: w.url) { return }
                } else if w.app != app, Detect.focus(w.app) { return }
            }
            if isBrowser {
                // 2. The task rule's own sites, if one's open.
                for site in sites where Detect.selectTabContaining(app, site) { return }
                // 3. Any tab in this browser that isn't a distraction, else a fresh one.
                if Detect.selectSafeTab(app, avoiding: avoid) { return }
                Detect.openTab(app, url: nil)
                return
            }
            // 4. One of the session's apps.
            if let next = apps.first(where: { $0 != app && running.contains($0) }) ?? apps.first(where: { $0 != app }) { Detect.focus(next) }
        }
        // Look again right after the switch, so the cover comes down as soon as you're back (not on the next check).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.check() }
    }

    // MARK: to-dos

    /// Ticking off one of today's sessions moves the ones queued behind it up (`shift`).
    func setDone(_ id: String, _ done: Bool, shift: Bool = true, credit: Bool = true) {
        let freed = done ? slot(of: id) : nil
        var d = TodoDoc.load()
        d.update(id) { $0.done = done }
        d.save()
        let item = d.week.first { $0.todo.id == id }?.todo
        if let item, item.isHabit { Habits.log(item, done: done); habitHistory = Habits.history() }
        // Its to-do list task: ticked off by hand, its minutes count as worked, so the week planner doesn't plan them
        // again (the running one's count when its timer stops); the task is finished once nothing's left of it, and
        // taking the session back takes back exactly what it added (see TaskList.tick).
        if let item { tickList(item, done: done, minutes: credit && block?.todoId != id ? item.left : 0) }
        reloadTodos()
        if shift, let freed, block?.todoId != id { shiftPlan(from: planAnchor, freed: freed) }
        if done { checkDayDone() }
    }
    func addSpent(_ id: String, _ minutes: Int) {
        guard minutes > 0 else { return }
        var d = TodoDoc.load()
        if let i = d.items.firstIndex(where: { $0.id == id }) { d.items[i].spent = (d.items[i].spent ?? 0) + minutes }
        d.save(); reloadTodos()
    }

    /// Sends what you typed to the AI planner. On Apple Intelligence it's edits, applied here (see PlanOps); otherwise
    /// the helper rewrites the day's plan, and new tasks get their apps here. Later days, and any day with the AI off,
    /// go to the plan box's own reading (see applyTyped).
    func sendToPlanner(_ text: String, day: PlanDay = .today) {
        if logSolved(text) != nil { return }   // "solved 696": its redos go on the to-do list (see Practice)
        if day.isLater || !cfg.aiOn { applyTyped(text, day: day); return }
        guard !planning else { return }
        let t = splitHabits(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        planning = true; planError = nil
        chat.append(ChatMsg(role: "user", text: t))
        _ = TodoDoc.load()     // roll the day over before the helper reads the file
        let cfg = self.cfg
        if cfg.ai?.provider == "apple" { planWithApple(t, day: day); return }   // edits, applied here (see PlanOps)
        DispatchQueue.global(qos: .userInitiated).async {
            let out = runCoach(["todos", day.rawValue], input: t)
            Task { @MainActor in self.finishPlanning(out, day: day, cfg: cfg) }
        }
    }

    /// Apple Intelligence: what the plan box reads itself applies straight away; anything else goes to the on-device
    /// model, which answers with edits (see PlanOps). lockin applies them and does the timing.
    func planWithApple(_ text: String, day: PlanDay) {
        let items = list(day), open = openListTasks(day), clock = planClock(day)
        let keep = day == .today ? block?.todoId : nil
        let (_, _, end) = bounds(day)
        let events = (day == .today ? self.events.filter { !isSkipped($0) } : day == .tomorrow ? tomorrowEvents : []).filter { !$0.allDay }
        let chat = self.chat
        Task {
            var ops: [PlanOp], reply = ""
            if let d = PlanOps.direct(text, items: items, clock: clock, current: keep, today: day == .today) { ops = d }
            else {
                do {
                    let prompt = PlanOps.prompt(text, items: items, list: open, events: events, day: day, now: Date(), dayEnd: end, chat: chat)
                    let r = PlanOps.parse(try await AppleAI.edits(prompt: prompt))
                    ops = PlanOps.repair(r.ops, text: text, items: items, clock: clock); reply = r.reply
                    // Nothing it answered changes the plan: say why, the way the plan box does without AI ("Nothing on the
                    // plan is called “chapter 4”").
                    if !PlanOps.apply(ops, to: items, list: open, text: text, clock: clock, keep: keep).changed {
                        ops += (PlanOps.direct(text, items: items, clock: clock, lenient: true, current: keep, today: day == .today) ?? []).filter { $0.action == "note" }
                    }
                } catch {
                    self.planning = false; self.planError = error.localizedDescription; return
                }
            }
            self.applyEdits(ops, text: text, reply: reply, day: day, list: open)
        }
    }

    /// Applies plan edits (see PlanOps.apply), then times the day again the way it's always timed (TodoDoc.retimed): a
    /// time you gave stays, new sessions without one go in the soonest gap that fits, a new order runs the open
    /// sessions one after another from the first of them, "free at 8" starts what's left then, and a session that's
    /// done, gone or shorter lets the ones queued behind it move up. The plan note says what changed and what didn't fit.
    func applyEdits(_ ops: [PlanOp], text: String, reply: String, day: PlanDay, list: [ListTask], chat: Bool = true) {
        let before = self.list(day)
        let clock = planClock(day), date = day.date()
        let keep = day == .today ? block?.todoId : nil
        let o = PlanOps.apply(ops, to: before, list: list, text: text, clock: clock, keep: keep)
        var items = o.items
        let history = TaskMatch.history()
        for i in items.indices where items[i].apps == nil && !before.contains(where: { $0.id == items[i].id }) {   // new: apps from its words
            let m = TaskMatch.apps(for: items[i].task, cfg: cfg, history: history)
            items[i].apps = m.apps; items[i].block = m.rule ?? ""
        }
        // Today between midnight and 4am the clock and the plan day disagree: nothing's re-timed then (see retimeDay).
        let live = day != .today || Calendar.current.isDate(Stats.day(of: Date()), inSameDayAs: Date())
        var unplaced = 0
        if o.retime && !day.isLater && live {
            let (now, busy, end) = bounds(day)
            let anchor = day == .today ? planAnchor : (parsePlanTime(PlanClock.hhmm(clock.start), day: date) ?? date)
            (items, unplaced) = PlanOps.timed(o, anchor: anchor, now: now, busy: busy, end: end, keep: keep, day: date, breakAfter: cfg.breakAfter,
                                              prime: day == .today ? primeSlot(now: now) : nil)
        } else if day.isLater {
            for i in items.indices { items[i].start = "" }
        } else {
            for i in items.indices where o.placeholders.contains(items[i].id) && items[i].start == "00:00" { items[i].start = "" }
        }
        // Sessions that had a time and lost it: no room left before the finish (see TodoDoc.noRoom).
        let dropped = items.filter { t in !t.isDone && !o.placeholders.contains(t.id) && (t.start ?? "").isEmpty
                                           && !(before.first { $0.id == t.id }?.start ?? "").isEmpty }.count
        var d = TodoDoc.load()
        d.edit(day) { $0 = items }
        if !o.toTomorrow.isEmpty { d.edit(PlanDay(day.offset + 1)) { $0 += o.toTomorrow } }
        let wont = day.isLater ? 0 : unplaced + dropped
        let note = (o.notes + (wont > 0 ? [wontFitNote(wont, day: day)] : [])).joined(separator: " · ")
        let said = o.changed && !reply.isEmpty ? reply : !note.isEmpty ? note : PlanOps.isQuestion(text) ? nextUpLine : "Nothing to change"
        if chat && day == .today { d.chat = Array(((d.chat ?? []) + [ChatMsg(role: "user", text: String(text.prefix(500))), ChatMsg(role: "planner", text: said)]).suffix(12)) }
        d.save(); reloadTodos()
        planning = false; planError = nil
        showPlanNote(note.isEmpty ? said : note)
        // Ticked off or taken back: its to-do list task and habit streak hear about it (the times are already done).
        for t in items { if let b = before.first(where: { $0.id == t.id }), b.isDone != t.isDone { setDone(t.id, t.isDone, shift: false) } }
        if !o.fromList.isEmpty { planFromList(o.fromList, day: day) }
        else if o.prioritize { arrangeDay(day, reorder: true) }
        else if o.changed && level(day) != nil { arrangeDay(day, reorder: false) }   // fit to the day's energy, times kept
        if !o.fromListTomorrow.isEmpty { planFromList(o.fromListTomorrow, day: PlanDay(day.offset + 1)) }
        if day == .today { checkDayDone() }
    }

    /// "Next up: Stats practice at 2:00 PM", for a question about what to do.
    var nextUpLine: String {
        guard let n = todos.first(where: { !$0.isDone && !$0.isHabit }) else { return "Nothing's left on today's plan." }
        return "Next up: \(n.task)" + (clockLabel(n.start).isEmpty ? "" : " at \(clockLabel(n.start))") + "."
    }

    /// After the AI planner answers: new tasks get their apps, then the plan reloads (or the error shows).
    private func finishPlanning(_ out: String, day: PlanDay, cfg: Config) {
        DispatchQueue.global(qos: .userInitiated).async {
            let history = TaskMatch.history()
            var d = TodoDoc.load()
            var changed = false
            d.edit(day) { list in
                for i in list.indices where list[i].apps == nil {
                    let m = TaskMatch.apps(for: list[i].task, cfg: cfg, history: history)
                    list[i].apps = m.apps; list[i].block = m.rule ?? ""; changed = true
                }
            }
            if changed { d.save() }
            Task { @MainActor in
                self.planning = false
                let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any]
                if let err = obj?["error"] as? String { self.planError = err } else if obj == nil { self.planError = "no answer from the AI" }
                self.reloadTodos()
                if self.planError == nil { self.arrangeDay(day, reorder: false); if day == .today { self.checkDayDone() } }   // the AI's sessions cut to the day's level
            }
        }
    }

    // MARK: morning plan, reminders, recap

    func planLines() -> [CardLine] {
        let text = runCoach(["plan"])
        var lines: [CardLine] = []
        for raw in text.split(separator: "\n").map({ String($0).trimmingCharacters(in: .whitespaces) }) where !raw.isEmpty && raw != "Today's plan" {
            if raw.hasPrefix("• ") {
                var t = String(raw.dropFirst(2)), trailing = "", deadline = false, time = "", calendar = false
                if let r = t.range(of: #"^\d{1,2}:\d{2} [AP]M · "#, options: .regularExpression) {
                    time = String(t[r].dropLast(3)); t.removeSubrange(r)
                }
                if let r = t.range(of: #"\s*\((\d+) min\)$"#, options: .regularExpression) {
                    trailing = String(t[r]).trimmingCharacters(in: CharacterSet(charactersIn: " ()")); t.removeSubrange(r)
                } else if let r = t.range(of: #"\s*\(until [^)]+\)$"#, options: .regularExpression) {   // calendar event
                    trailing = String(t[r]).trimmingCharacters(in: CharacterSet(charactersIn: " ()")); t.removeSubrange(r); calendar = true
                }
                if let r = t.range(of: " due ") {
                    deadline = true; trailing = String(t[r.upperBound...]).replacingOccurrences(of: "in ", with: "")
                    t = String(t[..<r.lowerBound]).replacingOccurrences(of: ":", with: "")
                }
                lines.append(CardLine(text: t, trailing: trailing, deadline: deadline, time: time, calendar: calendar))
            } else { lines.append(CardLine(text: raw, bullet: false)) }
        }
        return lines
    }

    func showPlan(morning: Bool = false) {
        let h = Calendar.current.component(.hour, from: Date())
        let title = morning ? "Good morning" : (h < 12 ? "Today" : h < 18 ? "Rest of today" : "Tonight")
        let n = nextTodo
        show(Card(icon: morning || h < 18 ? "sun.max.fill" : "moon.fill", tint: "orange", title: title, lines: planLines(),
                  buttons: [CardButton(label: n == nil ? "Later" : "Open plan", action: n == nil ? .dismiss : .openPlanner),
                            n.map { CardButton(label: "Lock in: \($0.task.prefix(24))\($0.task.count > 24 ? "…" : "")", action: .startNext, primary: true) }
                              ?? CardButton(label: "Plan", action: .openPlanner, primary: true)], autoClose: 30))
    }

    func showRecap() {
        let text = runCoach(["recap"]).replacingOccurrences(of: "Recap: ", with: "")
        var lines = text.split(separator: "\n").map { CardLine(text: String($0), bullet: false) }
        let st = stats()
        lines.append(CardLine(text: "This week: \(fmtMinutes(st.weekMinutes)) over \(st.weekDaysCounted) of \(st.weekGoal) days · streak \(st.streak)", bullet: false))
        let planned = !tomorrow.isEmpty
        let light = lightRecap(st)   // "Big day. Tomorrow is planned light." and its "Plan it full"
        if let l = light { lines.append(l.line) }
        show(Card(icon: "chart.bar.fill", tint: "blue", title: "Today", subtitle: "\(fmtMinutes(st.todayMinutes)) focused",
                  lines: lines, buttons: [CardButton(label: "Stats", action: .openStats)] + (light.map { [$0.button] } ?? []) + [
                                          planned ? CardButton(label: "Nice", action: .dismiss, primary: true)
                                                  : CardButton(label: "Plan tomorrow", action: .planTomorrow, primary: true)]))
    }

    private func minute() {
        if today() != lastDay {          // 4am: a fresh day; leftovers to the to-do list, tomorrow's plan becomes today's
            lastDay = today(); reloadTodos(); askedEvents = []; promptedTodos = []; refreshEvents()
            planWeekIfDue(); habitHistory = Habits.history()
            archiveStaleParked()
            applyLightDayIfDue()   // after a big day (or with Light day on): today trimmed to your usual day, once
        }
        minuteCount += 1
        if minuteCount % 10 == 0 { refreshEvents() }
        if block?.kind == "focus" { persist() }
        todayMinutes = finishedToday()
        catchUp(); morningCheck(); checkStartCommit(); duePlanned(); dueEvents(); dueNudge(); idleNudge(); breakDownNext()
        updateUpNext()
        let f = DateFormatter(); f.dateFormat = "HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
        if f.string(from: Date()) == (cfg.recap_at ?? "21:00") { showRecap() }
        if let at = cfg.streak_reminder, !at.isEmpty, f.string(from: Date()) >= at { streakReminder() }
    }

    /// A planned start went by without its session (away, asleep, auto-start off, another session ran long): the rest of
    /// today slides to fit. Repeats and calendar sessions keep their time. If that pushes sessions past your finish
    /// time, it says how many.
    func catchUp() {
        let now = Date()
        let missed = todos.contains { t in
            guard !t.isDone, t.source == nil, t.id != block?.todoId, let s = parsePlanTime(t.start ?? "") else { return false }
            return now.timeIntervalSince(s) >= 120
        }
        guard missed else { return }
        let r = retimeDay(from: planAnchor)
        if r.dropped > 0 {
            showPlanNote(wontFitNote(r.dropped, day: .today))
            showFlash("Plan moved · \(r.dropped) won't fit before \(finishLabel(.today))", icon: "clock.badge.exclamationmark", tint: "orange")
        } else if r.moved > 0, let next = todos.first(where: { t in !t.isDone && t.id != block?.todoId && (parsePlanTime(t.start ?? "").map { $0 >= now } ?? false) }) {
            showFlash("Plan moved · \(next.task) at \(clockLabel(next.start))", icon: "clock.arrow.circlepath", tint: "blue")
        }
    }

    /// A planned session's time came: a reminder in the notch. It never starts by itself; you start it ("In 10 min"
    /// moves it). Left alone, it goes away after a few minutes and the plan slides on (see catchUp).
    private func duePlanned() {
        guard cfg.auto_start ?? true, block == nil, card == nil, !gateShown, !SetupWindow.needed else { return }
        let t0 = Date()
        guard let t = todos.first(where: { t in
            guard !t.isDone, let s = parsePlanTime(t.start ?? ""), !promptedTodos.contains(t.id) else { return false }
            let d = t0.timeIntervalSince(s)
            return d >= 0 && d < 120
        }) else { return }
        promptedTodos.insert(t.id)   // once: the plan sliding it later doesn't ask again (In 10 min does)
        play("Purr", volume: 0.35)
        let step = firstStep(for: t).map { "First step: \($0) · " } ?? "Up next · "   // only steps made ahead of time
        let c = Card(icon: "lock.fill", tint: "green", title: t.task, subtitle: step + "\(t.left) min. Start it, push it 10 minutes, or say no: ignoring it counts as missed",
                     buttons: [CardButton(label: "Not today", action: .skipTodo(t.id)), CardButton(label: "In 10 min", action: .snoozeTodo(t.id)),
                               CardButton(label: "Start", action: .startTodo(t.id), primary: true)])
        show(c, close: 300)
        // Left unanswered: it's missed, and that's on the record (the recap, Stats, tomorrow's morning screen).
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in self?.missedIfUnanswered(c, t) }
    }

    /// A calendar event is starting: ask (never jump in). "Never for this" is remembered by title.
    private func dueEvents() {
        guard (cfg.calendar_mode ?? "ask") != "off", card == nil, !gateShown else { return }
        let t0 = Date()
        guard let ev = events.first(where: { e in
            !e.allDay && !askedEvents.contains(e.id) && !isIgnored(e) && !isSkipped(e) && (!e.recurring || cfg.ask_recurring_events == true) && t0 >= e.start && t0.timeIntervalSince(e.start) < 180 && e.end > t0
        }) else { return }
        askedEvents.insert(ev.id)
        if todos.contains(where: { !$0.isDone && $0.start == ev.startHHMM }) { return }   // a planned session covers it
        if block != nil { showFlash("\(ev.title) is starting (calendar)", icon: "calendar", tint: "blue"); return }
        play("Purr", volume: 0.3)
        let left = max(5, Int(ev.end.timeIntervalSince(t0) / 60))
        show(Card(icon: "calendar", tint: "blue", title: ev.title,
                  subtitle: "On your calendar until \(ev.end.formatted(date: .omitted, time: .shortened)). Lock in for it?",
                  buttons: [CardButton(label: "Never for this", action: .neverEvent(ev.id)), CardButton(label: "Skip", action: .skipEvent(ev.id)),
                            CardButton(label: "Lock in · \(left) min", action: .lockInEvent(ev.id), primary: true)]), close: 90)
    }

    /// Once an evening, if today hasn't counted yet: one card, then silence until tomorrow.
    private func streakReminder() {
        let key = "streakReminderShown"
        guard UserDefaults.standard.string(forKey: key) != today(), block == nil, card == nil, !gateShown, Detect.idleSeconds() < 120 else { return }
        if anyIn(Detect.frontApp(), ["zoom.us", "Microsoft Teams", "FaceTime", "Webex"]) != nil { return }
        let st = stats()
        guard !Travel.isTravel(), let r = streakReminderText(st) else { return }
        UserDefaults.standard.set(today(), forKey: key)
        play("Purr", volume: 0.3)
        show(Card(icon: "flame.fill", tint: "orange", title: r.title, subtitle: r.subtitle,
                  buttons: [CardButton(label: "Not tonight", action: .dismiss), CardButton(label: "Lock in \(r.minutes) min", action: .startGoal, primary: true)]), close: 30)
    }

    /// The first time you're at the Mac each day (after the morning hour): the full-screen plan, or the plan card if
    /// the morning screen is off. Not while a session runs; starting one counts as starting the day.
    func morningCheck() {
        var s = AppState.load()
        guard s.plan_shown != today(), Calendar.current.component(.hour, from: Date()) >= (cfg.morning_hour ?? 5),
              Detect.idleSeconds() < 90, !SetupWindow.needed, block == nil, !gateShown else { return }
        if Travel.isTravel() { s.plan_shown = today(); s.save(); return }   // travel day: no morning screen
        reloadTodos()
        applyLightDayIfDue()
        if cfg.morning_gate ?? true { Gate.shared.show() }
        else { s.plan_shown = today(); s.save(); showPlan(morning: true) }
    }

    private func idleNudge() {
        guard block == nil, card == nil, !gateShown else { return }
        let h = Calendar.current.component(.hour, from: Date()), hours = cfg.active_hours ?? [8, 23]
        guard h >= hours[0], h < hours[1], Detect.idleSeconds() < 60 else { return }
        let gap = (cfg.idle_nudge_minutes ?? 40) * 60
        guard Date().timeIntervalSince(lastIdleNudge) >= gap, Date().timeIntervalSince(lastBlockEnd) >= gap else { return }
        if anyIn(Detect.frontApp(), ["zoom.us", "Microsoft Teams", "FaceTime", "Webex"]) != nil { return }
        lastIdleNudge = Date()
        if let n = nextTodo {
            let left = todos.filter { !$0.isDone }.count
            show(Card(icon: "arrow.right.circle.fill", tint: "green", title: n.task,
                      subtitle: "Up next · \(n.left) min · \(left) left today. Hard to start? Do 10 minutes.",
                      buttons: [CardButton(label: "Later", action: .dismiss), CardButton(label: "Just 10 min", action: .startTen),
                                CardButton(label: "Lock in", action: .startNext, primary: true)]), close: 25)
        } else {
            show(Card(icon: "list.bullet.rectangle.fill", tint: "green", title: "What are you locking in on?",
                      subtitle: "Nothing's planned. Type it in one line and lockin times it for you.",
                      buttons: [CardButton(label: "Later", action: .dismiss), CardButton(label: "Plan", action: .openPlanner, primary: true)]), close: 25)
        }
    }
}
