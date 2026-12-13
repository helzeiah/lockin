import Foundation

/// An edit to a day's plan: from the plan box (PlanOps.direct, no AI) or from the AI planner on Apple Intelligence. The
/// on-device model is small: asked to rewrite a whole timed plan it tends to hand back the old one. So it does the part
/// it's good at, reading what you said, and answers with edits ("done Essay", "Reading before Stats", "free at 20:00",
/// "add gym 45 at 18:00"). lockin applies them and does the timing itself, the same way it times everything else. Pure,
/// so tests run it on canned answers.
struct PlanOp: Equatable {
    var action: String      // see PlanOps.actions; the plan box adds extend, shift, shift_all, rest_tomorrow, add_tomorrow, note
    var item: String = ""   // the plan item it's about, by name; add: the new task in their words; note: what to tell them
    var other: String = ""  // before/after/swap: the other plan item
    var minutes: Int = 0    // add/resize: how long (0 = not said); extend/shift/shift_all: by how much (below 0: shorter, earlier)
    var time: String = ""   // add/move/free/tomorrow: when ("HH:MM", or anything PlanParser.time reads)
    var parsed = false      // the plan box's own: times are already "HH:MM" on the plan day, names as typed
    var id = ""             // the plan item, when the plan box already knows which one (otherwise it's found by name)
    var otherId = ""
    var due = ""            // add: done by then ("HH:MM", from "physics by 5")
}

enum PlanOps {
    /// What the model may answer with.
    static let actions = ["add", "done", "not_done", "remove", "move", "before", "after", "swap", "first", "last", "resize", "tomorrow",
                          "free", "prioritize", "none"]

    /// The prompt: the day's plan, the to-do list, the calendar, the time, a few examples.
    static func prompt(_ text: String, items: [Todo], list: [ListTask], events: [CalEvent], day: PlanDay, now: Date,
                       dayEnd: Date, chat: [ChatMsg]) -> String {
        let plan = items.map { t in
            "- \(t.task) · \(t.left) min · \(t.isDone ? "done" : clockLabel(t.start).isEmpty ? "any time" : t.start ?? "")"
        }.joined(separator: "\n")
        let todo = list.prefix(12).map { t in
            "- \(t.title) · \(t.remaining) min" + (t.dueDate != nil ? " · \(t.deadlineNote(from: now))" : "")
        }.joined(separator: "\n")
        let cal = events.map { "\(hhmm($0.start))-\(hhmm($0.end)) \($0.title)" }.joined(separator: "\n")
        let earlier = chat.suffix(4).map { "\($0.role == "planner" ? "You" : "They"): \($0.text)" }.joined(separator: "\n")
        return """
        You edit a day plan inside a focus app. Read their message and answer with the edits that do exactly what they \
        asked, nothing more. Don't re-time the plan: the app applies your edits and fixes every time itself.
        Name plan items exactly as they're written in the plan.

        Edits:
        done (item) · not_done (item: they hadn't finished it after all) · remove (item) · tomorrow (item)
        move (item, time: start it then) · resize (item, minutes)
        before (item, other: put item right before other) · after (item, other: put item right after other) · swap (item, other)
        first (item: do it next) · last (item)
        add (item: the new task in their words, minutes or 0, time or "") · one add per task they list
        free (time: they're free from then on, everything left starts then)
        prioritize (order the day hardest and most urgent first) · none (a question or chat: change nothing)

        Examples:
        "finished the stats hw" → done item "Stats homework"
        "actually I didn't finish the essay" → not_done item "Essay"
        "do reading before stats" → before item "History reading" other "Stats homework"
        "do spanish right after leetcode" → after item "Spanish" other "LeetCode"
        "swap essay and stats" → swap item "Essay" other "Stats homework"
        "leetcode to the front" → first item "LeetCode"
        "free at 8 now" → free time "20:00"
        "add gym 45 at 6pm and laundry" → add item "gym" 45 "18:00", add item "laundry" 0 ""
        "put my lin alg review on today" → add item "Linear algebra review"
        "push the essay to tomorrow" → tomorrow item "Essay"
        "make stats 30 min" → resize item "Stats homework" 30
        "I have class 3 to 4:30, do the essay after" → move item "Essay" "16:30"
        "rearrange so the hard stuff is first" → prioritize
        "what should I do next?" → none

        Now: \(now.formatted(.dateTime.weekday(.wide))) \(hhmm(now)). Planning \(day.phrase). Work ends \(hhmm(dayEnd)). \
        Times are 24h; afternoon and evening times are 13:00-23:59.
        Plan (\(day.name)):
        \(plan.isEmpty ? "empty" : plan)
        \(todo.isEmpty ? "" : "To-do list (not planned yet, add them by name):\n" + todo)
        \(cal.isEmpty ? "" : "Calendar:\n" + cal)
        \(earlier.isEmpty ? "" : "Earlier:\n" + earlier)

        Their message: \(text.prefix(1500))
        Reply in one short sentence saying what you changed.
        """
    }

    /// What applying the edits did: the day's new plan, what moves to tomorrow, to-do list tasks to plan, and how the
    /// times need redoing (Engine.applyEdits does the timing, around the calendar and your breaks).
    struct Outcome {
        var items: [Todo]
        var toTomorrow: [Todo] = []
        var fromList: [ListTask] = []
        var fromListTomorrow: [ListTask] = []
        /// Something moved, got longer or shorter, or is new: the day needs timing again.
        var retime = false
        /// The order is what matters (first, last, swap, before, after): the open sessions go one after another.
        var pack = false
        /// "Free at 8": everything left starts then ("HH:MM").
        var freeAt: String? = nil
        /// The slot a session gave up (done, removed, moved, shorter), in minutes into the plan day: the ones queued right
        /// behind it move up (see TodoDoc.retimed).
        var freed: (start: Int, end: Int)? = nil
        /// New sessions without a time: they go in the soonest gap that fits, in the order they were said.
        var untimed: [String] = []
        /// New sessions that have to be done by a time (minutes into the plan day): moved up if the soonest gap is later.
        var due: [String: Int] = [:]
        /// Sessions given "00:00" only so the timing picks them up: still "00:00" after it means they didn't fit.
        var placeholders: Set<String> = []
        var prioritize = false
        var notes: [String] = []
        var changed = false
    }

    /// Questions ("what should I do next?") change nothing.
    static func isQuestion(_ text: String) -> Bool { PlanParser.isQuestion(text) }

    /// A time the model wrote, in 24h "HH:MM", read the way the plan box reads one you typed (see PlanParser.time). A
    /// morning time that's already gone by ("08:00" at 6pm) means the evening, unless they said "am" or "morning".
    static func time(_ s: String, clock: PlanClock, text: String = "") -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let hm = PlanParser.time(t, clock: clock), let m = PlanClock.minutes(hm) else { return nil }
        if let now = clock.now, m < 720, m < now - 15, m + 720 >= now - 15,
           !PlanParser.has(#"\d\s*a\.?m\.?(?![a-z])|\bmorning\b"#, text) { return PlanClock.hhmm(m + 720) }
        return hm
    }

    // MARK: which plan item a name means

    private static let stop: Set<String> = ["the", "a", "an", "my", "to", "for", "of", "on", "in", "at", "and", "with", "from", "some",
                                            "do", "doing", "finish", "finishing", "start", "starting", "this", "that", "it", "up",
                                            "more", "today", "tonight", "tomorrow", "now", "just", "about", "into", "get", "is", "be",
                                            "i", "me", "our", "your"]
    /// Words a name can leave out: "physics" means "physics work", "leetcode" means "leetcode session".
    private static let soft: Set<String> = ["work", "working", "study", "studying", "stuff", "thing", "session", "sesh", "block",
                                            "task", "time", "bit"]
    /// Short forms that aren't the start of the word ("calc" is, so it needs none).
    private static let aliases = ["hw": "homework", "hwk": "homework", "lc": "leetcode", "prez": "presentation", "mtg": "meeting",
                                  "appt": "appointment", "linalg": "linear algebra", "pset": "problem set", "psets": "problem set"]
    /// The session that's running (else the next one): "make it 30", "done with this".
    private static let pronouns: Set<String> = ["it", "this", "that", "this one", "that one", "one", "current", "the current one",
                                                "current one", "current session", "session", "the session", "this session"]

    /// A name's words for matching: lowercase, without little words, short forms spelled out, plurals made singular
    /// ("Stats HW" → stat, homework; "co-op" → coop).
    static func words(_ s: String) -> [String] {
        let cleaned = s.lowercased()
            .replacingOccurrences(of: #"['’`]s\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"['’`\-]"#, with: "", options: .regularExpression)
        var out: [String] = []
        for raw in cleaned.split(whereSeparator: { !($0.isLetter || $0.isNumber) }) {
            for part in (aliases[String(raw)] ?? String(raw)).split(separator: " ") {
                var w = String(part)
                if stop.contains(w) { continue }
                if w.allSatisfy(\.isNumber) { w = String(w.drop { $0 == "0" }); if w.isEmpty { w = "0" } }   // "04" is "4"
                else if w.count > 4, w.hasSuffix("ies") { w = String(w.dropLast(3)) + "y" }
                else if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { w = String(w.dropLast()) }
                if !out.contains(w) { out.append(w) }
            }
        }
        return out
    }
    /// One word standing for the other: the same, or one starting the other with 3+ letters ("lin" for "linear",
    /// "calc" for "calculus"). Numbers only match themselves.
    private static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if a.allSatisfy(\.isNumber) || b.allSatisfy(\.isNumber) { return false }
        let (s, l) = a.count <= b.count ? (a, b) : (b, a)
        return s.count >= 3 && l.hasPrefix(s)
    }
    /// A name reduced to its words: "the Stats HW" and "stats homework" are the same name.
    static func plain(_ s: String) -> String { words(s).joined(separator: " ") }

    enum Found: Equatable { case one(Int), none, many([Int]) }

    /// The plan item a name means, among `items` that pass `ok`. The same name wins outright; otherwise every one of a
    /// short name's words has to be in the item's name (all but one of a long name's), leaving out words like "work" or
    /// "session", and any number in it has to be there too ("pset 4" isn't "pset 3"). Ties are `many` (when exactly one
    /// of them is still open, that one). "It", "this" or "that" mean `current` (the running session), else the next one.
    static func lookup(_ name: String, in items: [Todo], current: String? = nil, where ok: (Todo) -> Bool = { _ in true }) -> Found {
        let q = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = items.indices.filter { ok(items[$0]) }
        guard !q.isEmpty, !pool.isEmpty else { return .none }
        if pronouns.contains(q) {
            if let current, let i = pool.first(where: { items[$0].id == current }) { return .one(i) }
            return pool.first(where: { !items[$0].isDone && !items[$0].isHabit }).map { Found.one($0) } ?? Found.none
        }
        func narrow(_ ix: [Int]) -> Found {
            if ix.count == 1 { return .one(ix[0]) }
            let open = ix.filter { !items[$0].isDone }
            if open.count == 1 { return .one(open[0]) }
            return ix.isEmpty ? .none : .many(ix)
        }
        let qp = plain(q)
        guard !qp.isEmpty else { return .none }
        let exact = pool.filter { plain(items[$0].task) == qp }
        if !exact.isEmpty { return narrow(exact) }
        let qw = words(q)
        let hard = qw.filter { !soft.contains($0) }
        let key = hard.isEmpty ? qw : hard
        let need = max(1, key.count <= 2 ? key.count : key.count - 1)
        let numbers = qw.filter { $0.allSatisfy(\.isNumber) }
        var best: [Int] = [], top = 0
        for i in pool {
            let tw = words(items[i].task)
            guard numbers.allSatisfy({ tw.contains($0) }) else { continue }
            let hits = key.filter { k in tw.contains { same(k, $0) } }.count
            guard hits >= need else { continue }
            let score = hits * 10 + qw.filter { soft.contains($0) && tw.contains($0) }.count
            if score > top { best = [i]; top = score } else if score == top { best.append(i) }
        }
        return narrow(best)
    }
    /// The one plan item a name means, if there's exactly one.
    static func find(_ name: String, in items: [Todo], current: String? = nil, where ok: (Todo) -> Bool = { _ in true }) -> Int? {
        if case .one(let i) = lookup(name, in: items, current: current, where: ok) { return i }
        return nil
    }
    /// The to-do list task a name means, by the same rules.
    static func findList(_ name: String, in list: [ListTask]) -> ListTask? {
        let open = list.filter { !$0.isDone }
        let named = open.map { Todo(id: $0.id, task: $0.title, minutes: 0) }
        guard !pronouns.contains(name.lowercased()), let i = find(name, in: named) else { return nil }
        return open[i]
    }
    /// Plan items named in what they said, in the order they come up ("do spanish after stats" → Spanish, Stats).
    static func mentioned(_ text: String, in items: [Todo]) -> [Int] {
        let said = words(text)
        var hits: [(item: Int, at: Int)] = []
        for (i, t) in items.enumerated() {
            let tw = words(t.task).filter { !soft.contains($0) && !$0.allSatisfy(\.isNumber) }
            if let at = said.firstIndex(where: { w in tw.contains { same(w, $0) } }) { hits.append((i, at)) }
        }
        return hits.sorted { $0.at < $1.at }.map(\.item)
    }
    /// "Essay intro or Essay outline", "A, B or C".
    private static func orList(_ names: [String]) -> String {
        let n = Array(names.prefix(3))
        guard let last = n.last else { return "" }
        return n.count == 1 ? last : n.dropLast().joined(separator: ", ") + " or " + last
    }

    // MARK: the plan box

    /// One subject spread over several sessions with breaks between them: "study for my linear algebra final all
    /// today, multiple sessions with breaks", "3 sessions of physics", "chem for 4 hours with breaks", "essay, two
    /// 45 min blocks". The plan box and the AI planner both start here: the on-device model tends to answer these with
    /// one session of no length (lockin then fell back to 15 minutes, or ran it to the end of the day), and the parser
    /// alone read "3 sessions with breaks" as a task. Gives "<subject>, part 1…N", each with its length and no time:
    /// timing puts them in the soonest gaps with the usual break after each (TodoDoc.retimed). nil when it isn't one.
    static func spread(_ text: String, clock: PlanClock = PlanClock(now: nil),
                       breakAfter: (Int) -> Int = { max(1, Int((Double($0) / 5).rounded())) }) -> [PlanOp]? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        func grab(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: lower) else { return nil }
            return String(lower[r])
        }
        let words = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                     "couple": 2, "a couple": 2, "a couple of": 2, "couple of": 2, "few": 3, "a few": 3, "several": 3,
                     "multiple": 3, "some": 3, "many": 4]
        let unit = #"(?:sessions?|blocks?|chunks?|rounds?|pomodoros?|sprints?|stints?)"#
        let countRx = #"\b(\d{1,2}|a couple of|a couple|couple of|couple|a few|few|several|multiple|some|many|one|two|three|four|five|six|seven|eight)\s+(?:(\d{2,3})\s*-?\s*(?:min(?:ute)?s?|m)\s+|(?:short|long|focus(?:ed)?|study|work)\s+)?"# + unit + #"\b"#
        let allDayRx = #"\b(?:all\s+(?:day|today|afternoon|evening|morning|night)(?:\s+long)?|(?:the\s+)?whole\s+(?:day|afternoon|evening)|(?:for\s+)?(?:the\s+)?rest\s+of\s+(?:the\s+|my\s+)?(?:day|today|afternoon|evening|night))\b"#
        let hoursRx = #"\b(?:for\s+)?(?:(\d+(?:\.\d+)?)|(an?|one|two|three|four|five|six|seven|eight))\s*(?:hours?|hrs?|h)\b"#
        let breaksRx = #"(?:\b(?:with\s+|and\s+(?:take\s+)?)?(?:short\s+|regular\s+|some\s+)?breaks?(?:\s+(?:in\s+)?between(?:\s+(?:them|each|sessions))?)?\b|\bin\s+between\b|\bspread\s+(?:it\s+)?out\b|\bsplit\s+(?:it\s+|them\s+)?(?:up|into)\b)"#
        let lenRx = #"\b(?:of|each|every)\s+(\d{2,3})\s*(?:min(?:ute)?s?|m)\b|\b(\d{2,3})\s*(?:min(?:ute)?s?|m)\s+(?:each|apiece|per)\b"#
        let count = PlanParser.firstMatch("(?i)" + countRx, in: lower)
        let allDay = PlanParser.has(allDayRx, lower)
        let hours = PlanParser.firstMatch("(?i)" + hoursRx, in: lower)
        let breaks = PlanParser.has(breaksRx, lower)
        // A spread: a number of sessions, or all day, or hours with breaks. "Physics for 2 hours" alone stays one session.
        let pomodoros = PlanParser.has(#"\bpomodoros\b"#, lower)
        guard count != nil || allDay || pomodoros || (hours != nil && breaks) else { return nil }
        guard !PlanParser.has(#"\b(?:remove|delete|drop|cancel|move|done|finished|skip|tomorrow|tmrw)\b"#, lower) else { return nil }

        // Session length: "two 45 min blocks", "sessions of 45", "45 minutes each"; pomodoros are 25.
        var len: Int? = count.flatMap { grab($0, 2) }.flatMap { Int($0) }
        if len == nil, let m = PlanParser.firstMatch("(?i)" + lenRx, in: lower) { len = (grab(m, 1) ?? grab(m, 2)).flatMap { Int($0) } }
        if len == nil, PlanParser.has(#"\bpomodoros?\b"#, lower) { len = 25 }
        // How many.
        // "Multiple" or "a few" all day means as many as fit; a number you gave is kept.
        let vague = count.flatMap { grab($0, 1) }.map { ["multiple", "several", "some", "many", "few", "a few"].contains($0) } ?? false
        var n: Int? = vague && allDay ? nil : count.flatMap { grab($0, 1) }.flatMap { Int($0) ?? words[$0] }
        // Where they run: "from 2", "until 6pm", else from now (or the day's start) to the end of the day.
        let parsed = PlanParser.parseOne(t, clock: clock)
        let from = parsed?.start.flatMap(PlanClock.minutes) ?? clock.start
        var until = parsed?.end.flatMap { $0 == "eod" ? clock.end : PlanClock.minutes($0) } ?? clock.end
        // "until 5" with a start the parser read as one block from then: it ends there.
        if parsed?.end == nil, let p = parsed, let m = p.minutes, PlanParser.has(#"\b(?:until|till|til|to)\s+\d"#, lower) { until = from + m }
        let bounded = allDay || parsed?.end != nil || until != clock.end
        let span = max(0, until - from)
        if let h = hours {
            let total = grab(h, 1).flatMap { Double($0) } ?? Double(grab(h, 2).flatMap { words[$0] } ?? 1)
            let mins = Int(total * 60)
            if let k = n { len = len ?? max(15, mins / max(1, k) / 5 * 5) }
            else if let l = len { n = max(1, Int((Double(mins) / Double(l)).rounded())) }
            else { let k = max(1, (mins + 59) / 60); n = k; len = Int((Double(mins) / Double(k) / 5).rounded()) * 5 }   // 4h: 4 × 60
        } else if let k = n, len == nil, bounded {   // "3 sessions this afternoon until 6": share the time
            len = min(90, max(25, (span - (k - 1) * breakAfter(50)) / max(1, k) / 5 * 5))
        } else if n == nil {   // "all today": as many as fit
            let l = len ?? 50
            len = l
            n = max(1, (span + breakAfter(l)) / (l + breakAfter(l)))
        }
        let k = min(max(n ?? 3, 1), 8), minutes = min(max(len ?? 50, 10), 180)
        guard k > 1 || allDay || pomodoros || hours != nil else { return nil }

        // The subject in your words, without the how: "Study for my linear algebra final all today, multiple sessions
        // with breaks" -> "Linear algebra final".
        var subject = t
        let tidy = { (s: String) in
            s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-!?"))
        }
        for rx in [countRx, allDayRx, hoursRx, breaksRx, lenRx,
                   #"\b(?:starting|from|at|until|till|til|by)\s+(?:\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)?|noon|midnight|the\s+end\s+of\s+the\s+day|eod)(?![\w:])"#,
                   #"\b(?:today|tonight|this\s+(?:morning|afternoon|evening))\b"#, #"\bpomodoros?\b"#,
                   #"^\s*(?:(?:i|we)\s+(?:want|need|have|gotta|got)\s+to\s+|i'?m\s+(?:going\s+to|gonna)\s+|let'?s\s+|please\s+|help\s+me\s+|can\s+you\s+|plan\s+(?:me\s+)?|make\s+(?:me\s+)?|set\s+up\s+|schedule\s+)+"#,
                   #"^\s*(?:study(?:ing)?|prep(?:ping)?|prepare|preparing|review(?:ing)?|cram(?:ming)?|work(?:ing)?|grind(?:ing)?|lock\s+in)\s+(?:for|on)\s+"#,
                   #"^\s*(?:my|the|for|on|of)\s+"#,
                   #"(?:\s|,)(?:and|with|in|of|for|to|,)\s*$"#] {
            subject = tidy(subject.replacingOccurrences(of: "(?i)" + rx, with: " ", options: .regularExpression))
        }
        subject = tidy(subject.replacingOccurrences(of: #"(?i)^(?:my|the)\s+|(?:\s|,)(?:and|with|in|of|for)$"#, with: " ", options: .regularExpression))
        guard subject.count >= 2, subject.contains(where: \.isLetter) else { return nil }
        subject = subject.prefix(1).uppercased() + subject.dropFirst()
        return (1...k).map { i in
            PlanOp(action: "add", item: k == 1 ? subject : "\(subject), part \(i)", minutes: minutes,
                   time: i == 1 && parsed?.start != nil ? PlanClock.hhmm(from) : "", parsed: true)
        }
    }

    /// What you typed (see PlanParser.commands) as edits on `items`, each name settled to one plan item. `lenient`, with
    /// no AI to ask: what can't be done says why in a note, and a line that reads like a new task is one. Strict (the AI
    /// planner's first look): nil as soon as any part needs the model. `current` is the running session ("make it 30");
    /// `today`: tomorrow is the next plan (on any other day, "tomorrow" isn't a move).
    static func direct(_ text: String, items: [Todo], clock: PlanClock = PlanClock(now: nil), lenient: Bool = false,
                       current: String? = nil, today: Bool = true) -> [PlanOp]? {
        if let s = spread(text, clock: clock) { return s }
        var ops: [PlanOp] = []
        func note(_ s: String) { ops.append(PlanOp(action: "note", item: s)) }
        func add(_ p: ParsedTask, _ action: String = "add") {
            ops.append(PlanOp(action: action, item: p.task, minutes: p.minutes ?? 0, time: p.start ?? "", parsed: true, due: p.due ?? ""))
        }
        /// Where the last block said with times ends: "physics until 4 then chem until 6" starts chem there.
        var chainEnd: Int?
        func op(_ action: String, _ t: Todo, other: Todo? = nil, minutes: Int = 0, time: String = "") {
            ops.append(PlanOp(action: action, item: t.task, other: other?.task ?? "", minutes: minutes, time: time, parsed: true,
                              id: t.id, otherId: other?.id ?? ""))
        }
        /// The plan item a name means, or why not. `sure`: the answer doesn't need the model ("Essay is already done").
        func resolve(_ q: String, _ want: String = "open") -> (todo: Todo?, why: String, sure: Bool) {
            let ok: (Todo) -> Bool
            switch want { case "open": ok = { !$0.isDone }; case "done": ok = { $0.isDone }; default: ok = { _ in true } }
            switch lookup(q, in: items, current: current, where: ok) {
            case .one(let i): return (items[i], "", true)
            case .many(let ix): return (nil, "Which one: \(orList(ix.map { items[$0].task }))?", false)
            case .none:
                if want != "any" {   // there, but done (or not done)
                    switch lookup(q, in: items, current: current) {
                    case .one(let i): return (nil, items[i].isDone ? "\(items[i].task) is already done" : "\(items[i].task) isn't done yet", true)
                    case .many(let ix):
                        let names = ix.map { items[$0].task }, all = names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
                        return (nil, want == "done" ? "\(all) aren't done yet" : "\(all) are already done", true)
                    case .none: break
                    }
                }
                return (nil, "Nothing on the plan is called \u{201C}\(q)\u{201D}", false)
            }
        }
        for piece in PlanParser.pieces(text) {
            // "I have class 3 to 4:30, do the essay after": once the block said just before ends.
            if let c = chainEnd, let m = PlanParser.wholeMatch(#"(?:and\s+|then\s+)?(?:do\s+|start\s+|put\s+)?(?:the\s+|my\s+)?(.+?)\s+(?:right\s+)?(?:after|afterwards|after\s+that|after\s+it|once\s+it'?s\s+done)"#, piece) {
                switch lookup(m[1], in: items, current: current, where: { !$0.isDone }) {
                case .one(let i): op("move", items[i], time: PlanClock.hhmm(c)); continue
                case .none:
                    if let p = PlanParser.parseOne(m[1], clock: clock) { add(ParsedTask(task: p.task, minutes: p.minutes, start: PlanClock.hhmm(c))); continue }
                case .many: break
                }
            }
            // "make dinner 30 min", "drop off package at 4": a new task that only looks like an edit.
            let asTask = PlanParser.has(#"^\s*(?:make|do|start|begin|set\s+up|write|finish|work\s+on|study|review|read|practice|prep|prepare|build|clean|cook|call|plan|drop\s+off|pick\s+up)\b"#, piece)
            /// An edit whose name didn't settle: false hands the line to the model.
            func stuck(_ r: (todo: Todo?, why: String, sure: Bool)) -> Bool {
                if asTask, !r.sure, let p = PlanParser.parseOne(piece, clock: clock) { add(p); return true }
                if lenient || r.sure { note(r.why); return true }
                return false
            }
            /// A name for first/last/before/after that isn't on the plan yet: added, then put there.
            func placeNew(_ name: String, _ action: String, other: Todo? = nil) {
                let p = PlanParser.parseOne(name, clock: clock) ?? ParsedTask(task: name)
                add(p)
                ops.append(PlanOp(action: action, item: p.task, other: other?.task ?? "", parsed: true, otherId: other?.id ?? ""))
            }
            /// A new task, or a time or length for the one already on the plan by that name ("essay at 3"). False: the model.
            func addTask(_ p0: ParsedTask, new: Bool) -> Bool {
                var p = p0
                if let e = p.end {
                    var from = clock
                    if p.start == nil, let c = chainEnd { from.start = c }
                    guard let sp = PlanParser.span(p, clock: from) else {
                        note(e == "eod" ? "Your finish time has already gone by" : "\(clockLabel(e)) has already gone by")
                        return true
                    }
                    p.start = sp.start; p.minutes = sp.minutes
                }
                if let s = p.start.flatMap(PlanClock.minutes), let m = p.minutes { chainEnd = s + m }
                // "I think I should study more": a remark, not a task.
                if PlanParser.has(#"^(?:i|i'?m|im|i'?ve|we|you|it'?s|that'?s|there'?s)\b"#, p.task) || p.task.contains("?") {
                    if !lenient { return false }
                    note("Not sure what to change. Try \u{201C}essay 30 at 3\u{201D}, \u{201C}done essay\u{201D} or \u{201C}push essay to tomorrow\u{201D}")
                    return true
                }
                if !lenient && p.task.split(separator: " ").count > 6 { return false }
                if new {   // "also call dentist at 5" with Call dentist on the plan: its new time
                    if p.start != nil || p.minutes != nil, let t = items.first(where: { !$0.isDone && plain($0.task) == plain(p.task) }) {
                        if let s = p.start { op("move", t, time: s) }
                        if let m = p.minutes { op("resize", t, minutes: m) }
                    } else { add(p) }
                    return true
                }
                switch lookup(p.task, in: items, where: { !$0.isDone }) {
                case .one(let i):
                    let t = items[i], exact = plain(t.task) == plain(p.task)
                    if let s = p.start {
                        op("move", t, time: s)
                        if let m = p.minutes { op("resize", t, minutes: m) }
                    } else if let d = p.due.flatMap(PlanClock.minutes) {   // "essay before 5": next, unless it already is
                        if let m = p.minutes { op("resize", t, minutes: m) }
                        if let s = PlanClock.minutes(t.start ?? ""), s + (p.minutes ?? t.left) <= d { note("\(t.task) already ends by \(clockLabel(PlanClock.hhmm(d)))") }
                        else { op("first", t) }
                    } else if let m = p.minutes {   // "essay 30 min" with only Essay draft on the plan: its length
                        op("resize", t, minutes: m)
                    }
                    // Its name again: it's there already. (The small model adds a second one, so it isn't asked.)
                    else if exact { note("\(t.task) is already on the plan") }
                    else { note("\(t.task) is already on the plan. \u{201C}add \(p.task)\u{201D} makes another") }
                case .many(let ix):
                    if !lenient { return false }
                    if p.start != nil { note("Which one: \(orList(ix.map { items[$0].task }))?") } else { add(p) }
                case .none:
                    add(p)
                }
                return true
            }
            for c in PlanParser.command(piece, clock: clock) {
                switch c {
                case .chatter:
                    continue
                case .say(let s):
                    note(s)
                case .ask:
                    guard lenient else { return nil }
                    note("Planning by priority needs the AI planner (today and tomorrow). Say the order instead, like \u{201C}essay first\u{201D}")
                case .startFrom(let t):
                    ops.append(PlanOp(action: "free", time: t, parsed: true))
                case .catchUp:
                    ops.append(PlanOp(action: "catch_up", parsed: true))
                case .shiftAll(let m):
                    ops.append(PlanOp(action: "shift_all", minutes: m, parsed: true))
                case .restTomorrow:
                    if today { ops.append(PlanOp(action: "rest_tomorrow", parsed: true)) } else { note("Switch to Today to move what's left to tomorrow") }
                case .done(let q):
                    let r = resolve(q)
                    if let t = r.todo { op("done", t) } else { guard stuck(r) else { return nil } }
                case .notDone(let q):
                    let r = resolve(q, "done")
                    if let t = r.todo { op("not_done", t) } else { guard stuck(r) else { return nil } }
                case .remove(let q):
                    let r = resolve(q, "any")
                    if let t = r.todo { op("remove", t) } else { guard stuck(r) else { return nil } }
                case .move(let q, let s):
                    let r = resolve(q)
                    if let t = r.todo { op("move", t, time: s) } else { guard stuck(r) else { return nil } }
                case .tomorrow(let q, let s):
                    guard today else { note("Switch to Today to move sessions to tomorrow"); continue }
                    let r = resolve(q)
                    if let t = r.todo { op("tomorrow", t, time: s ?? "") } else { guard stuck(r) else { return nil } }
                case .later(let p):
                    guard today else { guard addTask(p, new: false) else { return nil }; continue }
                    switch lookup(p.task, in: items, current: current, where: { !$0.isDone }) {
                    case .one(let i): op("tomorrow", items[i], minutes: p.minutes ?? 0, time: p.start ?? "")
                    case .none: add(p, "add_tomorrow")
                    case .many(let ix):
                        guard lenient else { return nil }
                        note("Which one: \(orList(ix.map { items[$0].task }))?")
                    }
                case .resize(let q, let m), .extend(let q, let m), .shift(let q, let m):
                    let action: String
                    switch c { case .resize: action = "resize"; case .extend: action = "extend"; default: action = "shift" }
                    let r = resolve(q)
                    if let t = r.todo { op(action, t, minutes: m) } else { guard stuck(r) else { return nil } }
                case .first(let q), .last(let q):
                    let action: String
                    if case .first = c { action = "first" } else { action = "last" }
                    let r = resolve(q)
                    if let t = r.todo { op(action, t) }
                    else if !r.sure, case .none = lookup(q, in: items, current: current) { placeNew(q, action) }
                    else { guard stuck(r) else { return nil } }
                case .before(let x, let y), .after(let x, let y):
                    let action: String
                    if case .before = c { action = "before" } else { action = "after" }
                    let rx = resolve(x), ry = resolve(y)
                    if let a = rx.todo, let b = ry.todo { op(action, a, other: b) }
                    else if let a = rx.todo, ry.todo == nil, let p = PlanParser.parseOne(y, clock: clock), let s = p.start.flatMap(PlanClock.minutes) {
                        // "do the essay after my 3-4:30 class": once it ends (an hour if it didn't say); "before": done by its start
                        if action == "after" { op("move", a, time: PlanClock.hhmm(s + (p.minutes ?? 60))) }
                        else if let now = clock.now, (s - a.left) / 5 * 5 < now { op("first", a) }
                        else { op("move", a, time: PlanClock.hhmm((s - a.left) / 5 * 5)) }
                    }
                    else if let b = ry.todo, !rx.sure, case .none = lookup(x, in: items, current: current) { placeNew(x, action, other: b) }
                    else if rx.todo == nil, !lenient { return nil }
                    else if rx.todo == nil { guard stuck(rx) else { return nil } }
                    else if lenient || ry.sure { note(ry.why) }   // "laundry after gym" with no gym: not a new task
                    else { return nil }
                case .swap(let x, let y):
                    let rx = resolve(x), ry = resolve(y)
                    if let a = rx.todo, let b = ry.todo { op("swap", a, other: b) }
                    else { guard stuck(rx.todo == nil ? rx : ry) else { return nil } }
                case .add(let p):
                    guard addTask(p, new: false) else { return nil }
                case .addNew(let p):
                    guard addTask(p, new: true) else { return nil }
                }
            }
        }
        return ops
    }

    // MARK: the model's edits

    /// Fixes the model's slips using their own words: "tomorrow" means tomorrow; "after" a time range ("class 3-4:30")
    /// means its end; "before"/"after" between the two items they named, the one named first moving; a single time they
    /// said beats the model's; a move without a time is "last" or "first" if they said so (else dropped); and an added
    /// task only gets a time if they gave one.
    static func repair(_ ops: [PlanOp], text: String, items: [Todo], clock: PlanClock = PlanClock(now: nil)) -> [PlanOp] {
        let lower = text.lowercased()
        let said = PlanParser.parseOne(text, clock: clock)?.start
        let named = mentioned(text, in: items)
        let relation = lower.range(of: #"\b(before|after)\b"#, options: .regularExpression).map { String(lower[$0]) }
        let tomorrow = PlanParser.has(#"\b(?:tomorrow|tmrw|tmr)\b"#, lower) && !PlanParser.has(#"\b(?:remove|delete|drop|cancel)\b"#, lower)
        var rangeEnd: String?
        if let r = lower.range(of: #"\d{1,2}(?::\d{2})?\s*(?:am|pm)?\s*(?:-|–|to|until|till)\s*\d{1,2}(?::\d{2})?\s*(?:am|pm)?"#, options: .regularExpression),
           let p = PlanParser.parseOne("x " + lower[r], clock: clock), let s = p.start.flatMap(PlanClock.minutes), let m = p.minutes {
            rangeEnd = PlanClock.hhmm(s + m)
        }
        // The small model picks a plan item that's close to what they said ("done lecture 8" → Lecture 7, "done physics" →
        // Stats): an edit to a plan item has to be about one they named, by a word of it and by its number.
        let saidNumbers = nameNumbers(text)
        let pronoun = PlanParser.has(#"\b(?:it|this|that|these|those|them)\b"#, lower)
        func about(_ name: String) -> Bool {
            // The item apply would pick (see apply's `index`); none: apply skips it anyway.
            guard let t = items.first(where: { $0.task.caseInsensitiveCompare(name) == .orderedSame }) ?? find(name, in: items).map({ items[$0] }) else { return true }
            let nums = Set(words(t.task).filter { $0.allSatisfy(\.isNumber) })
            if !nums.isEmpty, !saidNumbers.isEmpty { return !nums.isDisjoint(with: saidNumbers) }   // "done 3500": its number is enough
            return pronoun || !mentioned(text, in: [t]).isEmpty
        }
        var out: [PlanOp] = []
        for op in ops {
            var o = op
            if ["done", "not_done", "remove", "move", "resize", "tomorrow", "first", "last"].contains(o.action), !about(o.item) { continue }
            if ["before", "after", "swap"].contains(o.action), !about(o.item) && !about(o.other) { continue }
            if ["move", "first", "last", "remove"].contains(o.action), tomorrow {
                o.action = "tomorrow"; o.time = ""
            } else if o.action == "tomorrow" {
                if PlanParser.parseOne(text)?.start == nil { o.time = "" }
            } else if o.action == "move", relation == "after", let end = rangeEnd {
                o.time = end
            } else if ["move", "first", "last"].contains(o.action), let rel = relation, named.count == 2 {
                o.action = rel; o.item = items[named[0]].task; o.other = items[named[1]].task
            } else if o.action == "move", let t = said {
                o.time = t
            } else if o.action == "move", time(o.time, clock: clock, text: text) == nil {
                if PlanParser.has(#"\b(?:last|end|later)\b"#, lower) { o.action = "last" }
                else if PlanParser.has(#"\b(?:first|next|front|start|now)\b"#, lower) { o.action = "first" }
                else { continue }
            } else if o.action == "free" {
                if let t = said { o.time = t } else if time(o.time, clock: clock, text: text) == nil { continue }
            }
            // The small model mixes up which item moves. With exactly two plan items named, the one said first moves,
            // and the word they used decides which side.
            if ["before", "after", "swap"].contains(o.action), named.count == 2 {
                o.item = items[named[0]].task; o.other = items[named[1]].task
                if o.action != "swap", let r = relation { o.action = r }
            }
            if o.action == "add", said == nil { o.time = "" }   // it makes up times
            if !out.contains(o) { out.append(o) }
        }
        return out
    }

    /// Numbers in what they said that name things ("lecture 8", "pset 4"), not times or lengths ("at 5", "30 min").
    static func nameNumbers(_ text: String) -> Set<String> {
        var t = PlanParser.normalized(text.lowercased())
        for p in [#"\d+(?:\.\d+)?\s*(?:m|min|mins|minutes?|h|hr|hrs|hours?)\b"#, #"\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)"#, #"\d{1,2}:\d{2}"#,
                  #"\b(?:at|to|by|until|till|til|from|@|around|for|back|later|earlier|another|extra|more|in|before|after)\s+\d+"#,
                  #"\d+\s*(?:-|–)\s*\d+"#] {
            t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        return Set(words(t).filter { $0.allSatisfy(\.isNumber) })
    }

    // MARK: applying

    /// The edits applied to the day's `items`, in order. Times are left for Engine.applyEdits to redo (see Outcome);
    /// `keep` is the running session, which none of this moves.
    static func apply(_ ops: [PlanOp], to items: [Todo], list: [ListTask], text: String = "", clock: PlanClock = PlanClock(now: nil),
                      keep: String? = nil, newId: () -> String = Todo.newId) -> Outcome {
        var out = Outcome(items: items)
        if !ops.contains(where: \.parsed), isQuestion(text) { return out }   // the model, answering a question: nothing changes
        func startMin(_ t: Todo) -> Int? { out.placeholders.contains(t.id) ? nil : PlanClock.minutes(t.start ?? "") }
        /// The plan item an edit means: the one the plan box settled on, else by name (an open one first, or a done one).
        func index(_ id: String, _ name: String, open: Bool = true) -> Int? {
            if !id.isEmpty { return out.items.firstIndex { $0.id == id } }
            return find(name, in: out.items, current: keep, where: { $0.isDone != open }) ?? find(name, in: out.items, current: keep)
        }
        func when(_ op: PlanOp) -> String? {
            op.parsed ? (PlanClock.minutes(op.time) != nil ? op.time : nil) : time(op.time, clock: clock, text: text)
        }
        /// Its slot frees up for the sessions queued behind it (the first such slot).
        func release(_ t: Todo) {
            guard out.freed == nil, !t.isDone, t.id != keep, t.source == nil, let s = startMin(t) else { return }
            out.freed = (s, s + t.left)
        }
        /// Untimed: "00:00", so the timing places it (see Outcome.placeholders).
        func hold(_ t: Todo) -> Todo {
            guard (t.start ?? "").isEmpty else { return t }
            var h = t; h.start = "00:00"; out.placeholders.insert(t.id)
            return h
        }
        func say(_ s: String) { out.notes.append(s) }
        /// The running session stays where it is.
        func running(_ t: Todo) -> Bool {
            guard t.id == keep else { return false }
            say("\(t.task) is running now"); return true
        }
        /// "Essay is already done": edits that move or resize a session skip finished ones.
        func finished(_ t: Todo) -> Bool {
            guard t.isDone else { return false }
            say("\(t.task) is already done"); return true
        }
        func label(_ s: String) -> String { clockLabel(s).isEmpty ? s : clockLabel(s) }
        /// Times sessions were moved to in this batch, and the first one there: "push essay, leetcode to 6" queues them.
        var movedAt: [String: String] = [:]

        for op in ops.prefix(30) {
            switch op.action {
            case "done", "not_done", "undo":
                let done = op.action == "done"
                guard let i = index(op.id, op.item, open: done) else { continue }
                guard out.items[i].isDone != done else { say(done ? "\(out.items[i].task) is already done" : "\(out.items[i].task) isn't done yet"); continue }
                if done { release(out.items[i]) }
                out.items[i].done = done
                out.changed = true; out.retime = out.retime || done
                say((done ? "Done: " : "Not done: ") + out.items[i].task)
            case "remove":
                guard let i = index(op.id, op.item) else { continue }
                release(out.items[i])
                say("Removed " + out.items[i].task)
                out.items.remove(at: i); out.changed = true; out.retime = true
            case "tomorrow":
                guard let i = index(op.id, op.item), !finished(out.items[i]), !running(out.items[i]) else { continue }
                release(out.items[i])
                var t = out.items.remove(at: i)
                let at = op.parsed ? when(op) : PlanParser.time(op.time)
                t.start = at ?? ""; t.pinned = at == nil ? nil : true; t.auto = nil
                if t.source == "calendar" { t.source = nil; t.ref = nil }
                if op.minutes >= 5 { t.minutes = min(op.minutes, 480) + (t.spent ?? 0); t.full = nil }
                out.toTomorrow.append(t); out.changed = true; out.retime = true
                say(t.task + " → tomorrow" + (at.map { " " + label($0) } ?? ""))
            case "add_tomorrow":
                let name = op.item.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                let at = op.parsed ? when(op) : PlanParser.time(op.time)
                let lt = findList(name, in: list)
                if let lt, op.minutes == 0, at == nil {
                    if !out.fromListTomorrow.contains(lt) { out.fromListTomorrow.append(lt) }
                    out.changed = true; say(lt.title + " → tomorrow"); continue
                }
                let minutes = op.minutes >= 5 ? min(op.minutes, 480) : lt?.sitting ?? Estimate.session(name)
                var nt = Todo(id: newId(), task: lt?.title ?? name, minutes: minutes, start: at ?? "",
                              pinned: at == nil ? nil : true, task_id: lt?.id, effort: lt?.effort)
                nt.sized = op.minutes < 5   // lockin picked the length (sweet-spot sizing can split it)
                out.toTomorrow.append(nt)
                out.changed = true
                say("Added \(lt?.title ?? name) to tomorrow" + (at.map { " at " + label($0) } ?? ""))
            case "rest_tomorrow":
                let moving = out.items.filter { !$0.isDone && $0.source == nil && $0.id != keep }
                guard !moving.isEmpty else { say("Nothing left to move"); continue }
                for var t in moving { t.start = ""; t.pinned = nil; t.auto = nil; out.toTomorrow.append(t) }
                let ids = Set(moving.map(\.id))
                out.items.removeAll { ids.contains($0.id) }
                out.changed = true
                say("Moved \(moving.count) session\(moving.count == 1 ? "" : "s") to tomorrow")
            case "first", "last":
                guard let i = index(op.id, op.item), !finished(out.items[i]), !running(out.items[i]) else { continue }
                var t = hold(out.items.remove(at: i)); t.pinned = nil
                if op.action == "last" { out.items.append(t) }
                else { out.items.insert(t, at: out.items.firstIndex { !$0.isDone && $0.id != keep } ?? out.items.count) }
                out.retime = true; out.pack = true; out.changed = true
                say("\(t.task) \(op.action == "last" ? "last" : "next")")
            case "move":
                guard let i = index(op.id, op.item), !finished(out.items[i]), !running(out.items[i]), let s = when(op),
                      let m = PlanClock.minutes(s) else { continue }
                if let now = clock.now, m < now - 15 {   // gone by: it's next instead
                    var t = hold(out.items.remove(at: i)); t.pinned = nil
                    out.items.insert(t, at: out.items.firstIndex { !$0.isDone && $0.id != keep } ?? out.items.count)
                    out.retime = true; out.pack = true; out.changed = true
                    say("\(t.task) next (\(label(s)) has gone by)")
                    continue
                }
                if let first = movedAt[s] {   // a second one to the same time: right after the first
                    out.items[i].start = s; out.items[i].pinned = nil; out.items[i].auto = nil
                    out.placeholders.remove(out.items[i].id)
                    out.retime = true; out.changed = true
                    say("\(out.items[i].task) after \(first)")
                    continue
                }
                movedAt[s] = out.items[i].task
                // Its old slot stays free: moving one session doesn't pull the rest of the day up.
                out.items[i].start = s; out.items[i].pinned = true; out.items[i].auto = nil
                out.placeholders.remove(out.items[i].id)
                out.retime = true; out.changed = true
                say("\(out.items[i].task) → \(label(s))")
            case "resize", "extend":
                guard let i = index(op.id, op.item), !finished(out.items[i]) else { continue }
                let t = out.items[i]
                guard op.action == "extend" || op.minutes >= 5 else { continue }
                let m = min(max(op.action == "resize" ? op.minutes : t.left + op.minutes, 5), 480)
                guard m != t.left else { say("\(t.task) is already \(m) min"); continue }
                if m < t.left, t.id != keep, out.freed == nil, let s = startMin(t) { out.freed = (s + m, s + t.left) }
                out.items[i].minutes = m + (t.spent ?? 0); out.items[i].auto = nil; out.items[i].full = nil
                out.retime = true; out.changed = true
                say("\(t.task): \(m) min")
            case "shift":
                guard let i = index(op.id, op.item), !finished(out.items[i]), !running(out.items[i]) else { continue }
                guard let s = startMin(out.items[i]) else { say("\(out.items[i].task) has no time yet. Say when, like \u{201C}\(out.items[i].task) at 3\u{201D}"); continue }
                let n = clock.now != nil ? max(s + op.minutes, clock.start) : s + op.minutes
                guard n != s else { continue }
                out.items[i].start = PlanClock.hhmm(n); out.items[i].pinned = true; out.items[i].auto = nil
                out.retime = true; out.changed = true
                say("\(out.items[i].task) → \(label(PlanClock.hhmm(n)))")
            case "shift_all":
                var moved = 0
                for i in out.items.indices where !out.items[i].isDone && out.items[i].source == nil && out.items[i].id != keep {
                    guard let s = startMin(out.items[i]) else { continue }
                    let n = clock.now != nil ? max(s + op.minutes, clock.start) : max(s + op.minutes, 0)
                    if n != s { out.items[i].start = PlanClock.hhmm(n); out.items[i].pinned = nil; moved += 1 }
                }
                guard moved > 0 else { say("Nothing left on the plan has a time"); continue }
                out.retime = true; out.changed = true
                say("Moved \(moved) session\(moved == 1 ? "" : "s") \(fmtMinutes(abs(op.minutes))) \(op.minutes > 0 ? "later" : "earlier")")
            case "swap":
                guard let i = index(op.id, op.item), let j = index(op.otherId, op.other), i != j,
                      !finished(out.items[i]), !finished(out.items[j]), !running(out.items[i]), !running(out.items[j]) else { continue }
                var a = hold(out.items[i]), b = hold(out.items[j])
                a.pinned = nil; b.pinned = nil
                out.items[i] = b; out.items[j] = a
                out.retime = true; out.pack = true; out.changed = true
                say("Swapped \(a.task) and \(b.task)")
            case "before", "after":
                guard let i = index(op.id, op.item), let j0 = index(op.otherId, op.other), i != j0,
                      !finished(out.items[i]), !running(out.items[i]) else { continue }
                let otherId = out.items[j0].id, otherName = out.items[j0].task
                var t = hold(out.items.remove(at: i)); t.pinned = nil
                guard let j = out.items.firstIndex(where: { $0.id == otherId }) else { continue }
                if !out.items[j].isDone && out.items[j].id != keep { let h = hold(out.items[j]); out.items[j] = h }
                out.items.insert(t, at: op.action == "before" ? j : j + 1)
                out.retime = true; out.pack = true; out.changed = true
                say("\(t.task) \(op.action) \(otherName)")
            case "add", "list":
                var p: ParsedTask
                if op.parsed {
                    p = ParsedTask(task: op.item, minutes: op.minutes > 0 ? op.minutes : nil, start: op.time.isEmpty ? nil : op.time)
                } else {
                    // What the model wrote often still carries the length and time ("gym 45 at 6pm"): read it like typing.
                    p = PlanParser.parseOne(op.item, clock: clock) ?? ParsedTask(task: op.item.trimmingCharacters(in: .whitespaces))
                    if p.end != nil, let sp = PlanParser.span(p, clock: clock) { p.start = sp.start; p.minutes = sp.minutes }
                    if op.minutes >= 5 { p.minutes = min(op.minutes, 480) }
                    if let t = time(op.time, clock: clock, text: text) { p.start = t }
                }
                let name = p.task.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                // "class at 9:30am" said at 2pm: the next open slot, saying why.
                var gone = ""
                if let s = p.start, let m = PlanClock.minutes(s), let now = clock.now, m < now - 15 { gone = label(s); p.start = nil }
                // A task already on the to-do list goes on the plan from there (keeping its deadline and progress).
                let lt = findList(name, in: list)
                if let lt, p.minutes == nil, p.start == nil {
                    if !out.fromList.contains(lt) { out.fromList.append(lt); out.changed = true; say("Added " + lt.title) }
                    continue
                }
                let title = lt?.title ?? name
                if out.items.contains(where: { !$0.isDone && plain($0.task) == plain(title) }) { say("\(title) is already on the plan"); continue }
                let minutes = p.minutes.map { min(max($0, 5), 480) } ?? lt?.sitting ?? Estimate.session(name)
                var t = Todo(id: newId(), task: title, minutes: minutes, start: p.start ?? "", task_id: lt?.id, effort: lt?.effort)
                t.sized = p.minutes == nil && p.end == nil   // you typed a length (or "until"): it stays whole
                if p.start != nil { t.pinned = true } else { t = hold(t); out.untimed.append(t.id) }
                if p.start == nil, let d = PlanClock.minutes(op.due) {   // "before lunch" said at 2pm: just the next open slot
                    if let now = clock.now, d < now - 15 { gone = label(op.due) } else { out.due[t.id] = d }
                }
                out.items.append(t); out.retime = true; out.changed = true
                say("Added " + title + (p.start.map { " at " + label($0) } ?? "")
                    + (out.due[t.id].map { " (by \(label(PlanClock.hhmm($0))))" } ?? "")
                    + (gone.isEmpty ? "" : " (\(gone) has gone by, so it's in the next open slot)"))
            case "free":
                guard var s = when(op) else { continue }
                var fromNow = false   // "free at 9am" said at 2pm: from now
                if let now = clock.now, let m = PlanClock.minutes(s), m < now - 15 { s = PlanClock.hhmm(clock.start); fromNow = true }
                out.freeAt = s; out.retime = true; out.changed = true
                say(fromNow ? "Re-timed from now" : "Re-timed from \(label(s))")
            case "catch_up":
                // "Running late": what should have started already starts now, and whatever it runs into moves along. Later
                // sessions aren't pulled earlier.
                let behind = out.items.filter { t in
                    guard !t.isDone, t.source == nil, t.id != keep, let s = startMin(t), let now = clock.now else { return false }
                    return s < now
                }
                guard !behind.isEmpty else { say("Nothing's behind"); continue }
                out.retime = true; out.changed = true
                say("Re-timed \(behind.count) late session\(behind.count == 1 ? "" : "s") from now")
            case "prioritize":
                if !out.prioritize { out.prioritize = true; out.changed = true; say("Hardest and most urgent first") }
            case "note":
                if !op.item.isEmpty, !out.notes.contains(op.item) { say(op.item) }
            default:
                continue
            }
        }
        return out
    }

    // MARK: timing

    /// The day's times redone after edits, the way it's always timed (TodoDoc.retimed): a time you gave stays, new
    /// sessions without one go in the soonest gap that fits (`untimed`), a new order runs the open sessions one after
    /// another from the first of them (`pack`), "free at 8" starts what's left then, and a session that's done, gone or
    /// shorter lets the ones queued behind it move up (`freed`). `anchor` is when the next session can start (today:
    /// now, or after the running one). Also how many sessions that needed a time got none (no room left).
    /// `prime` (prime-time placement): your best hours today; a new hard or often-missed session (PrimeTime.wants)
    /// goes in the soonest gap inside them while they're still ahead, else the soonest gap as usual.
    static func timed(_ o: Outcome, anchor: Date, now: Date, busy: [(Date, Date)], end: Date, keep: String?, day: Date,
                      breakAfter: (Int) -> Int, prime: (start: Date, end: Date)? = nil) -> (items: [Todo], unplaced: Int) {
        var items = o.items, holders = o.placeholders, unplaced = 0
        let pack = o.pack || o.freeAt != nil
        var from = anchor
        if let f = o.freeAt, let at = parsePlanTime(f, day: day) {
            from = max(anchor, at)
            for i in items.indices where !items[i].isDone && items[i].source == nil && items[i].id != keep {
                items[i].pinned = nil
                if (items[i].start ?? "").isEmpty { items[i].start = "00:00"; holders.insert(items[i].id) }
            }
        } else if pack {
            let starts = items.filter { !$0.isDone && $0.source == nil && !($0.pinned ?? false) && $0.id != keep && !holders.contains($0.id) }
                .compactMap { parsePlanTime($0.start ?? "", day: day) }
            from = max(anchor, starts.min() ?? anchor)
        } else {
            var after = anchor   // in the order they were said: each one after the one before
            for id in o.untimed {
                guard let i = items.firstIndex(where: { $0.id == id }) else { continue }
                holders.remove(id)
                let len = items[i].left
                var s: String?, primed = false
                if let p = prime, p.start > after, PrimeTime.wants(items[i]),
                   let x = soonest(len, among: items, skip: holders.union([id]), from: p.start, busy: busy, end: end, day: day, breakAfter: breakAfter),
                   let at = parsePlanTime(x, day: day), at < p.end {
                    s = x; primed = true
                }
                if s == nil { s = soonest(len, among: items, skip: holders.union([id]), from: after, busy: busy, end: end, day: day, breakAfter: breakAfter) }
                // "physics by 5" with no gap before then: the soonest spot clear of the calendar and of times you set; the
                // sessions there move along.
                if let d = o.due[id], let due = parsePlanTime(PlanClock.hhmm(d), day: day),
                   (s.flatMap { parsePlanTime($0, day: day) }.map { $0.addingTimeInterval(Double(len) * 60) > due } ?? true),
                   let early = soonest(len, among: items.filter { $0.source != nil || ($0.pinned ?? false) }, skip: holders.union([id]),
                                       from: anchor, busy: busy, end: end, day: day, breakAfter: breakAfter) {
                    s = early; items[i].pinned = true
                }
                if let s, let at = parsePlanTime(s, day: day) {
                    items[i].start = s
                    if !primed { after = at.addingTimeInterval(Double(len + breakAfter(len)) * 60) }   // the next one still takes the soonest gap
                } else { items[i].start = ""; unplaced += 1 }
            }
            items = TodoDoc.sorted(items)   // timed in the order of their times
        }
        let freed = o.freed.flatMap { f -> (start: Date, end: Date)? in
            guard let a = parsePlanTime(PlanClock.hhmm(f.start), day: day), let b = parsePlanTime(PlanClock.hhmm(f.end), day: day) else { return nil }
            return (a, b)
        }
        items = TodoDoc.retimed(items, from: from, busy: busy, dayEnd: end, now: now, freed: freed, keep: keep, breakAfter: breakAfter, pack: pack)
        for i in items.indices where holders.contains(items[i].id) {   // a placeholder that didn't get a time: any time
            if items[i].start == "00:00" { items[i].start = "" }
            if (items[i].start ?? "").isEmpty && !items[i].isDone { unplaced += 1 }
        }
        return (items, unplaced)
    }

    /// The soonest start ("HH:MM") from `from`, on 5-minute marks, for a session `minutes` long and its break: clear of
    /// `busy` (the calendar, your breaks) and of the day's timed sessions and their breaks (`skip` aside), done by `end`.
    /// Nil when it doesn't fit.
    static func soonest(_ minutes: Int, among items: [Todo], skip: Set<String>, from: Date, busy: [(Date, Date)], end: Date, day: Date,
                        breakAfter: (Int) -> Int) -> String? {
        let taken = busy + items.filter { !$0.isDone && !skip.contains($0.id) }.compactMap { t -> (Date, Date)? in
            parsePlanTime(t.start ?? "", day: day).map { ($0, $0.addingTimeInterval(Double(t.left + breakAfter(t.left)) * 60)) }
        }
        func roundUp(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 300).rounded(.up) * 300) }
        let len = Double(minutes) * 60, gap = Double(breakAfter(minutes)) * 60
        var s = roundUp(from)
        while s.addingTimeInterval(len) <= end {
            guard let hit = taken.filter({ s < $0.1 && s.addingTimeInterval(len + gap) > $0.0 }).max(by: { $0.1 < $1.1 }) else { return hhmm(s) }
            s = roundUp(hit.1)
        }
        return nil
    }

    /// The model's JSON answer as edits and a reply.
    static func parse(_ json: String) -> (ops: [PlanOp], reply: String) {
        let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        let ops = (obj["edits"] as? [[String: Any]] ?? []).map { e in
            PlanOp(action: (e["action"] as? String ?? "none").lowercased(),
                   item: String((e["item"] as? String ?? (e["item"] as? Int).map(String.init) ?? "").prefix(120)),
                   other: e["other"] as? String ?? (e["other"] as? Int).map(String.init) ?? "",
                   minutes: e["minutes"] as? Int ?? Int(e["minutes"] as? Double ?? 0),
                   time: e["time"] as? String ?? "")
        }
        let reply = (obj["reply"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (ops, String(reply.prefix(200)))
    }
}
