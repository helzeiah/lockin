import Foundation

/// The AI planner on Apple Intelligence. The on-device model is small: asked to rewrite a whole timed plan it tends to
/// hand back the old one. So it does the part it's good at, reading what you said, and answers with edits ("done 2",
/// "3 before 1", "free at 20:00", "add gym 45 at 18:00"). lockin applies them and does the timing itself, the same way
/// it times everything else. Pure, so tests run it on canned answers.
struct PlanOp: Equatable {
    var action: String      // see PlanOps.actions
    var item: String = ""   // the plan item it's about, by name (or its number); add: the new task in their words
    var other: String = ""  // before/after: the other plan item, by name or number
    var minutes: Int = 0    // add/resize: how long (0 = not said)
    var time: String = ""   // add/move/free: when ("HH:MM", or anything PlanParser.time reads)
}

enum PlanOps {
    static let actions = ["add", "done", "not_done", "remove", "move", "before", "after", "swap", "first", "last", "resize", "tomorrow",
                          "free", "prioritize", "none"]

    /// The prompt: the day's plan numbered, the to-do list as T1..., the calendar, the time, a few examples.
    static func prompt(_ text: String, items: [Todo], list: [ListTask], events: [CalEvent], day: PlanDay, now: Date,
                       dayEnd: Date, chat: [ChatMsg]) -> String {
        let plan = items.enumerated().map { i, t in
            let when = clockLabel(t.start).isEmpty ? "any time" : hhmm(parseHHMM(t.start ?? "", on: now) ?? now)
            return "- \(t.task) · \(t.left) min · \(t.isDone ? "done" : when)"
        }.joined(separator: "\n")
        let todo = list.prefix(12).enumerated().map { i, t in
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

    /// What applying the edits did: the new plan for the day, what moves to tomorrow, list tasks to plan, and whether
    /// the times need redoing in the new order (from `freeAt` if they said when they're free).
    struct Outcome {
        var items: [Todo]
        var toTomorrow: [Todo] = []
        var fromList: [ListTask] = []
        var retime = false
        var freeAt: String? = nil
        var prioritize = false
        var notes: [String] = []
    }

    /// Reads a time the model wrote ("20:00", "8pm", "8:30 PM"), in 24h "HH:MM".
    static func time(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if let d = parseHHMM(t) { return hhmm(d) }
        return PlanParser.time(t)
    }

    /// The plan item a name means: its number, else most shared words (by letters), with a bonus when one name holds
    /// the other. Nil when nothing's close.
    static func resolve(_ name: String, in items: [Todo]) -> Int? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let k = Int(n.trimmingCharacters(in: CharacterSet(charactersIn: "#. "))), k >= 1, k <= items.count { return k - 1 }
        guard !n.isEmpty else { return nil }
        let qw = TaskMatch.words(n), ql = n.lowercased()
        var best: (Int, Int)?
        for (i, t) in items.enumerated() {
            let tl = t.task.lowercased()
            var score = TaskMatch.words(t.task).intersection(qw).reduce(0) { $0 + $1.count }
            if tl == ql { score += 50 } else if tl.contains(ql) || ql.contains(tl) { score += 10 }
            if score >= 3, score > (best?.1 ?? 0) { best = (i, score) }
        }
        return best?.0
    }
    /// A to-do list task a name means. Stricter than for plan items: most of the name's words have to match, so a new
    /// task that shares one word with a list task ("review notes") stays new.
    static func resolve(_ name: String, in list: [ListTask]) -> ListTask? {
        let qw = TaskMatch.words(name)
        guard !qw.isEmpty else { return nil }
        let need = max(1, Int((Double(qw.count) * 0.67).rounded(.up)))
        // "lin alg" counts for "linear algebra": a word matches when one starts with the other (3+ letters).
        func hits(_ title: String) -> Int {
            let tw = TaskMatch.words(title)
            return qw.filter { q in tw.contains { t in t == q || (min(t.count, q.count) >= 3 && (t.hasPrefix(q) || q.hasPrefix(t))) } }.count
        }
        return list.map { ($0, hits($0.title)) }.filter { $0.1 >= need }.max { $0.1 < $1.1 }?.0
    }

    /// A time the model wrote, in 24h "HH:MM". A morning time that's already gone by today ("8" said at 6pm, "4:30"
    /// at lunch) means the afternoon or evening one.
    static func time(_ s: String, now: Date) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let hm = parseHHMM(t).map(hhmm) ?? PlanParser.time(t), let d = parseHHMM(hm, on: now) else { return nil }
        if d < now, Calendar.current.component(.hour, from: d) < 12, let pm = Calendar.current.date(byAdding: .hour, value: 12, to: d), pm > now { return hhmm(pm) }
        return hm
    }

    /// Plan items named in what they said, in the order they come up ("do spanish after stats" → Spanish, Stats).
    static func mentioned(_ text: String, in items: [Todo]) -> [Int] {
        let lower = text.lowercased()
        var hits: [(Int, String.Index)] = []
        for (i, t) in items.enumerated() {
            // The item's first distinctive word that appears in the message.
            let words = TaskMatch.words(t.task).filter { $0.count >= 3 }.sorted { $0.count > $1.count }
            if let at = words.compactMap({ lower.range(of: $0)?.lowerBound }).min() { hits.append((i, at)) }
        }
        return hits.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// Plain edits the plan box already understands without any AI ("push X to tomorrow", "done X", "X at 3pm",
    /// "make X 30 min", "free at 8"): exact and instant. Nil when any part needs the model.
    static func direct(_ text: String, items: [Todo], now: Date = Date()) -> [PlanOp]? {
        // "add laundry and call mom 15": two tasks.
        let segments = text.components(separatedBy: CharacterSet(charactersIn: "\n,;")).flatMap { seg -> [String] in
            guard seg.range(of: #"(?i)^\s*(add|also|plus)\s"#, options: .regularExpression) != nil else { return [seg] }
            return seg.components(separatedBy: " and ").enumerated().map { $0.offset == 0 ? $0.element : "add " + $0.element }
        }
        let commands = PlanParser.commands(segments.joined(separator: "\n"))
        guard !commands.isEmpty else { return nil }
        var ops: [PlanOp] = []
        func name(_ q: String) -> String? { resolve(q, in: items).map { items[$0].task } }
        // Words that make a line more than a plain task: the model reads those.
        let relational = #"(?i)\b(before|after|first|last|swap|instead|rearrange|reorder|priorit|then|so that|everything|the rest|my day|tomorrow|can you|could you|please|should|why|what)\b"#
        for c in commands {
            switch c {
            case .done(let q):
                // "did stats and reading": each one.
                let parts = q.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }
                let names = parts.compactMap(name)
                guard names.count == parts.count else { return nil }
                ops += names.map { PlanOp(action: "done", item: $0) }
            case .remove(let q): guard let n = name(q) else { return nil }; ops.append(PlanOp(action: "remove", item: n))
            case .tomorrow(let q): guard let n = name(q) else { return nil }; ops.append(PlanOp(action: "tomorrow", item: n))
            case .move(let q, let t):
                if q.range(of: #"(?i)^(everything|all|the rest|it all|my day|everything back)\b"#, options: .regularExpression) != nil { ops.append(PlanOp(action: "free", time: t)); continue }
                guard let n = name(q) else { return nil }; ops.append(PlanOp(action: "move", item: n, time: t))
            case .resize(let q, let m): guard let n = name(q) else { return nil }; ops.append(PlanOp(action: "resize", item: n, minutes: m))
            case .startFrom(let t): ops.append(PlanOp(action: "free", time: t))
            case .add(let p):
                // "start reading at 4:30", "reading at 4": a time for something already on the plan.
                let q = p.task.replacingOccurrences(of: #"(?i)^(start|do|begin|put|have)\s+"#, with: "", options: .regularExpression)
                if p.minutes == nil, let t = p.start, let n = name(q) { ops.append(PlanOp(action: "move", item: n, time: t)); continue }
                // A plain new task ("add review notes 30", "gym 45 at 6pm"): added as typed.
                if p.task.lowercased().hasPrefix("i'm ") || p.task.lowercased().hasPrefix("im ") || p.task.lowercased().hasPrefix("i am ") { continue }   // chatter
                let explicit = p.task.range(of: #"(?i)^(add|also|plus)\s+"#, options: .regularExpression) != nil
                guard p.task.range(of: relational, options: .regularExpression) == nil, explicit || p.minutes != nil || name(q) == nil else { return nil }
                let task = p.task.replacingOccurrences(of: #"(?i)^(add|also|plus)\s+"#, with: "", options: .regularExpression)
                ops.append(PlanOp(action: "add", item: task, minutes: p.minutes ?? 0, time: p.start ?? ""))
            }
        }
        return ops.isEmpty ? nil : ops
    }

    /// Fixes the model's slips using their own words: "before"/"after" between the two items they named, "after"
    /// a time range ("class 3-4:30") means its end, a single time they said beats the model's, "tomorrow" means
    /// tomorrow, "last" or "end" means last.
    static func repair(_ ops: [PlanOp], text: String, items: [Todo]) -> [PlanOp] {
        let lower = text.lowercased()
        let said = PlanParser.parseOne(text)?.start
        let named = mentioned(text, in: items)
        let relation = lower.range(of: #"\b(before|after)\b"#, options: .regularExpression).map { String(lower[$0]) }
        var rangeEnd: String?
        if let r = lower.range(of: #"\d{1,2}(:\d{2})?\s*(am|pm)?\s*(-|–|to|until|till)\s*\d{1,2}(:\d{2})?\s*(am|pm)?"#, options: .regularExpression) {
            let end = lower[r].split(whereSeparator: { "-–".contains($0) || $0 == " " }).last.map(String.init) ?? ""
            rangeEnd = PlanParser.time(end)
        }
        return ops.map { op in
            var o = op
            if ["move", "first", "last"].contains(o.action), lower.contains("tomorrow") { o.action = "tomorrow" }
            else if o.action == "move", relation == "after", let end = rangeEnd { o.time = end }
            else if ["move", "first", "last"].contains(o.action), let rel = relation, named.count == 2 {
                o.action = rel; o.item = items[named[0]].task; o.other = items[named[1]].task
            }
            else if o.action == "move", let t = said { o.time = t }
            else if o.action == "move", lower.range(of: #"\b(last|end)\b"#, options: .regularExpression) != nil { o.action = "last" }
            else if o.action == "free", let t = said { o.time = t }
            return o
        }
    }

    /// Questions ("what should I do next?") change nothing.
    static func isQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasSuffix("?") && t.range(of: #"^(what|which|how|should|when|why|is|am|do i|can i)\b"#, options: .regularExpression) != nil
    }

    static func apply(_ ops: [PlanOp], to items: [Todo], list: [ListTask], text: String = "", now: Date = Date(), newId: () -> String = Todo.newId) -> Outcome {
        var out = Outcome(items: items)
        if isQuestion(text) { return out }
        // The small model mixes up which item moves. When exactly two plan items are named, the one said first moves.
        let named = mentioned(text, in: items)
        let lower = text.lowercased()
        let relation = lower.range(of: #"\b(before|after)\b"#, options: .regularExpression).map { String(lower[$0]) }
        let ops = ops.map { op -> PlanOp in
            guard ["before", "after", "swap"].contains(op.action), named.count == 2 else { return op }
            var o = op; o.item = items[named[0]].task; o.other = items[named[1]].task
            if o.action != "swap", let r = relation { o.action = r }   // and the word they used decides which side
            return o
        }
        func index(_ name: String) -> Int? { resolve(name, in: items).flatMap { k in out.items.firstIndex { $0.id == items[k].id } } }
        for op in ops.prefix(30) {
            switch op.action {
            case "done", "not_done", "undo":
                guard let i = index(op.item) else { continue }
                out.items[i].done = op.action == "done"
                out.notes.append((op.action == "done" ? "Done: " : "Not done: ") + out.items[i].task)
            case "remove":
                guard let i = index(op.item) else { continue }
                out.notes.append("Removed " + out.items[i].task); out.items.remove(at: i)
            case "tomorrow":
                guard let i = index(op.item), !out.items[i].isDone else { continue }
                var t = out.items.remove(at: i); t.start = ""; t.pinned = nil
                out.toTomorrow.append(t); out.notes.append(t.task + " → tomorrow")
            case "move" where time(op.time, now: now) == nil, "first", "last":   // "to the front" without a time
                guard let i = index(op.item) else { continue }
                var t = out.items.remove(at: i); t.pinned = nil; if t.start?.isEmpty ?? true { t.start = "00:00" }
                if op.action == "last" { out.items.append(t) } else { out.items.insert(t, at: out.items.firstIndex { !$0.isDone } ?? out.items.count) }
                out.retime = true; out.notes.append("\(t.task) \(op.action == "last" ? "last" : "next")")
            case "move":
                guard let i = index(op.item), let s = time(op.time, now: now) else { continue }
                out.items[i].start = s; out.items[i].pinned = true; out.retime = true
                out.notes.append("\(out.items[i].task) → \(clockLabel(s))")
            case "resize":
                guard let i = index(op.item), op.minutes >= 5 else { continue }
                out.items[i].minutes = min(op.minutes, 480) + (out.items[i].spent ?? 0)
                out.notes.append("\(out.items[i].task): \(op.minutes) min"); out.retime = true
            case "swap":
                guard let i = index(op.item), let j = index(op.other), i != j else { continue }
                var a = out.items[i], b = out.items[j]
                swap(&a.start, &b.start); a.pinned = nil; b.pinned = nil
                if a.start?.isEmpty ?? true { a.start = "00:00" }; if b.start?.isEmpty ?? true { b.start = "00:00" }
                out.items[i] = b; out.items[j] = a
                out.retime = true; out.notes.append("Swapped \(a.task) and \(b.task)")
            case "before", "after":
                guard let i = index(op.item), let j0 = index(op.other), i != j0 else { continue }
                let otherId = out.items[j0].id, otherName = out.items[j0].task
                var t = out.items.remove(at: i); t.pinned = nil; if t.start?.isEmpty ?? true { t.start = "00:00" }
                let j = out.items.firstIndex { $0.id == otherId } ?? 0
                out.items.insert(t, at: op.action == "before" ? j : j + 1)
                out.retime = true
                out.notes.append("\(t.task) \(op.action) \(otherName)")
            case "add", "list":
                // A task already on the to-do list goes on the plan from there (keeping its deadline and progress).
                if let lt = resolve(op.item, in: list), !out.fromList.contains(lt) { out.fromList.append(lt); out.notes.append("Added " + lt.title); continue }
                // What they typed often carries the length and time ("gym 45 at 6pm"): read it with the plan parser too.
                let parsed = PlanParser.parseOne(op.item)
                let name = parsed?.task ?? op.item.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, !out.items.contains(where: { !$0.isDone && $0.task.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
                let minutes = op.minutes >= 5 ? min(op.minutes, 480) : (parsed?.minutes ?? Estimate.minutes(name))
                let start = time(op.time, now: now) ?? parsed?.start
                var t = Todo(id: newId(), task: name, minutes: minutes, start: start ?? "00:00")
                if start != nil { t.pinned = true }   // otherwise timed after what's already there
                out.items.append(t); out.retime = true
                out.notes.append("Added " + name)
            case "free":
                guard let s = time(op.time, now: now) else { continue }
                out.freeAt = s; out.retime = true; out.notes.append("Re-timed from \(clockLabel(s))")
            case "prioritize":
                if !out.prioritize { out.prioritize = true; out.notes.append("Hardest and most urgent first") }
            default: continue
            }
        }
        return out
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
