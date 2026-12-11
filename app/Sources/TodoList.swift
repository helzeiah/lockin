import Foundation

/// One thing on your running to-do list. It stays until you finish it, however many days that takes; planning a day
/// puts it on that day's plan as a session (Todo.task_id points back here).
struct ListTask: Codable, Identifiable, Hashable {
    struct QA: Codable, Hashable { var q: String; var a: String }
    struct Step: Codable, Hashable { var task: String; var minutes: Int }

    var id: String
    var title: String
    var notes: String? = ""
    var due: String? = nil           // "yyyy-MM-dd"; "" = you said it has no due date; nil = not asked yet
    var minutes: Int? = nil          // how long it takes, generously; nil = not estimated yet (see length)
    var estimated: Bool? = nil       // minutes is lockin's or the AI's estimate, not a length you set
    var first_step: String? = nil
    var steps: [Step]? = nil         // the AI's breakdown into 5-15 minute steps; nil = not broken down yet
    var starred: Bool? = false
    var done: String? = nil          // the day you finished it
    var created: String? = nil       // the day you added it
    var qa: [QA]? = []               // your answers to the AI's questions about it
    var skipped: Bool? = nil         // "Stop asking" about this one
    var effort: Int? = nil           // how hard it is to get into: 1 easy, 2 medium, 3 hard; nil = judged by length
    var due_at: String? = nil        // "HH:MM" on the due date, if it has a time ("due wed 9am")
    var worked: Int? = nil           // minutes of sessions on it so far (they count down what's left to plan)
    var credited: [String: Int]? = nil   // what each ticked-off session added to worked, by session id (see tick)
    var parked: String? = nil

    var isDone: Bool { done != nil }
    /// What's still left to do, by its length less the minutes already worked on it.
    var remaining: Int { max(0, length - (worked ?? 0)) }
    /// The longest one sitting of a list task gets; the rest stays on the list for another sitting.
    static let maxSitting = 90
    /// One sitting of it, planned or started from the list: what's left (all of it again if that ran out, since you're
    /// planning it), in 5s, 90 minutes at most.
    var sitting: Int { min(ListTask.maxSitting, max(5, ((remaining > 0 ? remaining : length) + 4) / 5 * 5)) }

    /// A session of it ticked off (`done`), counting `minutes` as worked (once per session), or taken back: then exactly
    /// what that session added comes off again, never more, so worked minutes don't drift.
    mutating func tick(_ session: String, done: Bool, minutes: Int) {
        var c = credited ?? [:]
        if done, c[session] == nil { c[session] = max(0, minutes); worked = (worked ?? 0) + max(0, minutes) }
        else if !done, let m = c.removeValue(forKey: session) { worked = max(0, (worked ?? 0) - m) }
        credited = c.isEmpty ? nil : c
    }
    /// Whether ticking off session `s` finished it: nothing's left to work on, or the session was planned for all that
    /// was left (`before` it was ticked off), so idle minutes its timer didn't count don't keep it open. One sitting of a
    /// bigger task (the 90-minute cap, a low day's cut, a week planner piece) only counts its minutes.
    func isFinished(by s: Todo, before: Int) -> Bool { remaining == 0 || s.minutes >= before }
    /// What a line with only a date, a length or a difficulty ("Due Dec 15 at 11:59pm | 10 pts") adds to the task above
    /// it: whatever that doesn't have yet.
    mutating func absorb(_ f: ListTask) {
        if due == nil, f.due != nil { due = f.due; due_at = f.due_at }
        if minutes == nil, f.minutes != nil { minutes = f.minutes; estimated = f.estimated }
        if effort == nil { effort = f.effort }
        if f.isStarred { starred = true }
    }

    /// A test or exam happens on its due date, so the work on it has to be done the day before.
    var isExam: Bool { ListTask.examLike(title) }
    /// "econ final", "stats test", "chem quiz". A final project, paper or report is work like any other, and "test" only
    /// counts as its own word: not unit tests, not a test drive.
    static func examLike(_ text: String) -> Bool {
        let s = text.lowercased()
        func has(_ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
        return has(#"\b(?:exams?|quiz(?:zes)?|midterms?|interviews?)\b"#) || has(finalExam)
            || has(#"(?<!\bunit\s)(?<!\bintegration\s)\btests?\b(?!\s+(?:drives?|driving|cases?|suites?|runs?|plans?|data)\b)"#)
    }
    /// "final" as the exam, not a final project, paper, report, essay, presentation or draft.
    static let finalExam = #"\bfinals?\b(?!\s+(?:project|paper|report|essay|presentation|draft)s?\b)"#
    /// The last day there's time to work on it: its due date, or the day before for a test or a morning deadline.
    var lastWorkDay: Date? {
        guard let d = dueDate else { return nil }
        let morning = due_at.flatMap { parseHHMM($0, on: d) }.map { Calendar.current.component(.hour, from: $0) < 12 } ?? false
        return isExam || morning ? Calendar.current.date(byAdding: .day, value: -1, to: d) : d
    }
    /// "Exam Mon", "Due Wed 9 AM", "Due today": why it's on a day's plan.
    func deadlineNote(from now: Date = Date()) -> String {
        guard let d = dueDate else { return "" }
        let n = daysLeft(from: now) ?? 0
        let day = n == 0 ? "today" : n == 1 ? "tomorrow" : n < 7 ? d.formatted(.dateTime.weekday(.abbreviated)) : d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let time = due_at.map { " " + clockLabel($0) } ?? ""
        return (isExam ? (title.lowercased().contains("interview") ? "Interview " : "Exam ") : "Due ") + day + time
    }
    /// How long to plan for it: its length, else a generous guess from its words (see Estimate).
    var length: Int { minutes ?? Estimate.minutes(title, notes: notes ?? "") }
    static let effortNames = [1: "Easy", 2: "Medium", 3: "Hard"]
    var isStarred: Bool { starred ?? false }
    var dueDate: Date? { due.flatMap { $0.isEmpty ? nil : DateFormatter.ymd.date(from: $0) } }

    /// Days until it's due (negative = overdue), counted in plan days.
    func daysLeft(from now: Date = Date()) -> Int? {
        guard let d = dueDate else { return nil }
        return Calendar.current.dateComponents([.day], from: Stats.day(of: now), to: d).day
    }
    /// "Overdue 2 days", "Due today", "Due tomorrow", "Due Fri", "Due Dec 12".
    func dueLabel(from now: Date = Date()) -> String {
        guard let n = daysLeft(from: now), let d = dueDate else { return "" }
        switch n {
        case ..<(-1): return "Overdue \(-n) days"
        case -1: return "Overdue 1 day"
        case 0: return "Due today"
        case 1: return "Due tomorrow"
        case 2...6: return "Due " + d.formatted(.dateTime.weekday(.abbreviated))
        default: return "Due " + d.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    /// The built-in questions it still needs answered. Only when it's due: its length is estimated and its first step
    /// comes from the AI's breakdown.
    enum Question: String { case due }
    var openQuestions: [Question] {
        guard !(skipped ?? false), !isDone else { return [] }
        return due == nil ? [.due] : []
    }
    var needsAnswers: Bool { !openQuestions.isEmpty }

    /// What the planner and the AI see about it beyond its title: notes, first step, answers.
    var details: String {
        var parts: [String] = []
        if let n = notes, !n.isEmpty { parts.append(n) }
        if let f = first_step, !f.isEmpty { parts.append("First step: \(f)") }
        parts += (qa ?? []).map { "\($0.q) \($0.a)" }
        return parts.joined(separator: " · ")
    }
}

struct TaskListDoc: Codable {
    var tasks: [ListTask] = []

    static func load() -> TaskListDoc {
        guard let d = try? Data(contentsOf: Paths.tasks) else { return TaskListDoc() }
        if let doc = try? JSONDecoder().decode(TaskListDoc.self, from: d) { return doc }
        try? d.write(to: Paths.dir.appendingPathComponent("tasks.unreadable.json"))   // keep a copy rather than lose it
        return TaskListDoc()
    }
    func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        if let d = try? enc.encode(self) { try? d.write(to: Paths.tasks) }
    }
}

enum TaskList {
    /// Sessions left unfinished on a day that went by join the to-do list (once per title), so there's one place for
    /// everything that still needs doing.
    static func adopt(_ leftovers: [Todo]) {
        var doc = TaskListDoc.load()
        let open = Set(doc.tasks.filter { !$0.isDone }.map { $0.title.lowercased() })
        var seen = Set<String>()
        for t in leftovers where !open.contains(t.wholeTask.lowercased()) && seen.insert(t.wholeTask.lowercased()).inserted {
            var x = ListTask(id: Todo.newId(), title: t.wholeTask, created: t.from ?? today())
            // Its whole length less what was worked: a low day's 25-minute cut of a 2-hour task is still 2 hours of work.
            x.minutes = max(5, (t.full ?? t.minutes) - (t.spent ?? 0)); x.estimated = false; x.effort = t.effort
            x.notes = t.from.flatMap { DateFormatter.ymd.date(from: $0) }.map { "Left over from " + $0.formatted(.dateTime.weekday(.wide)) } ?? ""
            doc.tasks.insert(x, at: 0)
        }
        doc.save()
    }

    /// Open tasks in the order they matter: overdue, due today, starred, due within 3 days, then by due date (undated
    /// last), oldest first.
    static func ranked(_ tasks: [ListTask], now: Date = Date()) -> [ListTask] {
        func key(_ t: ListTask) -> (Int, Int, String) {
            let n = t.daysLeft(from: now)
            let tier = (n.map { $0 < 0 } ?? false) ? 0 : n == 0 ? 1 : t.isStarred ? 2 : (n.map { $0 <= 3 } ?? false) ? 3 : 4
            return (tier, n ?? Int.max, t.created ?? "")
        }
        return tasks.filter { !$0.isDone }.sorted { key($0) < key($1) }
    }

    /// What fits in `minutes` of free time, most important first (see ranked), with the break after each. A task
    /// that doesn't fit is passed over for a smaller one further down. Each takes the one sitting planning it adds
    /// (see ListTask.sitting), no more than `cap` (a low day's 25).
    static func fill(_ tasks: [ListTask], planned: Set<String>, minutes: Int, breakAfter: (Int) -> Int = { _ in 5 },
                     cap: Int = ListTask.maxSitting, now: Date = Date()) -> [ListTask] {
        var left = minutes, out: [ListTask] = []
        for t in ranked(tasks, now: now) where !planned.contains(t.id) && t.parked == nil {   // parked ideas wait to be picked by hand
            let m = min(t.sitting, cap)
            guard m <= left else { continue }   // the day's last session needs no break after it
            out.append(t); left -= m + breakAfter(m)
        }
        return out
    }

    /// A session of a list task ticked off (`done`) or taken back, in the list `tasks` and the week's `plan`: its
    /// `minutes` count as worked, once (taken back, exactly what it added comes off). Ticked off, it finishes the task
    /// when that leaves nothing to do or it was planned for all that was left (see ListTask.isFinished), and the task's
    /// other open sessions come off the plan (see dropOpen). Taken back, a finished task opens again; nothing else
    /// does. Returns whether the plan changed.
    @discardableResult
    static func tick(_ s: Todo, done: Bool, minutes: Int, tasks: inout [ListTask], plan: inout TodoDoc, keep: String? = nil,
                     now: Date = Date()) -> Bool {
        guard let tid = s.task_id, let i = tasks.firstIndex(where: { $0.id == tid }) else { return false }
        let before = tasks[i].remaining
        tasks[i].tick(s.id, done: done, minutes: minutes)
        guard done else { tasks[i].done = nil; return false }
        guard !tasks[i].isDone, tasks[i].isFinished(by: s, before: before) else { return false }
        tasks[i].done = today(now)
        return dropOpen(tid, from: &plan, keep: keep)
    }

    /// A finished task's open sessions off the plan, every day this week, except `keep` (the running one). Returns
    /// whether any came off.
    @discardableResult
    static func dropOpen(_ tid: String, from plan: inout TodoDoc, keep: String? = nil) -> Bool {
        func open(_ t: Todo) -> Bool { t.task_id == tid && !t.isDone && t.id != keep }
        let days = PlanDay.week.filter { plan.list($0).contains(where: open) }
        for day in days { plan.edit(day) { $0.removeAll(where: open) } }
        return !days.isEmpty
    }

    /// The task worth a nudge right now, if any: due today (or overdue) and not on today's plan; in the evening, due
    /// tomorrow and not on tomorrow's plan. Each one once a day (`nudged`).
    static func nudge(_ tasks: [ListTask], today plannedToday: Set<String>, tomorrow plannedTomorrow: Set<String>,
                      nudged: Set<String>, now: Date = Date()) -> (task: ListTask, tomorrow: Bool)? {
        let evening = Calendar.current.component(.hour, from: now) >= 18
        for t in ranked(tasks, now: now) where !nudged.contains(t.id) {
            guard let n = t.daysLeft(from: now) else { continue }
            if n <= 0 && !plannedToday.contains(t.id) { return (t, false) }
            if n == 1 && evening && !plannedTomorrow.contains(t.id) { return (t, true) }
        }
        return nil
    }

    // MARK: typing tasks in

    /// "sell fridge due fri 30m", "* policy memo by 12/5 2h": the title, plus a due date, a length and a star if you
    /// typed them. Several lines are several tasks, and so are comma-separated ones that each have their own date or
    /// length ("physics midterm due thu 5h, essay due wed 9am 2h"). A pasted list works too: bullets and numbers come
    /// off ("* " on two or more lines is a bullet, not a star), a line indented deeper than the task above it is its
    /// notes, a line with only a date or a length ("Due Dec 15 at 11:59pm | 10 pts") goes with the task above it, and a
    /// header ending in ":" ("To do:") is dropped.
    static func parse(_ text: String, now: Date = Date()) -> [ListTask] {
        let lines = text.components(separatedBy: .newlines)
        let bullets = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("* ") }.count >= 2
        var out: [ListTask] = [], parent: Int?   // how far the task above is indented; nil after a header
        for raw in lines {
            let line = unbulleted(raw.trimmingCharacters(in: .whitespaces), stars: bullets)
            guard !line.isEmpty else { continue }
            let depth = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let f = fields(line, now: now)
            if let last = out.indices.last {
                if f.title.isEmpty { out[last].absorb(f); continue }
                if let p = parent, depth > p {
                    out[last].notes = [out[last].notes ?? "", unbulleted(line, stars: true)].filter { !$0.isEmpty }.joined(separator: "\n")
                    continue
                }
            }
            if line.hasSuffix(":"), f.due == nil, f.minutes == nil { parent = nil; continue }
            for part in split(line, now: now) {
                let t = part == line ? f : fields(part, now: now)
                if !t.title.isEmpty { out.append(t) } else if let last = out.indices.last { out[last].absorb(t) }
            }
            parent = depth
        }
        return out
    }

    /// A line without its list marker: "- ", "• ", "● ", "○ ", "▪ ", "1. ", "2) ", and "* " when `stars` (a bulleted
    /// list, not a star).
    static func unbulleted(_ line: String, stars: Bool) -> String {
        line.replacingOccurrences(of: stars ? #"^(?:[-–—•●○◦▪▫·*]|\d{1,3}[.)])\s+"# : #"^(?:[-–—•●○◦▪▫·]|\d{1,3}[.)])\s+"#,
                                  with: "", options: .regularExpression)
    }

    /// One line's tasks: split at commas (or semicolons) when each side has its own date or length, so "physics midterm
    /// due thu 5h, essay due wed 9am 2h" is two but "eggs, milk, bread due fri" stays one. A part that's only a date or
    /// a length ("call mom, 15m") goes with the part before it; a part with neither stays with the task before it ("due
    /// Dec 15, 2026"), or at the start with the one after it.
    static func split(_ line: String, now: Date = Date()) -> [String] {
        var parts: [String] = [], cur = ""   // each with the comma after it, so joining them back changes nothing
        for ch in line { cur.append(ch); if ch == "," || ch == ";" { parts.append(cur); cur = "" } }
        parts.append(cur)
        guard parts.count > 1 else { return [line] }
        var items: [(text: String, dated: Bool)] = []
        for p in parts {
            let f = fields(p, now: now), dated = f.due != nil || f.minutes != nil
            if f.title.isEmpty, let last = items.indices.last { items[last].text += p; items[last].dated = items[last].dated || dated }
            else { items.append((p, dated)) }
        }
        guard items.filter(\.dated).count > 1 else { return [line] }
        var groups: [String] = [], lead = ""
        for it in items {
            if it.dated { groups.append(lead + it.text); lead = "" }
            else if groups.isEmpty { lead += it.text } else { groups[groups.count - 1] += it.text }
        }
        return groups.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,;")) }
    }

    static func parseLine(_ line: String, now: Date = Date()) -> ListTask? {
        let t = fields(line, now: now)
        return t.title.isEmpty ? nil : t
    }

    /// One line as a task: its title, with what the line says about it taken out (a star, a length, a difficulty, a due
    /// date and time). The title can come out empty ("due fri 2h"): see parse.
    static func fields(_ line: String, now: Date = Date()) -> ListTask {
        var t = ListTask(id: Todo.newId(), title: "", created: today(now))
        var s = PlanParser.normalized(" " + unbulleted(line.trimmingCharacters(in: .whitespaces), stars: false) + " ")
        let len = "\u{1}", date = "\u{2}"   // where a length or a date came out (see the title, below)
        if s.trimmingCharacters(in: .whitespaces).hasPrefix("*") { t.starred = true; s = s.replacingOccurrences(of: #"^\s*\*+\s*"#, with: " ", options: .regularExpression) }
        if s.hasSuffix("! ") { t.starred = true; s = String(s.dropLast(2)) + " " }
        // Pasted from Canvas and the like: when it opens or closes (that isn't when it's due), and its points.
        for p in [#"(?i)(?<!\w)(?:not\s+)?available\s+(?:until|from|after)\s+"# + dateWord + #"(?:\s*,?\s*(?:at\s+)?(?:"# + clockTime + "))?" + end,
                  #"(?i)(?<![\w.])(?:(?:[-–]|\d{1,4}(?:\.\d{1,2})?)\s*/\s*)?\d{1,4}(?:\.\d{1,2})?\s*(?:pts?|points?\s+possible)(?!\w)"#,
                  #"(?i)\|\s*\d{1,4}(?:\.\d{1,2})?\s*points?(?!\w)"#] {
            while let r = s.range(of: p, options: .regularExpression) { s.replaceSubrange(r, with: " ") }
        }
        // A length: "30m", "45 min", "1.5h", "2 hours", "1h 30m", "1h30", "1 hour 30 minutes", "1-2 hours" (the longer),
        // "~2h", "(2h)". A minute to a day; under 5 minutes counts as 5. Digits are capped, so no number can overflow.
        let h = #"(?:hours?|hrs?|h)"#, m = #"(?:minutes?|mins?|m)"#, n = #"(\d{1,4}(?:\.\d{1,2})?)"#
        func num(_ g: String) -> Double { Double(g) ?? 0 }
        let lengths: [(String, ([String]) -> Double)] = [
            (#"(?i)(?<![\w.])~?(\d{1,2})\s*"# + h + #"\s*(?:and\s+)?(\d{1,2})\s*"# + m + end, { num($0[1]) * 60 + num($0[2]) }),
            (#"(?i)(?<![\w.])~?(\d{1,2})\s*"# + h + #"(\d{2})(?:\s*"# + m + ")?" + end, { num($0[1]) * 60 + num($0[2]) }),
            (#"(?i)(?<![\w.])~?"# + n + #"\s*(?:-|–|to)\s*"# + n + #"\s*("# + h + "|" + m + ")" + end,
             { num($0[2]) * ($0[3].lowercased().hasPrefix("h") ? 60 : 1) }),
            (#"(?i)(?<![\w.])~?"# + n + #"\s*("# + h + "|" + m + ")" + end, { num($0[1]) * ($0[2].lowercased().hasPrefix("h") ? 60 : 1) }),
        ]
        for (pattern, minutes) in lengths {
            guard let x = match(pattern, in: s) else { continue }
            let v = minutes(x.groups)
            if v >= 1, v <= 1440 { t.minutes = min(max(Int(v.rounded()), 5), 1440); t.estimated = false; s.replaceSubrange(x.range, with: " \(len) ") }
            break
        }
        // How hard: "easy", "medium" or "hard" as the last word.
        if let x = match(#"(?i)\s(easy|medium|hard)[.!]?\s*$"#, in: s) {
            t.effort = ["easy": 1, "medium": 2, "hard": 3][x.groups[1].lowercased()]
            s.replaceSubrange(x.range, with: " ")
        }
        // A due date: "due fri", "by tomorrow", "due 12/5", "due: next fri", "(due dec 15th)", with a time after it ("due
        // wed 9am", "by fri at 11:59 p.m.", "due mon at noon"); or only a time ("by 5pm": today, tomorrow once it's gone).
        let base = Stats.day(of: now), cal = Calendar.current
        if let x = match(#"(?i)(?<!\w)"# + duePrefix + "(" + dateWord + ")" + end, in: s) ?? examDate(s), var d = dueDate(x.groups[1], now: now) {
            var whole = x.range
            if let tm = match(#"(?i)^\s*,?\s*(?:at|@)\s*(\d{1,2}(?::\d{2})?(?:\s*[ap]\.?m\.?)?|noon|midnight)"# + end, in: s, from: x.range.upperBound)
                        ?? match(#"(?i)^\s*,?\s*(?:by\s+)?("# + clockTime + ")" + end, in: s, from: x.range.upperBound),
               let hm = dueTime(tm.groups[1]) {
                t.due_at = hm; whole = x.range.lowerBound..<tm.range.upperBound
            }
            // A weekday whose time already went by today means next week's ("due wed 9am" on a Wednesday afternoon).
            if let hm = t.due_at, cal.isDate(d, inSameDayAs: base), let at = parseHHMM(hm, on: d), at < now,
               x.groups[1].range(of: #"(?i)^(?:on\s+|by\s+)?"# + weekday + "$", options: .regularExpression) != nil {
                d = cal.date(byAdding: .day, value: 7, to: d) ?? d
            }
            t.due = DateFormatter.ymd.string(from: d)
            s.replaceSubrange(whole, with: " \(date) ")
        } else if let x = match(#"(?i)(?<!\w)(?:due\s*:?\s*(?:at\s+|by\s+)?|by\s+)("# + clockTime + ")" + end, in: s), let hm = dueTime(x.groups[1]) {
            let gone = parseHHMM(hm, on: base).map { $0 < now } ?? false
            t.due = DateFormatter.ymd.string(from: gone ? cal.date(byAdding: .day, value: 1, to: base) ?? base : base)
            t.due_at = hm
            s.replaceSubrange(x.range, with: " \(date) ")
        }
        // What's left is the title. Words a length leaves hanging go with it ("study for 2 hours", "2 hours of reading",
        // "spend an hour on stats"), and so does punctuation next to a length or date; words anywhere else stay ("for loop
        // practice", "jobs to apply for").
        for _ in 0..<3 {
            s = s.replacingOccurrences(of: #"(?i)(?<!\w)(?:for|of|on|about|around|roughly|approx|approximately|spend|spending)\s+(?=\x{1})"#,
                                       with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: #"(?i)(?<=\x{1})\s+(?:for|of|on)(?!\w)"#, with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\s*[\x{1}\x{2}]\s*(?=[,;:)\]])"#, with: "", options: .regularExpression)   // "study 30m, then rest"
            .replacingOccurrences(of: #"\s*[\x{1}\x{2}]\s*(?:\.(?=\s|$))?"#, with: " ", options: .regularExpression)   // "study 2h."
            .replacingOccurrences(of: #"([,;:])(?:\s*[,;:])+"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\(\s*\)|\[\s*\]"#, with: " ", options: .regularExpression)
        t.title = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—:,;|~"))
            .replacingOccurrences(of: #"(?i)^(?:i need to|i have to|need to|have to)\s+"#, with: "", options: .regularExpression)
        return t
    }

    /// An exam's date without "due": "exam thu", "econ final dec 15", "midterm on fri 9am", "Quiz 3 Dec 15" (a test
    /// happens on its date). Only on a line that's an exam (see examLike); a month and day wins over a number before it.
    private static func examDate(_ s: String) -> (range: Range<String.Index>, groups: [String])? {
        guard ListTask.examLike(s) else { return nil }
        let monthDay = month + #"\s+\d{1,2}(?:st|nd|rd|th)?(?:,?\s+\d{4})?"#
        return match(#"(?i)(?<!\w)(?:on\s+)?("# + monthDay + ")" + end, in: s) ?? match(#"(?i)(?<!\w)(?:on\s+)?("# + dateWord + ")" + end, in: s)
    }

    private static let end = #"(?=[\s.,;:!?)\]|]|$)"#   // where a date or length ends: a space, punctuation ("thu,", "5h.")
    private static let weekday = #"(?:mon(?:day)?|tue(?:s(?:day)?)?|wed(?:s|nesday)?|thu(?:r(?:s(?:day)?)?)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)"#
    private static let month = #"(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?"#
    private static let dateWord = #"(?:today|tonight|eod|end\s+of\s+(?:the\s+)?day|tomorrow|tmrw|tmr|tmw|next\s+week|(?:(?:this|next|on|by)\s+)?"# + weekday
        + "|" + month + #"\s+\d{1,2}(?:st|nd|rd|th)?(?:,?\s+\d{4})?|\d{1,2}(?:st|nd|rd|th)?\s+(?:of\s+)?"# + month + #"(?:,?\s+\d{4})?"#
        + #"|\d{4}-\d{1,2}-\d{1,2}|\d{1,2}/\d{1,2}(?:/(?:\d{4}|\d{2}))?|(?:the\s+)?\d{1,2}(?:st|nd|rd|th))"#
    private static let duePrefix = #"(?:due(?:\s+date)?\s*:\s*|due\s+(?:on\s+|by\s+)?|by\s+)"#
    private static let clockTime = #"\d{1,2}(?::\d{2})?\s*[ap]\.?m\.?|\d{1,2}:\d{2}|noon|midnight"#

    /// The first match of a pattern (from `from` on), with its groups ("" for a group that took no part).
    private static func match(_ pattern: String, in s: String, from: String.Index? = nil) -> (range: Range<String.Index>, groups: [String])? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange((from ?? s.startIndex)..<s.endIndex, in: s)), let r = Range(m.range, in: s) else { return nil }
        return (r, (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" })
    }

    /// "9am", "11:59 p.m.", "14:00", "9" (said after "at", read the way the plan box reads it), "noon", and "midnight"
    /// (the end of the day) as "HH:MM".
    static func dueTime(_ text: String) -> String? {
        let s = text.lowercased().replacingOccurrences(of: ".", with: "")
        if s.contains("noon") { return "12:00" }
        if s.contains("midnight") { return "23:59" }
        return PlanParser.time(s)
    }

    /// "fri" → this coming Friday (today counts; "next fri" is the one after it), "12/5" → Dec 5, "dec 5th", "5 dec",
    /// "12/5/27", "Dec 5, 2027", "2027-12-05", "tmr", "next week". Without a year, a date more than about two months back
    /// means next year's, and a closer one is overdue. nil for a date that doesn't exist ("2/30").
    static func dueDate(_ text: String, now: Date = Date()) -> Date? {
        let cal = Calendar.current, base = Stats.day(of: now)
        var w = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        switch w {
        case "today", "tonight", "eod", "end of day", "end of the day": return base
        case "tomorrow", "tmrw", "tmr", "tmw": return cal.date(byAdding: .day, value: 1, to: base)
        case "next week": return cal.date(byAdding: .day, value: 7, to: base)
        default: break
        }
        var weeks = 0
        if let r = w.range(of: #"^(?:this|next|on|by) "#, options: .regularExpression) { weeks = w.hasPrefix("next") ? 1 : 0; w.removeSubrange(r) }
        if let i = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"].firstIndex(where: { w.hasPrefix($0) }) {
            let ahead = (i + 1 - cal.component(.weekday, from: base) + 7) % 7
            return cal.date(byAdding: .day, value: ahead + 7 * weeks, to: base)
        }
        // "the 15th": this month's, or the next month with one once it's gone by.
        if let x = match(#"^(?:the )?(\d{1,2})(?:st|nd|rd|th)$"#, in: w), let day = Int(x.groups[1]) {
            guard let month = cal.date(from: cal.dateComponents([.year, .month], from: base)) else { return nil }
            return (0...2).lazy.compactMap { ahead -> Date? in
                guard let m = cal.date(byAdding: .month, value: ahead, to: month) else { return nil }
                var c = cal.dateComponents([.year, .month], from: m); c.day = day
                guard let d = cal.date(from: c), cal.component(.day, from: d) == day, d >= base else { return nil }   // no Nov 31
                return d
            }.first
        }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        func name(_ p: String) -> Int? { months.firstIndex { p.hasPrefix($0) }.map { $0 + 1 } }
        let parts = w.replacingOccurrences(of: #"(\d)(?:st|nd|rd|th)\b"#, with: "$1", options: .regularExpression)
            .split(whereSeparator: { " /-.,".contains($0) }).map(String.init).filter { $0 != "of" }
        guard (2...3).contains(parts.count) else { return nil }
        var year: Int?, month: Int?, day: Int?
        if parts.count == 3, parts[0].count == 4, let y = Int(parts[0]) { year = y; month = Int(parts[1]); day = Int(parts[2]) }   // 2027-12-05
        else {
            if let m = name(parts[0]) { month = m; day = Int(parts[1]) }          // dec 5
            else if let m = name(parts[1]) { month = m; day = Int(parts[0]) }     // 5 dec
            else { month = Int(parts[0]); day = Int(parts[1]) }                   // 12/5
            if parts.count == 3 {                                                 // ...and a year: 2027 or 27
                guard [2, 4].contains(parts[2].count), let y = Int(parts[2]) else { return nil }
                year = y < 100 ? 2000 + y : y
            }
        }
        guard let month, let day, (1...12).contains(month), (1...31).contains(day), (2000...2200).contains(year ?? 2000) else { return nil }
        func make(_ y: Int) -> Date? {   // only a date that exists: no Feb 30, no Apr 31
            guard let d = cal.date(from: DateComponents(year: y, month: month, day: day)),
                  cal.component(.month, from: d) == month, cal.component(.day, from: d) == day else { return nil }
            return d
        }
        let y = year ?? cal.component(.year, from: base)
        guard let d = make(y) else { return nil }
        if year == nil, (cal.dateComponents([.day], from: d, to: base).day ?? 0) > 60, let next = make(y + 1) { return next }
        return d
    }
}

/// Generous task lengths: how long something like it really takes, times `generosity`, so a plan built from them
/// holds up. The AI's estimates get the same padding (see Engine.breakDown).
enum Estimate {
    static let generosity = 1.75

    /// One sitting of it, when nobody said how long: the guess, but never a 4-hour block (at most an hour).
    static func session(_ title: String) -> Int { min(minutes(title), 60) }

    /// Padded and rounded up to 5 minutes.
    static func padded(_ realistic: Int) -> Int { max(10, Int((Double(realistic) * generosity / 5).rounded(.up)) * 5) }

    /// A guess from the words: "email" is quick, a pset or an essay takes a while, "lectures 11,12,13,14" is four
    /// lectures. Already padded.
    static func minutes(_ title: String, notes: String = "") -> Int {
        let t = (title + " " + notes).lowercased()
        func has(_ words: [String]) -> Bool { words.contains { t.range(of: word($0), options: .regularExpression) != nil } }
        // "lectures 11,12,13,14", "lecture 5, 6 and 7", "lectures 2-4" (three): that many lectures, 40 at most.
        if let r = t.range(of: #"\blectures?\s+\d{1,4}(?!\d)(?:\s*(?:,|&|and|-|–|to|through|thru)?\s*\d{1,4}(?!\d))*"#, options: .regularExpression),
           let re = try? NSRegularExpression(pattern: #"(\d{1,4})(?:\s*(?:-|–|to|through|thru)\s*(\d{1,4}))?"#) {
            let s = String(t[r])
            let count = re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reduce(0) { n, m in
                func num(_ i: Int) -> Int? { Range(m.range(at: i), in: s).flatMap { Int(s[$0]) } }
                guard let a = num(1) else { return n }
                return min(40, n + (num(2).map { $0 >= a ? $0 - a + 1 : 2 } ?? 1))
            }
            if count > 1 { return padded(count * 30) }
        }
        let realistic: Int
        if has(["exam", "midterm", "study for"]) || t.range(of: ListTask.finalExam, options: .regularExpression) != nil { realistic = 150 }
        else if has(["pset", "problem set", "homework", "assignment", "practice", "essay", "paper", "memo", "statement", "application", "thesis", "project"]) { realistic = 90 }
        else if has(["review", "read", "lecture", "write", "draft", "study", "notes", "plan"]) { realistic = 45 }
        else if has(["resume", "cv", "edit", "update", "clean", "organize", "move", "sell"]) { realistic = 30 }
        else if has(["email", "reply", "text", "call", "register", "registration", "pay", "book", "schedule", "submit", "sign", "order"]) { realistic = 15 }
        else { realistic = 30 }
        return padded(realistic)
    }

    /// A word whole, with its usual endings: "read" is "reads" and "reading" but not "ready", "write" is "writing",
    /// "plan" is "planning", "study" is "studies".
    static func word(_ w: String) -> String {
        var forms = [w + "(?:s|es|ed|d|ing)?"]
        if w.hasSuffix("e") { forms.append(String(w.dropLast()) + "ing") }
        if w.hasSuffix("y") { forms.append(String(w.dropLast()) + "(?:ies|ied)") }
        if let c = w.last, "bdgmnprt".contains(c) { forms.append(w + String(c) + "(?:ing|ed)") }
        return #"\b(?:"# + forms.joined(separator: "|") + #")\b"#
    }
}
