import Foundation

/// A task typed into the plan box: what it is, how long, and when (24h "HH:MM"), if you said.
struct ParsedTask: Equatable {
    var task: String
    var minutes: Int?
    var start: String?
    /// "until 6pm": when it ends ("HH:MM"), or "eod" for "until the end of the day". With no start, it starts now.
    var end: String? = nil
    /// "by 5", "before 5pm": done by then ("HH:MM"). Only when it has no start.
    var due: String? = nil
}

/// The plan day's clock, in minutes from its midnight. The plan day runs to 4am, so past midnight keeps counting
/// (00:30 is 1470). `now` is nil for a later day, where nothing has gone by yet.
struct PlanClock: Equatable {
    var now: Int?
    /// Where a block that didn't say when it starts begins ("until 6pm"): now rounded up to 5 minutes, else the day's start.
    var start: Int
    /// When work stops: "until the end of the day" runs to here.
    var end: Int
    /// The plan day's boundary (Stats.dayStartsAt): 1am belongs to the night before.
    static let dayStartsAt = 4
    /// The last minute of the plan day (4am the next morning).
    static let last = (24 + dayStartsAt) * 60

    init(now: Int?, start: Int? = nil, end: Int = 23 * 60 + 30) {
        self.now = now
        self.start = start ?? now.map(PlanClock.roundUp) ?? 8 * 60
        self.end = end
    }
    static func roundUp(_ m: Int) -> Int { (m + 4) / 5 * 5 }
    /// Minutes into the plan day of "HH:MM": "01:30" is that night (1530).
    static func minutes(_ hm: String) -> Int? {
        let p = hm.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, (0...23).contains(p[0]), (0...59).contains(p[1]) else { return nil }
        return p[0] * 60 + p[1] + (p[0] < dayStartsAt ? 1440 : 0)
    }
    /// Minutes into the plan day of a moment.
    static func minutes(of d: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        let h = c.hour ?? 0
        return h * 60 + (c.minute ?? 0) + (h < dayStartsAt ? 1440 : 0)
    }
    /// "HH:MM" of minutes into the plan day.
    static func hhmm(_ m: Int) -> String { let m = ((m % 1440) + 1440) % 1440; return String(format: "%02d:%02d", m / 60, m % 60) }
}

/// Turns plain English into tasks, no AI involved:
///   "leetcode 45, co-op web ui 90 at 2pm, essay intro 30m @ 9:15", "an hour of physics then stats until 6"
/// A length is "45", "45m", "45 min", "1.5h", "1h30", "2 hours", "an hour and a half" or "20-30 min" (the longer); a time
/// is "at 2", "at 2:30pm", "@ 14:00", "9:15am", "3pm", "noon", "after lunch", "now" or "in 20 min"; a span is "from 2 to
/// 5", "3pm-6pm", "between 2 and 4", "from now to 5", "until 6" or "till the end of the day". A bare hour means the
/// afternoon for 1-7 and noon for 12; given the clock, one that's already gone by means the other half of the day ("at 9"
/// said at 2pm is 9pm; after 6pm "at 1" is 1am). Pure Foundation, so tests compile it on its own.
enum PlanParser {
    static func parse(_ text: String, clock: PlanClock? = nil) -> [ParsedTask] {
        pieces(text).compactMap { parseOne($0, clock: clock) }
    }

    // MARK: splitting

    /// One task (or edit) per piece. New lines, semicolons and bullets always split; so do commas and "then". "And"
    /// splits when a half before the last carries a length or time ("leetcode 45 and stats"), every half does, the next
    /// half is an edit of its own ("done essay and add physics 45"), it ends a list of names ("physics, chem and bio"), it
    /// follows "add" (`force`: "add laundry and call mom") or
    /// it's a to-do sentence ("I need to do laundry and call mom"); not inside a name ("research and development 30"),
    /// not in "between 2 and 4", and not after an edit that takes several ("remove essay and leetcode"). A piece that's
    /// only a length ("about 2 hours", "45") belongs to the one before, and a bare name after "done X," is one more done.
    static func pieces(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.components(separatedBy: CharacterSet(charactersIn: "\n;•")) {
            var line = replace(raw, #"\s+[+|/]\s+"#, with: ", ")   // "physics 45 + chem 30", "a / b", "a | b"
            if has(#"^\s*1\)\s"#, line) { line = replace(line, #"\s+\d{1,2}\)\s+"#, with: ", ") }   // "1) physics 2) chem"
            line = replace(line, #"(?i)^\s*first(?:ly)?,?\s+(?=.+?\s(?:then|and\s+then|after\s+that)\s)"#, with: "")   // "first physics then chem"
            var commas = normalized(line).components(separatedBy: ",")
            if commas.count > 1, sharesTarget(commas) { commas = [commas.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " and ")] }
            for (ci, chunk) in commas.enumerated() {
                for (pi, raw) in split(chunk, #"(?i)\s+(?:and\s+then|&\s*then|then|after\s+that)\s+"#).enumerated() {
                    let part = replace(raw, #"(?i)^(?:(?:and|&)\s+)?(?:(?:then|after\s+that|afterwards)[,\s]+)?"#, with: "").trimmingCharacters(in: .whitespaces)
                    guard part.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                    if let last = out.last, onlyLength(part) { out[out.count - 1] = last + " " + part; continue }
                    if let last = out.last, ci > 0, pi == 0, listVerb(last), bareName(part) { out[out.count - 1] = last + " and " + part; continue }
                    for h in splitAnd(part, endsList: commas.count > 1 && ci == commas.count - 1) { out += splitLengths(h) }
                }
            }
        }
        return out
    }

    static func splitAnd(_ part: String, endsList: Bool, force: Bool = false) -> [String] {
        if has(#"\bbetween\s+\S+\s+(?:and|&)\s+"#, part) { return [part] }
        let halves = split(part, #"(?i)\s+(?:and|&)\s+"#)
        guard halves.count > 1 else { return [part] }
        let edits = halves.dropFirst().map(startsEdit)
        var out: [String]
        if edits.contains(true) {   // "done essay and add physics 45": split where an edit starts
            out = [halves[0]]
            for (i, h) in halves.dropFirst().enumerated() { if edits[i] { out.append(h) } else { out[out.count - 1] += " and " + h } }
        } else if takesList(halves[0]) {
            return [part]
        } else {
            let todo = has(#"^\s*(?:i\s+)?(?:need to|have to|want to|gotta|got to|should|must)\s"#, halves[0])
            let timed = halves.map(isTimed)
            guard force || todo || timed.dropLast().contains(true) || !timed.contains(false) || (endsList && !timed.contains(true)) else { return [part] }
            out = halves
        }
        // "2 hours and 15 min" isn't two tasks: a half that's only a length goes back on the one before.
        var merged: [String] = []
        for h in out { if let last = merged.last, onlyLength(h) { merged[merged.count - 1] = last + " and " + h } else { merged.append(h) } }
        return merged
    }
    private static func isTimed(_ s: String) -> Bool {
        guard let p = parseOne(s) else { return false }
        return p.minutes != nil || p.start != nil || p.end != nil
    }
    /// An edit that takes more names after a comma: "done essay, stats".
    private static func listVerb(_ s: String) -> Bool {
        has(#"^\s*(?:i\s+)?(?:just\s+|already\s+)?(?:done|did|finished|completed|remove|delete|drop(?!\s+(?:off|by)\b)|cancel|scrap|skip|undo|unmark|mark)\b"#, s)
    }
    /// An edit that keeps "and" between its names: "remove essay and leetcode", "push essay and stats to tomorrow".
    private static func takesList(_ s: String) -> Bool {
        listVerb(s) || has(#"^\s*(?:move|push|bump|reschedule|shift|swap|switch)\b"#, s)
    }
    /// The start of an edit of its own, after "and".
    private static func startsEdit(_ s: String) -> Bool {
        has(#"^\s*(?:add|also|plus|remove|delete|drop|cancel|scrap|done|did|finished|move|push|bump|undo|skip|mark|make|put)\b"#, s)
    }
    /// Just a name: no length or time, a few words, not an edit.
    private static func bareName(_ s: String) -> Bool {
        guard let p = parseOne(s), p.minutes == nil, p.start == nil, p.end == nil else { return false }
        return s.split(separator: " ").count <= 6 && !startsEdit(s) && !takesList(s)
    }
    /// "push essay, leetcode to tomorrow": a move or push naming a few things before one target (said once, at the end).
    private static func sharesTarget(_ chunks: [String]) -> Bool {
        let c = chunks.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let m = firstMatch(#"(?i)^(?:move|push|bump|shift|reschedule|punt|postpone|defer|send)\s+(.+)$"#, in: c[0]), let head = group(m, 1, c[0]),
              !has(#"\b(?:to|at|till|until|for|by|on|from|tomorrow|tmrw|tmr|later|earlier|sooner|first|last|next|back|forward|up)\b|\d"#, head),
              c.dropFirst().dropLast().allSatisfy({ bareName($0) && !has(#"\b(?:to|at|by|then)\b|\d"#, $0) }),
              let tail = c.last, !startsEdit(tail), !has(#"^(?:then|and|also|plus|after)\b"#, tail) else { return false }
        return true
    }
    /// "physics 45 chem 30": two tasks, each with a length, typed without a comma. Only when the number in the middle
    /// reads as a length (10-240 on a 5, or with a unit; not "chapter 15 notes 30" or "math 120 review 30") and the rest
    /// is a task with a length of its own.
    static func splitLengths(_ part: String) -> [String] {
        guard let m = firstMatch(#"(?i)^(.*?([a-z][a-z'’]*))\s+(\d{2,3})(\s*(?:m|min|mins|minutes|h|hr|hrs|hours))?\s+([a-z].*)$"#, in: part),
              let name = group(m, 1, part), let word = group(m, 2, part)?.lowercased(), let n = Int(group(m, 3, part) ?? ""),
              let rest = group(m, 5, part) else { return [part] }
        let unit = group(m, 4, part) != nil
        guard unit || ((10...240).contains(n) && n % 5 == 0), !numberWords.contains(word), !(n >= 100 && subjects.contains(word)),
              unit || !countVerbs.contains(word),   // "practice 20 questions 30", "do 30 pushups 10": a count
              !has(#"^(?:at|@|from|until|till|til|to|for|starting|around|by|before|after|tomorrow|tonight|today|daily|every|in|then|and|or|ish|tops|max|only|more|left|first|last|next|later|now|asap|pm|am|p\.?m|a\.?m|o'?clock|minutes?|mins?|hours?|hrs?|pages?|problems?|questions?|chapters?|exercises?|lectures?|videos?|sections?|slides?|reps?|sets?|cards?|flashcards?|words?|lessons?|units?|episodes?|items?|emails?|tasks?|things?)\b"#, rest),
              let first = parseOne(name + " " + String(n) + (unit ? (group(m, 4, part) ?? "") : "")), first.minutes != nil,
              let second = parseOne(rest), second.minutes != nil else { return [part] }
        return [name + " " + String(n) + (group(m, 4, part) ?? "")] + splitLengths(rest)
    }

    /// "about 2 hours", "for an hour", "45": a length and nothing else.
    static func onlyLength(_ text: String) -> Bool {
        let s = normalized(" " + text + " ")
        if has(#"^\s*~?\s*\d{1,3}\s*(?:ish)?\s*[.!]*\s*$"#, s) { return true }
        guard has(#"\b\d+(?:\.\d+)?\s*(?:h|hr|hrs|hour|hours|m|min|mins|minute|minutes)\b"#, s) else { return false }
        let rest = replace(s, #"(?i)\b\d+(?:\.\d+)?\s*(?:h|hr|hrs|hour|hours|m|min|mins|minute|minutes)\b|\b(?:about|around|roughly|approx|approximately|maybe|for|like|just|another|more|or\s+so|ish|and)\b|~"#, with: " ")
        return rest.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
    }

    /// Spoken lengths as numbers: "an hour and a half" → "90 min", "half an hour" → "30 min", "two hours" → "2 hours",
    /// "2 hours and 15 minutes" → "2h 15 min".
    static func normalized(_ text: String) -> String {
        var s = text
        let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
                       "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "forty-five": 45,
                       "forty five": 45, "fifty": 50, "sixty": 60, "ninety": 90]
        for (word, n) in numbers.sorted(by: { $0.key.count > $1.key.count }) {
            s = replace(s, #"(?i)\b"# + word + #"(\s+and\s+a\s+half)?(?=\s+(?:h|hr|hrs|hour|hours|m|min|mins|minute|minutes)\b)"#, with: "\(n)$1")
        }
        let rules: [(String, String)] = [
            (#"(?i)\bthree\s+quarters?\s+of\s+an?\s+hour\b"#, "45 min"),
            (#"(?i)\b(?:a|one)\s+quarter(?:\s+of)?(?:\s+an?)?\s+(?:hour|hr)\b"#, "15 min"),   // before "an hour"
            (#"(?i)\b(?:an?|one|1)\s+hours?\s+and\s+(?:a\s+)?half\b"#, "90 min"),
            (#"(?i)\b(?:an?\s+)?hour\s+and\s+a\s+half\b"#, "90 min"),
            (#"(?i)\b(?:an?|one)\s+(?:hour|hr)\s+and\s+(\d{1,2})\s*(?:m|min|mins|minute|minutes)\b"#, "1h $1 min"),
            (#"(?i)\b(?:half\s+an?\s+hour|a\s+half\s+hour|half\s+hour|half\s+an\s+hr|half\s+hr)\b"#, "30 min"),
            (#"(?i)\ba\s+couple(?:\s+of)?\s+hours\b"#, "2 hours"),
            (#"(?i)\ba\s+few\s+hours\b"#, "3 hours"),
            (#"(?i)\b(?:an|a|one)\s+(?:hour|hr)\b"#, "60 min"),
            (#"(?i)\b(\d+)\s+and\s+a\s+half(?=\s+(?:h|hr|hrs|hour|hours)\b)"#, "$1.5"),
            (#"(?i)\b(\d{1,2})\s*(?:hours?|hrs?|h)\s+and\s+(\d{1,2})\s*(?:minutes?|mins?|m)\b"#, "$1h $2 min"),
        ]
        for (pattern, with) in rules { s = replace(s, pattern, with: with) }
        let fixes: [(String, String)] = [
            (#"(?<=\d),(?=\d{3}(?!\d))"#, ""),                                               // "1,000 words"
            (#"(?i)(\d),(\d{1,2})\s*(h|hr|hrs|hours?)\b"#, "$1.$2 $3"),                       // "1,5h"
            (#"(?i)(\d)\s*(?:mnis|mni|mns|mintues?|minuets?|minuts?|mintes?|mims)\b"#, "$1 min"),   // typos
            (#"(?i)(\d)\s*(?:hous|hors|horus|hrus)\b"#, "$1 hours"),
            (#"(?i)\b(\d{1,2})\s*o['’]?\s*clock\b"#, "$1:00"),                                 // "4 o'clock"
            (#"(?i)(\bat\s*|@\s*)([01]\d|2[0-3])([0-5]\d)\b"#, "$1$2:$3"),                      // "at 1630"
        ]
        for (pattern, with) in fixes { s = replace(s, pattern, with: with) }
        return s
    }

    // MARK: one task

    /// Numbering words: a number after one is part of the name ("chapter 15", "lecture 30", "blind 75").
    private static let numberWords: Set<String> = ["chapter", "ch", "chap", "pset", "ps", "lecture", "lec", "unit", "week", "wk",
                                                   "lesson", "module", "section", "sec", "part", "level", "round", "day", "page",
                                                   "pg", "p", "pp", "q", "question", "problem", "exercise", "ex", "task", "issue",
                                                   "pr", "ticket", "#", "no", "number", "episode", "ep", "step", "assignment",
                                                   "quiz", "exam", "test", "midterm", "blind", "neetcode", "grind", "top", "set", "hw#"]
    /// Words that count things: a number after one is minutes from 15 up ("stats homework 45", "physics lab 30").
    private static let countWords: Set<String> = ["homework", "hw", "lab", "labs", "problems", "questions", "pages", "exercises",
                                                  "chapters", "lectures", "sections", "units", "slides", "cards", "flashcards"]
    /// Verbs a count follows ("practice 20 questions", "do 30 pushups"): a number after one isn't a length to split on.
    private static let countVerbs: Set<String> = ["do", "did", "read", "write", "solve", "finish", "review", "practice", "watch",
                                                  "answer", "complete", "study", "learn", "memorize", "translate", "make", "send",
                                                  "apply", "submit", "draft", "code", "run", "walk", "swim", "bike", "lift", "go"]
    /// Subjects: a 3-digit number after one is a course ("review math 220"), not minutes.
    private static let subjects: Set<String> = ["math", "calc", "calculus", "physics", "phys", "chem", "chemistry", "bio", "biology",
                                                "cs", "cse", "ece", "ee", "econ", "stat", "stats", "hist", "history", "psych", "phil",
                                                "engl", "eng", "ling", "span", "spanish", "french", "ds", "me", "mech", "comp", "sci",
                                                "linalg", "cy", "is", "eece", "engw", "thtr", "musc", "arth"]

    /// One time: "noon"/"midnight" | hour, minutes, "am"/"pm" spaced, "a"/"p" attached. Five groups.
    private static let T = #"(?:(noon|midnight)|(\d{1,2})(?::(\d{2}))?(?:\s*(a\.m\.?|p\.m\.?|am|pm)(?![a-z0-9])|(a|p)(?![a-z0-9]))?)"#
    /// After a time: not part of a longer number, a length or a count ("at 3 problems", "up to 2 hours").
    private static let U = #"(?![\d:])(?!\s*(?:h|hr|hrs|hour|hours|m|min|mins|minute|minutes|pages?|problems?|questions?|chapters?|exercises?|lectures?|videos?|sections?|slides?|reps?|sets?|times|cards?|words?|of)\b)"#

    static func parseOne(_ raw: String, clock: PlanClock? = nil) -> ParsedTask? {
        var s = " " + normalized(raw.trimmingCharacters(in: .whitespacesAndNewlines)) + " "
        s = replace(s, #"[\p{Extended_Pictographic}\x{FE0F}\x{200D}]"#, with: " ")   // "physics 45 📚"
        s = replace(s, #"(?i)\s*\((?:urgent|important|asap|priority|high\s+priority|low\s+priority|optional|maybe|if\s+(?:i\s+have\s+)?time|quick|easy|hard|!+)\)"#, with: " ")
        s = replace(s, #"^\s*(?:[-*•●○▪]|\d{1,2}[.)])\s+"#, with: " ")   // list markers: "- ", "* ", "1. ", "2) "
        let now = clock?.now
        var start: String?, minutes: Int?, end: String?
        // "8 tonight", "9 in the morning": which half of the day a bare hour means.
        let half = has(#"\b(?:tonight|this\s+evening|in\s+the\s+evening|at\s+night|this\s+afternoon|in\s+the\s+afternoon)\b"#, s) ? "pm"
            : has(#"\b(?:this\s+morning|in\s+the\s+morning)\b"#, s) ? "am" : ""

        // Spans first, so their times aren't read as starts: "till the end of the day", "from now to 5", "from 2 to 5",
        // "3pm-6pm", "between 2 and 4", "until 6pm".
        if let m = firstMatch(#"(?i)(?:\b(?:until|till|til)\s+(?:the\s+)?(?:end\s+of\s+(?:the\s+|my\s+)?day|eod|tonight|bed(?:time)?|i\s+(?:sleep|go\s+to\s+bed)|i'?m\s+done|i\s+finish)|\b(?:for\s+)?(?:the\s+)?rest\s+of\s+(?:the|my)\s+day|\ball\s+day(?:\s+long)?)\b"#, in: s) {
            end = "eod"; s = cut(s, m.range)
        }
        if end == nil, let m = firstMatch(#"(?i)\bfrom\s+now\s+(?:to|until|till|til)\s+"# + T + U, in: s), let b = spoken(m, 1, s) {
            let from = clock?.start ?? 8 * 60
            if clock?.now != nil { start = PlanClock.hhmm(from) }
            end = PlanClock.hhmm(pickEnd(b, after: from, half: half)); s = cut(s, m.range)
        }
        if end == nil && start == nil {
            for m in matches(#"(?i)(?:\b(from|between)\s+)?(?<![\d:.])"# + T + #"\s*(-|–|—|to|until|till|til|through|thru|and)\s*"# + T + U, in: s) {
                guard let a = spoken(m, 2, s), let b = spoken(m, 8, s) else { continue }
                let lead = group(m, 1, s)?.lowercased(), sep = (group(m, 7, s) ?? "").lowercased()
                if sep == "and" && lead != "between" { continue }
                // "chapters 3-5", "pages 10-20": a count, unless it's clearly a time.
                let explicit = lead != nil || !a.half.isEmpty || !b.half.isEmpty || a.colon || b.colon
                let before = (s as NSString).substring(to: m.range.location)
                let word = (firstMatch(#"(\S+)\s*$"#, in: before).flatMap { group($0, 1, before) } ?? "").lowercased()
                if !explicit && (numberWords.contains(word) || countWords.contains(word)) { continue }
                guard let r = pickRange(a, b, now: now, half: half) else { continue }
                start = PlanClock.hhmm(r.0); minutes = r.1 - r.0
                s = cut(s, m.range); break
            }
        }
        var until: Spoken?
        if end == nil && minutes == nil, let m = firstMatch(#"(?i)\b(?:until|till|til|up\s+to|through|thru)\s+"# + T + U, in: s), let b = spoken(m, 1, s) {
            until = b; s = cut(s, m.range)
        }

        // "in 20 min": starts then.
        if let m = firstMatch(#"(?i)\bin\s+(?:about\s+|like\s+|~\s*)?(\d{1,3})\s*(m|min|mins|minute|minutes|h|hr|hrs|hour|hours)(?![a-z])"#, in: s) {
            if start == nil, let now, let n = length(group(m, 1, s) ?? "", group(m, 2, s) ?? "") { start = PlanClock.hhmm(PlanClock.roundUp(now + n)) }
            s = cut(s, m.range)
        }

        // "by 5", "before 5pm", "before lunch": when it has to be done.
        var due: String?
        if start == nil && end == nil {
            if let m = firstMatch(#"(?i)\b(?:by|before|no\s+later\s+than)\s+(?:like\s+|about\s+|around\s+)?"# + T + U, in: s), let t = spoken(m, 1, s) {
                due = PlanClock.hhmm(pick(t, now: now, half: half)); s = cut(s, m.range)
            } else if let m = firstMatch(#"(?i)\b(?:by|before)\s+(lunch(?:time)?|dinner|breakfast)\b"#, in: s) {
                due = PlanClock.hhmm(["lunch": 720, "lunchtime": 720, "dinner": 1110, "breakfast": 480][(group(m, 1, s) ?? "").lowercased()] ?? 720)
                s = cut(s, m.range)
            }
        }

        // Times before lengths, so "2pm" isn't read as a length. "afternoon" isn't "after noon"; "at like 4" is "at 4".
        if start == nil {
            for m in matches(#"(?i)(?:(?:\bat|\bfrom|\bafter|\baround|\bstarting(?:\s+at)?|\bbeginning(?:\s+at)?)(?:\s+|(?=\d))|@\s*)(?:(?:like|about|around|roughly|maybe|approx(?:imately)?)\s+|~\s*)?"# + T + U, in: s) {
                guard let t = spoken(m, 1, s) else { continue }
                start = PlanClock.hhmm(pick(t, now: now, half: half)); s = cut(s, m.range); break
            }
        }
        if start == nil, let m = firstMatch(#"(?i)(?<![\d:.])(\d{1,2}):(\d{2})(?:\s*(a\.m\.?|p\.m\.?|am|pm)(?![a-z0-9]))?(?![\d:])"#, in: s),
           let t = spoken(word: nil, h: group(m, 1, s), mm: group(m, 2, s), ap: group(m, 3, s)) {
            start = PlanClock.hhmm(pick(t, now: now, half: half)); s = cut(s, m.range)
        }
        if start == nil, let m = firstMatch(#"(?i)(?<![\d:.])(\d{1,2})\s*(a\.m\.?|p\.m\.?|am|pm)(?![a-z0-9])"#, in: s),
           let t = spoken(word: nil, h: group(m, 1, s), mm: nil, ap: group(m, 2, s)) {
            start = PlanClock.hhmm(pick(t, now: now, half: half)); s = cut(s, m.range)
        }
        if start == nil, let m = firstMatch(#"(?i)\b(noon|midnight)\b"#, in: s), let t = spoken(word: group(m, 1, s), h: nil, mm: nil, ap: nil) {
            start = PlanClock.hhmm(pick(t, now: now, half: half)); s = cut(s, m.range)
        }
        if start == nil, let m = firstMatch(#"(?i)\b(at|after|around|from)\s+(lunch(?:time)?|dinner|breakfast)\b"#, in: s) {
            let meal = ["lunch": 720, "lunchtime": 720, "dinner": 1110, "breakfast": 480][(group(m, 2, s) ?? "").lowercased()] ?? 720
            start = PlanClock.hhmm(meal + (group(m, 1, s)?.lowercased() == "after" ? 60 : 0)); s = cut(s, m.range)
        }
        if let b = until {   // "until 6": its end is the first reading after the start
            let from = start.flatMap(PlanClock.minutes) ?? clock?.start
            end = PlanClock.hhmm(from.map { pickEnd(b, after: $0, half: half) } ?? readings(b, half: half)[0])
        }

        // Lengths: a range ("20-30 min" takes the longer), hours with minutes ("1h30", "1 hour 30 minutes"), minutes,
        // then a number at the end ("leetcode 45", "physics ~30", "45ish").
        if minutes == nil {
            if let m = firstMatch(#"(?i)(?<![\d.])(\d{1,3}(?:\.\d{1,2})?)\s*(?:-|–|to)\s*(\d{1,3}(?:\.\d{1,2})?)\s*(h|hr|hrs|hour|hours|m|min|mins|minute|minutes)(?![a-z])"#, in: s) {
                minutes = length(group(m, 2, s) ?? "", group(m, 3, s) ?? ""); s = cut(s, m.range)
            } else if let m = firstMatch(#"(?i)(?<![\d.])(\d{1,3}(?:\.\d{1,2})?|\.\d{1,2})\s*(?:h|hr|hrs|hour|hours)(?![a-z])(?:(\d{2})(?![\d:])|\s*(?:and\s+)?(\d{1,2})(?:\s*(?:m|min|mins|minute|minutes)(?![a-z])|(?=\s*$)))?"#, in: s) {
                minutes = (length(group(m, 1, s) ?? "", "h") ?? 0) + (Int(group(m, 2, s) ?? group(m, 3, s) ?? "") ?? 0); s = cut(s, m.range)
            } else if let m = firstMatch(#"(?i)(?<![\d.])(\d{1,4})\s*(?:m|min|mins|minute|minutes)(?![a-z])"#, in: s) {
                minutes = length(group(m, 1, s) ?? "", "m"); s = cut(s, m.range)
            } else if let m = firstMatch(#"(?:^|\s)(\S+)\s+(~\s*)?(\d{1,3})(\s*ish)?[\s.!?]*$"#, in: s), let n = Int(group(m, 3, s) ?? "") {
                let w = group(m, 1, s) ?? "", word = w.lowercased().trimmingCharacters(in: .punctuationCharacters)
                let approx = group(m, 2, s) != nil || group(m, 4, s) != nil
                let course = n >= 100 && (subjects.contains(word) || ((2...5).contains(w.count) && w.allSatisfy { $0.isUppercase && $0.isLetter }))
                let fits = approx ? (5...480).contains(n) : (10...300).contains(n) && n % 5 == 0
                if fits && !numberWords.contains(word) && !course && !(countWords.contains(word) && n < 15) {
                    minutes = n
                    let r2 = m.range(at: 2), r3 = m.range(at: 3), r4 = m.range(at: 4)
                    let from = r2.location != NSNotFound ? r2.location : r3.location
                    let to = r4.location != NSNotFound ? r4.location + r4.length : r3.location + r3.length
                    s = cut(s, NSRange(location: from, length: to - from))
                }
            }
        }

        // "now", "asap": starts right away.
        if let m = firstMatch(#"(?i)\b(?:right\s+now|now|asap|a\.s\.a\.p\.?|immediately|rn|right\s+away|straight\s+away)(?![a-z])"#, in: s) {
            if start == nil, let c = clock, c.now != nil { start = PlanClock.hhmm(c.start) }
            s = cut(s, m.range)
        }

        let task = tidy(s)
        guard !task.isEmpty else { return nil }
        if let m = minutes { minutes = min(max(m, 5), 480) }
        return ParsedTask(task: String(task.prefix(120)), minutes: minutes, start: start, end: end, due: start == nil ? due : nil)
    }

    /// What's left once the times and lengths are out: the task's name, without the words that only joined them.
    private static func tidy(_ s: String) -> String {
        var t = replace(s, #"[()\[\]{}]"#, with: " ")
        t = replace(t, #"[\p{Extended_Pictographic}\x{FE0F}\x{200D}]"#, with: " ")
        t = replace(t, #"\s+"#, with: " ").trimmingCharacters(in: .whitespaces)
        for _ in 0..<3 {   // chatter in front: "please add", "I need to", "let's", "start"
            t = replace(t, #"(?i)^(?:please|pls|plz|add|also|plus|and|then|only|new\s+task:?|to-?do:?)\s+"#, with: "")
            t = replace(t, #"(?i)^(?:i\s+)?(?:need to|have to|want to|wanna|gotta|got to|should|must|will|'ll)\s+"#, with: "")
            t = replace(t, #"(?i)^(?:let'?s|lemme|let me|i'?ll|i will|i'?m going to|i am going to|i'?m gonna|going to|gonna|time to|i'?d like to|i would like to)\s+"#, with: "")
            t = replace(t, #"(?i)^(?:start|begin|schedule|put)\s+(?:on\s+|with\s+|working\s+on\s+)?(?=\S)"#, with: "")
            t = replace(t, #"(?i)^(?:i\s+have|i'?ve\s+got|i\s+got)\s+(?=\S)"#, with: "")   // "I have class 3-4:30"
        }
        for _ in 0..<4 {   // joining words left at the edges ("for", "from", "-", ":", "like", "today")
            t = replace(t, #"(?i)^(?:for|from|at|of|on|spend|spending|do|doing|a|an|my|the|some|about|around|like|just|roughly|-|–|—|:|~)\s+|\s+(?:for|from|at|of|on|starting|start|starts|from now|about|around|roughly|like|ish|tonight|today|later|please|pls|this (?:morning|afternoon|evening)|in the (?:morning|afternoon|evening)|at night|only|tops|max|at most|at least|or so|or less|-|–|—|:|~)$"#, with: "")
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—:~,;.!?…")))
        }
        if t.range(of: #"(?i)^(?:on|for|of|in|at|to|from|and|then|by)$"#, options: .regularExpression) != nil { t = "" }
        return t
    }

    // MARK: times

    /// A time as they wrote it. Firm when it can only mean one time: am/pm, 13-23 or 0, a leading zero, noon, midnight.
    struct Spoken: Equatable { var h: Int; var m: Int; var half: String; var firm: Bool; var colon: Bool }

    private static func spoken(_ m: NSTextCheckingResult, _ g: Int, _ s: String) -> Spoken? {
        spoken(word: group(m, g, s), h: group(m, g + 1, s), mm: group(m, g + 2, s), ap: group(m, g + 3, s) ?? group(m, g + 4, s))
    }
    private static func spoken(word: String?, h hs: String?, mm: String?, ap: String?) -> Spoken? {
        if let w = word?.lowercased() {
            return w == "noon" ? Spoken(h: 12, m: 0, half: "pm", firm: true, colon: false) : Spoken(h: 0, m: 0, half: "", firm: true, colon: false)
        }
        guard let hs, let h = Int(hs) else { return nil }
        let m = Int(mm ?? "0") ?? 0
        let a = (ap ?? "").lowercased()
        let half = a.hasPrefix("a") ? "am" : a.hasPrefix("p") ? "pm" : ""
        guard (0...59).contains(m), half.isEmpty ? (0...23).contains(h) : (1...12).contains(h) else { return nil }
        return Spoken(h: h, m: m, half: half, firm: !half.isEmpty || h == 0 || h >= 13 || (hs.count == 2 && hs.hasPrefix("0")), colon: mm != nil)
    }

    /// The ways a time can be read, in minutes into the plan day, likeliest first: a firm time one way; a bare hour as the
    /// afternoon for 1-7 and noon for 12 (8-11 as said), then the other half of the day. Small hours are that night.
    static func readings(_ t: Spoken, half: String = "") -> [Int] {
        func day(_ x: Int) -> Int { x < PlanClock.dayStartsAt * 60 ? x + 1440 : x }
        let am = day((t.h % 12) * 60 + t.m), pm = (t.h % 12) * 60 + 720 + t.m
        if t.half == "am" { return [am] }
        if t.half == "pm" { return [pm] }
        if t.firm { return [day(t.h * 60 + t.m)] }
        if half == "pm" { return [pm, am] }
        if half == "am" { return [am, pm] }
        return (1...7).contains(t.h) || t.h == 12 ? [pm, am] : [am, pm]
    }
    /// One time, read against the clock: the usual reading unless it's gone by and the other one hasn't (the small
    /// hours only count from 6pm on).
    static func pick(_ t: Spoken, now: Int?, half: String = "") -> Int {
        let r = readings(t, half: half)
        guard let now, r.count > 1, r[0] < now - 15 else { return r[0] }
        return r[1] >= now - 15 && (r[1] < 1440 || now >= 18 * 60) ? r[1] : r[0]
    }
    /// The end of "until X": its first reading after the start.
    static func pickEnd(_ t: Spoken, after s: Int, half: String = "") -> Int {
        let r = readings(t, half: half)
        return r.filter { $0 > s }.min() ?? r[0]
    }
    /// "2-4", "11 to 1pm", "9pm-1am": the readings that make the likeliest block (the usual start, not gone by, shortest).
    static func pickRange(_ a: Spoken, _ b: Spoken, now: Int?, half: String = "") -> (Int, Int)? {
        var best: (s: Int, e: Int, score: Int)?
        for (i, s) in readings(a, half: half).enumerated() {
            for e in readings(b, half: half) where e > s && e - s <= 12 * 60 {
                var score = i * 10 + (e - s) / 60
                if let now, s < now - 15 { score += 1000 }
                if let now, s >= 1440, now < 18 * 60 { score += 500 }
                if best == nil || score < best!.score { best = (s, e, score) }
            }
        }
        return best.map { ($0.s, $0.e) }
    }

    /// Minutes of a length ("1.5", "h"); a bare number under 10 is hours ("make it 2"). Never more than a day.
    static func length(_ n: String, _ unit: String) -> Int? {
        guard let v = Double(n), v.isFinite else { return nil }
        let u = unit.lowercased()
        let m = u.hasPrefix("h") || (u.isEmpty && v < 10) ? v * 60 : v
        return Int(min(max(m, 0), 1440).rounded())
    }

    /// Where an "until" block lands: (start, minutes), from when they said, else `clock.start`, to the end they said (one
    /// that's before the start means 12 hours on) or to the finish time for "the end of the day". Nil when it would end
    /// before it starts (the finish has gone by) or past the plan day, or last under 5 minutes or over 12 hours.
    static func span(_ p: ParsedTask, clock: PlanClock) -> (start: String, minutes: Int)? {
        guard let e = p.end else { return nil }
        let startMin = p.start.flatMap(PlanClock.minutes) ?? clock.start
        var endMin: Int
        if e == "eod" { endMin = min(clock.end, PlanClock.last) } else {
            guard let m = PlanClock.minutes(e) else { return nil }
            endMin = m
            if endMin <= startMin { endMin += 720 }
            if endMin <= startMin { endMin += 720 }
            guard endMin <= PlanClock.last else { return nil }
        }
        let len = endMin - startMin
        guard len >= 5, len <= 12 * 60 else { return nil }
        return (PlanClock.hhmm(startMin), min(len, 480))
    }

    // MARK: regex helpers
    private static let cache = NSCache<NSString, NSRegularExpression>()
    private static func re(_ pattern: String) -> NSRegularExpression? {
        if let r = cache.object(forKey: pattern as NSString) { return r }
        guard let r = try? NSRegularExpression(pattern: pattern) else { return nil }
        cache.setObject(r, forKey: pattern as NSString)
        return r
    }
    private static func firstMatch(_ pattern: String, in s: String) -> NSTextCheckingResult? {
        re(pattern)?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }
    private static func matches(_ pattern: String, in s: String) -> [NSTextCheckingResult] {
        re(pattern)?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? []
    }
    private static func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String? {
        guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: s) else { return nil }
        return String(s[r])
    }
    private static func replace(_ s: String, _ pattern: String, with t: String) -> String {
        s.replacingOccurrences(of: pattern, with: t, options: .regularExpression)
    }
    private static func cut(_ s: String, _ r: NSRange) -> String { (s as NSString).replacingCharacters(in: r, with: " ") }
    private static func split(_ s: String, _ pattern: String) -> [String] {
        guard let r = re(pattern) else { return [s] }
        var out: [String] = [], last = s.startIndex
        for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let mr = Range(m.range, in: s) else { continue }
            out.append(String(s[last..<mr.lowerBound])); last = mr.upperBound
        }
        out.append(String(s[last...]))
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// The groups ("" for one that didn't take part) of a match of the whole text, case ignored; nil when it doesn't match.
    private static func whole(_ pattern: String, _ s: String) -> [String]? {
        guard let r = firstMatch("(?i)^(?:" + pattern + ")$", in: s) else { return nil }
        return (0..<r.numberOfRanges).map { group(r, $0, s) ?? "" }
    }
    static func has(_ pattern: String, _ s: String) -> Bool { firstMatch("(?i)" + pattern, in: s) != nil }
    /// The groups of a match of the whole text, case ignored (for PlanOps).
    static func wholeMatch(_ pattern: String, _ s: String) -> [String]? { whole(pattern, s.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private static func strip(_ s: String, _ pattern: String) -> String { replace(s, "(?i)" + pattern, with: "") }
}

// MARK: - Edits without AI

/// One thing typed into the plan box: a new task, or an edit to the plan.
///   "done leetcode", "leetcode done", "i finished the essay"   mark it done ("essay not done", "undo essay": not done)
///   "remove emails", "drop", "cancel", "skip"                take it off the plan
///   "move essay to 3pm", "essay at 3", "push essay to noon"  change its time
///   "push essay back an hour", "move essay 30 min later"     move it by that much
///   "push essay to tomorrow", "essay tomorrow at 3"          move it to tomorrow (a new task: add it there)
///   "make essay 30 min", "add 15 min to essay", "shorter"    change its length
///   "leetcode first", "essay at the end", "swap a and b", "reading before stats"   reorder
///   "free at 8", "running 30 min late", "push the rest to tomorrow", "push everything back an hour"
/// Anything else is a new task. Which task an edit means is decided against the plan by its words (PlanOps.find).
enum PlanCommand: Equatable {
    case add(ParsedTask)                    // a task as typed; one already on the plan by that name gets the time instead
    case addNew(ParsedTask)                 // "add …", "also …": always a new task
    case later(ParsedTask)                  // "physics tomorrow at 3": that one moves to tomorrow, or is added there
    case done(String)
    case notDone(String)
    case remove(String)
    case move(String, start: String)
    case tomorrow(String, start: String? = nil)
    case restTomorrow                       // "push the rest to tomorrow"
    case resize(String, minutes: Int)
    case extend(String, minutes: Int)       // longer (+) or shorter (−) by this much
    case shift(String, minutes: Int)        // later (+) or earlier (−) by this much
    case shiftAll(minutes: Int)             // everything left, later or earlier
    case first(String)
    case last(String)
    case before(String, String)             // the first right before the second
    case after(String, String)
    case swap(String, String)
    case startFrom(String)                  // "free at 8": everything left starts then
    case catchUp                            // "running late": what should have started already starts now
    case ask(String)                        // "prioritize", "plan my day": only the AI planner does those
    case say(String)                        // nothing to change, but something to tell them
    case chatter                            // a question or a remark: nothing changes
}

extension PlanParser {
    static func commands(_ text: String, clock: PlanClock? = nil) -> [PlanCommand] {
        pieces(text).flatMap { command($0, clock: clock) }
    }

    private static let chatterWords: Set<String> = ["ok", "okay", "k", "kk", "lol", "lmao", "haha", "thanks", "thank you", "thx", "ty",
                                                    "cool", "nice", "great", "awesome", "perfect", "yes", "yeah", "yep", "yup", "no",
                                                    "nope", "nah", "hi", "hey", "hello", "help", "hmm", "idk", "sure", "alright",
                                                    "sounds good", "got it", "bet", "word", "done", "finished", "good", "fine", "ugh",
                                                    "wow", "sweet", "oops", "sorry", "what", "huh", "all done", "im done", "i'm done",
                                                    "fairs", "preesh", "bro", "bruh", "nvm", "never mind", "nevermind", "wait", "hold on",
                                                    "no worries", "no problem", "no prob", "no thanks", "no thank you", "no way",
                                                    "no rush", "no idea", "no clue", "nvm then", "all good", "my bad"]

    /// Words that relate plan items to each other or plan the whole day: only the AI planner reads those.
    static let relational = #"\b(?:before|after|swap|switch|instead|rearrange|reorder|re-order|reorganize|reshuffle|shuffle|prioriti[sz]e|priority|priorities|so\s+that|hardest|easiest|most\s+important|plan\s+(?:my|the)\s+(?:day|week|morning|afternoon|evening|night|schedule)|plan\s+(?:out|it|everything|tomorrow|today)|fill\s+(?:in\s+)?(?:my|the)\s+(?:day|gaps?|time|schedule|plan)|from\s+(?:my|the)\s+(?:to-?do|list)|break\s+(?:it|this|that|them)?\s*(?:down|up)|split|combine|merge|everything|the\s+rest|whatever)\b"#

    /// A question ("what should I do next", "whats next?", "is my essay done"), not an edit. "Can you…?" is a request.
    static func isQuestion(_ text: String) -> Bool {
        let t = strip(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), #"^(?:ok(?:ay)?|so|um+|uh+|hmm+|well|actually|hey)\b[\s,]*"#)
        if has(#"^(?:can|could|would|will)\s+(?:you|u)\b|^(?:please|pls)\b"#, t) { return false }
        if has(#"^did\s+(?:it|this|that|this\s+one|that\s+one)[\s.!]*$"#, t) { return false }   // "did it": done
        if has(#"^(?:what|what'?s|whats|which|how|why|where|who|whose|when)\b"#, t) { return true }
        if has(#"^(?:idk|i\s+don'?t\s+know|i\s+dunno|dunno|no\s+idea|not\s+sure)\b"#, t) { return true }
        if has(#"^(?:should|can|could|do|does|did|is|am|are|was|will|would|have|has)\s+(?:i|we|it|this|that|there)\b|^(?:is|are|was|does|should|will|would)\s+my\b"#, t) { return true }
        guard t.hasSuffix("?") else { return false }
        let p = parseOne(strip(t, #"\?+$"#))
        return p?.minutes == nil && p?.start == nil && p?.end == nil   // "essay at 3?" is still a task
    }
    /// A remark with nothing to plan: "ok", "thanks", "i'm tired", "it's fine".
    static func isChatter(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters)).lowercased()
        if t.isEmpty || chatterWords.contains(t) { return true }
        return has(#"^(?:i'?m|im|i\s+am|i\s+was|i\s+feel|feeling|i'?ve\s+been|i\s+think|i\s+guess|i\s+hope|that'?s|it'?s|this\s+is|lol|lmao|haha|ugh|wow|damn|bruh)\b"#, t)
            && !has(#"\d|\b(?:free|available|back|home|ready|late|behind|done|finished|starting|going\s+to|gonna|need|have\s+to|want\s+to|should|gotta|add|move|push|remove)\b"#, t)
    }

    /// A name as typed into an edit, without the words around it: "the essay for today" → "essay".
    private static func clean(_ s: String) -> String {
        var n = strip(s, #"\b\d+(?:\.\d+)?\s*(?:h|hr|hrs|hour|hours|m|min|mins|minute|minutes)\b(?:\s+(?:of|on))?"#)
        n = strip(n, #"^\s*(?:the|my|that|this)\s+"#)
        n = strip(n, #"\s+(?:today|for\s+today|now|already|too|as\s+well|yet|to|by|at)\s*$"#)
        return n.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".!?,'\"")))
    }
    /// "essay, stats and leetcode" → the three names.
    private static func targets(_ s: String) -> [String] {
        split(s, #"(?i)\s*,\s*|\s+(?:and|&|plus)\s+"#).map(clean).filter { !$0.isEmpty }
    }
    /// "intro to essay to 3pm" → ("intro to essay", "15:00"): the last "to/at …" that's a time.
    private static func nameAndTime(_ s: String, clock: PlanClock?) -> (String, String)? {
        let ns = s as NSString
        for m in matches(#"(?i)\s+(?:to|at|till|until|for|@|around)\s+"#, in: s).reversed() {
            let name = ns.substring(to: m.range.location), rest = ns.substring(from: m.range.location + m.range.length)
            if !name.isEmpty, let t = time(rest, clock: clock) { return (name, t) }
        }
        return nil
    }

    /// One piece as edits (one per name), a new task, or nothing (see PlanCommand).
    static func command(_ raw: String, clock: PlanClock? = nil) -> [PlanCommand] {
        var s = normalized(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if let m = firstMatch(#"^\s*(?:[-*•]\s*)?\[[xX✓✔]\]\s*(.+)$"#, in: s), let g = group(m, 1, s) { s = "done " + g }   // "[x] essay"
        s = strip(s, #"^\s*(?:[-*•]\s*)?\[\s?\]\s*"#)   // "[ ] physics"
        if has(#"[✅✔☑✓]"#, s) { s = replace(s, #"[✅✔☑✓]\x{FE0F}?"#, with: has(#"\b(?:done|finished)\b"#, s) ? " " : " done ") }   // "essay ✓"
        s = replace(s, #"[\p{Extended_Pictographic}\x{FE0F}\x{200D}]"#, with: " ")
        s = replace(s, #"\s+"#, with: " ").trimmingCharacters(in: .whitespaces)
        s = strip(s, #"^\s*(?:[-*•●○▪]|\d{1,2}[.)])\s+"#)
        for _ in 0..<3 { s = strip(s, #"^(?:ok(?:ay)?|so|um+|uh+|hmm+|well|actually|alright|hey|yo|oh|oops|wait|and|then|bro)\b[\s,]*"#) }
        let asked = strip(s, #"^(?:(?:can|could|would|will)\s+(?:you|u)\s+(?:please\s+)?|(?:please|pls|plz)\s+|(?:i\s+want\s+to|i'?d\s+like\s+to|i\s+would\s+like\s+to|let'?s|go\s+ahead\s+and|help\s+me)\s+)"#)
        if asked != s { s = strip(asked, #"\?+\s*$"#) }   // "can you push essay to 3?" is an edit
        s = strip(s, #"[\s,]*\b(?:please|pls|plz|thanks|thank\s+you|thx|ty)[\s.!]*$"#).trimmingCharacters(in: .whitespaces)
        guard s.contains(where: \.isLetter) else { return [.chatter] }   // "45", "!!!"
        if isQuestion(s) || isChatter(s) { return [.chatter] }
        let b = s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!…"))
        let N = #"(\d{1,3}(?:\.\d{1,2})?)\s*(m|min|mins|minute|minutes|h|hr|hrs|hour|hours)"#
        let NB = #"(\d{1,3}(?:\.\d{1,2})?)\s*(m|min|mins|minute|minutes|h|hr|hrs|hour|hours)?"#
        let E = #"(?:everything(?:\s+else|\s+left)?|it\s+all|all\s+of\s+it|all(?:\s+my\s+(?:sessions|tasks|stuff))?|the\s+rest(?:\s+of\s+(?:it|the\s+day|my\s+day|the\s+plan))?|my\s+(?:whole\s+)?day|the\s+(?:whole\s+)?(?:day|plan)|my\s+plan)"#
        let TW = #"(?:tomorrow|tmrw|tmr|tmw|tomorow|tommorow|tommorrow|tomorro)"#
        func n(_ g: [String], _ i: Int) -> Int { length(g[i], g[i + 1]) ?? 0 }
        func bound(_ m: Int) -> Int { min(max(m, 5), 480) }
        func earlier(_ w: String) -> Bool { ["earlier", "forward", "sooner", "up"].contains(w) }
        let nowTime = clock.flatMap { $0.now != nil ? PlanClock.hhmm($0.start) : nil }

        // Running late, free from a time
        if let g = whole(#"(?:i'?m\s+|i\s+am\s+|we'?re\s+)?(?:running\s+)?(?:about\s+|like\s+|~)?"# + N + #"\s+(?:late|behind)(?:\s+.*)?"#, b) { return [.shiftAll(minutes: n(g, 1))] }
        if whole(#"(?:i'?m\s+|i\s+am\s+|we'?re\s+)?(?:running\s+|fell\s+|got\s+)?(?:a\s+(?:bit|little)\s+)?(?:late|behind)(?:\s+(?:schedule|today|again))?"#, b) != nil { return nowTime != nil ? [.catchUp] : [.chatter] }
        if let g = whole(#"(?:i'?m\s+|i\s+am\s+|i'?ll\s+be\s+|i\s+will\s+be\s+|let'?s\s+)?(?:free|available|back|starting|start|ready|home|out\s+of\s+class|done\s+with\s+class)\s+(?:(?:again|over|fresh)\s+)?(?:at|from|after|around|by|@)\s+(.+)"#, b),
           let t = time(g[1], clock: clock) { return [.startFrom(t)] }
        if let g = whole(#"(?:re-?time|re-?plan|redo|restart)(?:\s+(?:everything|it|it\s+all|the\s+day|my\s+day|the\s+plan|my\s+plan|the\s+rest))?\s+(?:from|at|starting(?:\s+at)?)\s+(.+)"#, b),
           let t = time(g[1], clock: clock) { return [.startFrom(t)] }
        if whole(#"(?:i'?m\s+|i\s+am\s+)?(?:free|available|back|ready|home)(?:\s+(?:now|again))?"#, b) != nil { return nowTime.map { [PlanCommand.startFrom($0)] } ?? [.chatter] }

        // Everything at once
        if let g = whole(#"(?:push|move|bump|shift|slide|delay)\s+"# + E + #"\s+(?:(back|later|forward|up|earlier|sooner)\s+)?(?:by\s+)?"# + N + #"(?:\s+(later|back|earlier|forward|sooner|up))?"#, b) {
            return [.shiftAll(minutes: earlier(g[1]) || earlier(g[4]) ? -n(g, 2) : n(g, 2))]
        }
        if let g = whole(#"(?:push|move|bump|shift|slide|delay)\s+"# + E + #"\s+(?:(back|later|forward|up|earlier|sooner)\s+)?by\s+(\d{1,3})"#, b) {
            let m = length(g[2], "") ?? 0
            return [.shiftAll(minutes: earlier(g[1]) ? -m : m)]
        }
        if let g = whole(E + #"\s+(?:by\s+)?"# + N + #"\s+(later|earlier|sooner|back)"#, b) { return [.shiftAll(minutes: earlier(g[3]) ? -n(g, 1) : n(g, 1))] }
        if let g = whole(#"(?:push|move|bump|shift|slide)\s+"# + E + #"\s+(back|later|earlier|sooner|up|forward)"#, b) { return [.shiftAll(minutes: earlier(g[1]) ? -30 : 30)] }
        if whole(#"(?:(?:push|move|bump|punt|save|shift|leave|do|put)\s+)?"# + E + #"\s+(?:to|till|until|for|on)?\s*"# + TW, b) != nil { return [.restTomorrow] }
        if let g = whole(#"(?:push|move|start|shift|bump|slide)\s+"# + E + #"\s+(?:to|at|till|until|from)\s+(.+)"#, b), let t = time(g[1], clock: clock) { return [.startFrom(t)] }
        if whole(#"(?:remove|delete|drop|cancel|clear|scrap|done(?:\s+with)?|finished(?:\s+with)?|mark|did)\s+"# + E + #"(?:\s+(?:as\s+)?done)?"#, b) != nil {
            return [.say("One at a time, so nothing goes by accident (Clear empties the whole day)")]
        }

        // Not done after all
        if let g = whole(#"(?:undo|unmark|untick|uncheck|reopen|un-?done)\s+(.+)"#, b) { return targets(g[1]).map(PlanCommand.notDone) }
        if let g = whole(#"(?:i\s+)?(?:didn'?t|did\s+not|haven'?t|have\s+not|never)\s+(?:actually\s+|really\s+)?(?:finish|finished|do|done|complete|completed|get\s+to)\s+(?:with\s+)?(.+?)(?:\s+(?:after\s+all|yet|actually))?"#, b) {
            return targets(g[1]).map(PlanCommand.notDone)
        }
        if let g = whole(#"not\s+(?:done|finished)\s+(?:with\s+|w/\s*|w\s+)?(.+)"#, b) { return targets(g[1]).map(PlanCommand.notDone) }
        if let g = whole(#"(.+?)\s+(?:is\s+|was\s+|'s\s+|are\s+)?(?:not|isn'?t|wasn'?t|aren'?t|never|not\s+yet|still\s+not)\s+(?:done|finished|complete|completed)(?:\s+(?:yet|after\s+all))?"#, b) {
            return targets(g[1]).map(PlanCommand.notDone)
        }
        if let g = whole(#"(?:i'?m\s+|i\s+am\s+)?(?:almost|nearly|half(?:way)?|mostly|partly)\s+(?:done|finished|through)\s+(?:with\s+)?(.+)"#, b) {
            return [.say("\"\(clean(g[1]))\" stays on the plan until it's done")]
        }
        if let g = whole(#"(.+?)\s+(?:is\s+|was\s+|'s\s+)?(?:almost|half|nearly|mostly|partly|partially|kinda|kind\s+of|sort\s+of|not\s+quite|barely)\s+(?:done|finished|complete)"#, b) {
            return [.say("\"\(clean(g[1]))\" stays on the plan until it's done")]
        }

        // Done
        if whole(#"(?:i'?m\s+|i\s+am\s+)?(?:all\s+)?(?:done|finished)(?:\s+for\s+(?:the\s+day|today|now|tonight))?"#, b) != nil { return [.chatter] }
        if let g = whole(#"(?:i\s+|i'?ve\s+|i\s+have\s+|i'?m\s+|i\s+am\s+)?(?:just\s+|already\s+|finally\s+|actually\s+)?(?:done|finished|did|completed|crushed|knocked\s+out|wrapped\s+up|got\s+through|ticked\s+off|tick\s+off|check\s+off|checked\s+off|mark|marked)\s+(?:with\s+|w/\s*|w\s+)?(.+?)(?:\s+(?:as\s+)?(?:done|complete|completed|finished))?"#, b) {
            let names = targets(g[1])
            return names.isEmpty ? [.chatter] : names.map(PlanCommand.done)
        }
        if let g = whole(#"(?:i\s+)?(.+?)\s+(?:is\s+|was\s+|are\s+|'s\s+|has\s+been\s+|have\s+been\s+)?(?:done|finished|completed|complete|crushed)"#, b),
           !has(#"^(?:get|gotta|got\s+to|need|have\s+to|must|should|want|to|will|gonna|going\s+to|let'?s|make|when|once|after|before|until|till)\b"#, g[1]) {
            let names = targets(g[1])
            return names.isEmpty ? [.chatter] : names.map(PlanCommand.done)
        }

        // Off the plan
        let enough = #"(?:\s+(?:today|tonight|for\s+today|anymore|any\s+more|after\s+all))?"#
        if let g = whole(#"(?:remove|drop(?!\s+(?:off|by)\b)|delete|cancel|scrap|skip|nix|ditch|forget(?:\s+about)?|get\s+rid\s+of|cross\s+off|take\s+off|nvm|never\s*mind(?:\s+about)?|no\s+need\s+(?:for|to\s+do))\s+(.+?)(?:\s+(?:from|off)\s+(?:of\s+)?(?:the\s+|my\s+|today'?s\s+)?(?:plan|list|day|schedule|today))?"# + enough, b)
            ?? whole(#"take\s+(.+?)\s+off(?:\s+(?:of\s+)?(?:the\s+|my\s+)?(?:plan|list|schedule))?"#, b)
            ?? whole(#"(?:i\s+)?(?:don'?t|do\s+not|won'?t|will\s+not)\s+(?:need\s+to\s+|have\s+to\s+|want\s+to\s+|wanna\s+|gotta\s+)?(?:do|bother\s+with|get\s+to)\s+(.+?)"# + enough, b)
            ?? whole(#"(?:i'?m\s+|i\s+am\s+|we'?re\s+)?not\s+(?:doing|going\s+to\s+do|gonna\s+do)\s+(.+?)"# + enough, b)
            ?? whole(#"no\s+(?:more\s+)?(.+?)"# + enough, b)
            ?? whole(#"(.+?)\s+(?:is\s+|was\s+|got\s+|'s\s+)?(?:cancell?ed|scrapped|called\s+off)"# + enough, b) {
            if has(#"\b"# + TW + #"\b"#, g[1]) { return [.say("Switch to Tomorrow to change its plan")] }
            return targets(g[1]).map(PlanCommand.remove)
        }

        // Tomorrow, wherever it's said
        if has(#"\b"# + TW + #"\b"#, b) {
            if has(#"\bfrom\s+"# + TW, b) { return [.say("Switch to Tomorrow to move things from there")] }
            if let g = whole(#"(?:move|push|bump|punt|save|shift|reschedule|defer|postpone|leave|keep|switch|send)\s+(.+?)\s+(?:to|for|till|until|til|on)?\s*"# + TW + #"(?:\s+(?:at|@|from|around)?\s*(.+))?"#, b) {
                var name = g[1], t = g[2].isEmpty ? nil : time(g[2], clock: nil)
                if t == nil, let r = nameAndTime(name, clock: nil) { name = r.0; t = r.1 }
                return targets(name).map { .tomorrow($0, start: t) }
            }
            var rest = strip(strip(s, #"\b(?:instead|then)\b"#), #"\s*\b(?:(?:for|on|until|till|to)\s+)?"# + TW + #"\b"#)
            rest = strip(rest.trimmingCharacters(in: .whitespaces), #"^(?:put|plan|schedule)\s+"#)
            guard let p = parseOne(rest) else { return [.chatter] }
            if isChatter(p.task) { return [.chatter] }
            if has(relational, p.task) { return [.ask(s)] }
            return [.later(p)]
        }

        // By how much ("push essay back an hour", "move essay 30 min later")
        if let g = whole(#"(?:move|push|bump|shift|slide|delay)\s+(.+?)\s+(?:(back|later|forward|up|earlier|sooner)\s+)?(?:by\s+)?"# + N + #"(?:\s+(later|back|earlier|forward|sooner|up))?"#, b) {
            return [.shift(clean(g[1]), minutes: earlier(g[2]) || earlier(g[5]) ? -n(g, 3) : n(g, 3))]
        }
        if let g = whole(#"(?:move|push|bump|shift|slide|delay)\s+(.+?)\s+(?:(back|later|forward|up|earlier|sooner)\s+)?by\s+(\d{1,3})"#, b) {
            let m = length(g[3], "") ?? 0
            return [.shift(clean(g[1]), minutes: earlier(g[2]) ? -m : m)]
        }
        if let g = whole(#"(.+?)\s+(?:by\s+)?"# + N + #"\s+(later|earlier|sooner)"#, b) { return [.shift(clean(g[1]), minutes: earlier(g[4]) ? -n(g, 2) : n(g, 2))] }

        // Planning by priority: only the AI planner knows what's hardest ("put the hardest stuff first").
        if has(#"\b(?:hardest|easiest|hard(?:er)?\s+(?:stuff|ones?|things?|tasks?)|easy\s+(?:stuff|ones?|things?|tasks?)|most\s+important|least\s+important|priorit\w*|most\s+urgent|urgent\s+(?:stuff|ones?|things?)|deadlines?\s+first|whatever)\b"#, b) { return [.ask(s)] }

        // Order
        if let g = whole(#"(?:move|push|bump|shift|reschedule)\s+(.+?)\s+(?:to\s+)?later(?:\s+(?:today|tonight|on))?"#, b) { return [.last(clean(g[1]))] }
        if let g = whole(#"(?:move|put|push|bump|bring)\s+(.+?)\s+(?:to\s+|at\s+|on\s+)?(?:the\s+)?(?:front|top|start|beginning)(?:\s+of\s+(?:the\s+)?(?:day|list|plan|queue))?"#, b) { return [.first(clean(g[1]))] }
        if let g = whole(#"(?:move|put|push|bump|send)\s+(.+?)\s+(?:to\s+|at\s+)?(?:the\s+)?(?:end|bottom|back)(?:\s+of\s+(?:the\s+)?(?:day|list|plan|queue))?"#, b) { return [.last(clean(g[1]))] }
        if let g = whole(#"(?:move|push|bump|shift|slide)\s+(.+?)\s+(earlier|sooner|up|forward)"#, b) { return [.first(clean(g[1]))] }
        if let g = whole(#"(?:save|leave|keep)\s+(.+?)\s+(?:for|till|until)\s+(?:the\s+)?(?:last|end)"#, b) { return [.last(clean(g[1]))] }
        if let g = whole(#"(?:start|begin)\s+with\s+(.+)"#, b) { return [.first(clean(g[1]))] }
        if let g = whole(#"(?:do\s+|put\s+|move\s+|schedule\s+)?(.+?)\s+(?:first|next)"#, b) { return [.first(clean(g[1]))] }
        if let g = whole(#"(?:do\s+|put\s+|move\s+|schedule\s+)?(.+?)\s+(?:last|at\s+the\s+end)"#, b) { return [.last(clean(g[1]))] }
        if let g = whole(#"(?:swap|switch|flip|trade)\s+(.+?)\s+(?:and|with|for|&)\s+(.+)"#, b) { return [.swap(clean(g[1]), clean(g[2]))] }
        if let g = whole(#"(?:do\s+|put\s+|move\s+|schedule\s+|start\s+)?(.+?)\s+(?:right\s+|just\s+)?(before|after)\s+(.+)"#, b),
           time(g[3], clock: clock) == nil, !has(relational, g[1]), !has(relational, g[3]) {
            return [g[2] == "before" ? PlanCommand.before(clean(g[1]), clean(g[3])) : PlanCommand.after(clean(g[1]), clean(g[3]))]
        }

        // Length
        if let g = whole(#"(?:add|give)\s+(?:another\s+|an?\s+extra\s+)?"# + NB + #"\s+(?:more\s+)?(?:to|for|on)\s+(.+)"#, b) { return [.extend(clean(g[3]), minutes: n(g, 1))] }
        let U2 = #"(?:\s+(m|min|mins|minute|minutes|h|hr|hrs|hour|hours))?"#   // "15 more minutes": the unit after "more"
        func len3(_ g: [String]) -> Int { length(g[3], g[4].isEmpty ? g[6] : g[4]) ?? 0 }
        if let g = whole(#"give\s+(.+?)\s+(another\s+|an?\s+extra\s+)?"# + NB + #"(\s+more)?"# + U2, b) {
            return [!g[2].isEmpty || !g[5].isEmpty ? PlanCommand.extend(clean(g[1]), minutes: len3(g)) : PlanCommand.resize(clean(g[1]), minutes: bound(len3(g)))]
        }
        if let g = whole(#"(\d{1,3}(?:\.\d{1,2})?)\s*(m|min|mins|minutes|h|hr|hrs|hours)?\s+more(?:\s+(m|min|mins|minutes|h|hr|hrs|hours))?\s+(?:on|for|of|to)\s+(.+)"#, b) {
            return [.extend(clean(g[4]), minutes: length(g[1], g[2].isEmpty ? g[3] : g[2]) ?? 0)]
        }
        if let g = whole(#"(.+?)\s+(?:needs|takes|will\s+take|should\s+take|is\s+going\s+to\s+take)\s+(another\s+|an?\s+extra\s+)?"# + NB + #"(\s+more)?"# + U2, b) {
            return [!g[2].isEmpty || !g[5].isEmpty ? PlanCommand.extend(clean(g[1]), minutes: len3(g)) : PlanCommand.resize(clean(g[1]), minutes: bound(len3(g)))]
        }
        if let g = whole(#"(?:extend|lengthen)\s+(.+?)\s+by\s+"# + NB, b) { return [.extend(clean(g[1]), minutes: n(g, 2))] }
        if let g = whole(#"(?:shorten|cut|trim|reduce)\s+(.+?)\s+by\s+"# + NB, b) { return [.extend(clean(g[1]), minutes: -n(g, 2))] }
        if let g = whole(#"(?:take|cut|knock|shave)\s+"# + NB + #"\s+off\s+(?:of\s+)?(.+)"#, b) { return [.extend(clean(g[3]), minutes: -n(g, 1))] }
        if let g = whole(#"(?:make|change|set|cut|shorten|trim|reduce|extend|lengthen|resize)\s+(.+?)\s+(?:to\s+|down\s+to\s+|up\s+to\s+|into\s+)?"# + NB, b),
           !has(#"\s(?:at|@|by|around|from|until|till|starting)$"#, g[1]) {   // "make dinner at 7" is a task
            return [.resize(clean(g[1]), minutes: bound(n(g, 2)))]
        }
        if let g = whole(#"(?:make|keep)\s+(.+?)\s+(shorter|quicker|smaller|longer|bigger)"#, b) { return [.extend(clean(g[1]), minutes: ["longer", "bigger"].contains(g[2]) ? 15 : -15)] }
        if let g = whole(#"(?:shorten|trim)\s+(.+)"#, b) { return [.extend(clean(g[1]), minutes: -15)] }
        if let g = whole(#"(?:extend|lengthen)\s+(.+)"#, b) { return [.extend(clean(g[1]), minutes: 15)] }

        // A new time: "move essay to 3pm", "move essay to 5 and leetcode to 6", "push essay and stats to noon"
        if let g = whole(#"(?:move|push|bump|reschedule|shift|slide|change)\s+(.+)"#, b) {
            let segs = split(g[1], #"(?i)\s*,\s*|\s+and\s+"#)
            let each = segs.compactMap { nameAndTime($0, clock: clock) }
            if each.count == segs.count, each.count > 1 { return each.map { .move(clean($0.0), start: $0.1) } }
            if let r = nameAndTime(g[1], clock: clock) { return targets(r.0).map { .move($0, start: r.1) } }
            if has(#"^(?:push|bump)\b"#, b) { return targets(g[1]).map(PlanCommand.last) }
            return [.say("Say when, like \"move \(clean(g[1])) to 3pm\"")]
        }

        // New tasks
        if let g = whole(#"(?:add|also|plus|new(?:\s+task)?)[:\s]+(.+)"#, s) {
            let ps = splitAnd(g[1], endsList: true, force: true).compactMap { parseOne($0, clock: clock) }   // "add laundry and call mom 15"
            return ps.isEmpty ? [.chatter] : ps.map(PlanCommand.addNew)
        }
        guard var p = parseOne(s, clock: clock) else { return [.chatter] }
        // "essay to 5": a new time for it (or a new task then).
        if p.start == nil, p.end == nil, p.due == nil, let g = whole(#"(.+?)\s+to\s+(.+)"#, s), let t = time(g[2], clock: clock),
           let q = parseOne(g[1], clock: clock) { p = q; p.start = t }
        if isChatter(p.task) { return [.chatter] }
        if has(relational, p.task) { return [.ask(s)] }
        return [.add(p)]
    }

    /// "8", "8pm", "8:30", "14:00", "noon", "after lunch", "tonight", "now" as "HH:MM" (see `pick`). Nil unless the whole
    /// text is a time.
    static func time(_ text: String, clock: PlanClock? = nil) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        t = strip(t, #"^(?:the|about|around|like|roughly|approximately|approx|maybe|at|@)\s*"#)
        let firm = ["noon": 720, "midday": 720, "lunch": 720, "lunchtime": 720, "after lunch": 780, "midnight": 1440,
                    "dinner": 1110, "after dinner": 1170, "breakfast": 480, "after breakfast": 540]
        let fuzzy = ["tonight": 1200, "this evening": 1140, "evening": 1140, "this afternoon": 840, "afternoon": 840,
                     "this morning": 540, "morning": 540]
        if let m = firm[t] { return PlanClock.hhmm(m) }
        if let m = fuzzy[t] { return PlanClock.hhmm(clock?.now != nil ? max(m, clock!.start) : m) }
        if ["now", "right now", "asap", "rn", "right away", "immediately"].contains(t) { return clock?.now != nil ? PlanClock.hhmm(clock!.start) : nil }
        guard let p = parseOne("t at " + t, clock: clock), p.task.lowercased() == "t", p.end == nil, let s = p.start else { return nil }
        return s
    }
}

extension PlanParser {
    /// "travel jan 12", "travel day 1/12", "traveling tomorrow", "flight today": the travel day it marks ("yyyy-MM-dd",
    /// the next one on or after `now`'s day), or nil when the text isn't that.
    static func travelDay(_ text: String, now: Date = Date()) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        guard let g = whole(#"(?:travel(?:ing|ling)?|flight|flying)(?:\s+day)?\s+(?:on\s+)?(.+)"#, t) else { return nil }
        let cal = Calendar(identifier: .gregorian), day = cal.startOfDay(for: now), d = g[1]
        func key(_ x: Date) -> String { let c = cal.dateComponents([.year, .month, .day], from: x); return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!) }
        if d == "today" { return key(day) }
        if ["tomorrow", "tmrw", "tmr"].contains(d) { return cal.date(byAdding: .day, value: 1, to: day).map(key) }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        var month = 0, dom = 0
        if let m = whole(#"([a-z]{3})[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?"#, d), let i = months.firstIndex(of: m[1]) { month = i + 1; dom = Int(m[2]) ?? 0 }
        else if let m = whole(#"(\d{1,2})(?:st|nd|rd|th)?\s+([a-z]{3})[a-z]*"#, d), let i = months.firstIndex(of: m[2]) { month = i + 1; dom = Int(m[1]) ?? 0 }
        else if let m = whole(#"(\d{1,2})/(\d{1,2})"#, d) { month = Int(m[1]) ?? 0; dom = Int(m[2]) ?? 0 }
        guard (1...12).contains(month), (1...31).contains(dom) else { return nil }
        let year = cal.component(.year, from: day)
        for y in [year, year + 1] {
            guard let x = cal.date(from: DateComponents(year: y, month: month, day: dom)), cal.component(.day, from: x) == dom else { return nil }
            if x >= day { return key(x) }
        }
        return nil
    }
}
