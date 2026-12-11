import Foundation
import SwiftUI

// lockin 3.1: plans sized to the days you really have.
//
// - Capacity guard: your usual day is the median of your focused minutes over the last 14 full days. When a day's plan
//   is bigger, its summary says so ("· you usually do ~45 min") and offers Trim to fit. A warning, never a cap.
// - Light day: one toggle that trims the day to your usual day. After a 2 hr+ day it's on for the next day by itself
//   (the recap says so, and "Plan it full" undoes it).
// - Sweet-spot sizing: sessions lockin sized itself over 50 minutes become 30-45-minute pieces (TodoDoc.fit).
// - Prime time: hard or often-missed new sessions go in the hours you've kept sessions best lately.
// - The week planner's daily cap follows your usual day.
// All of it is computed from the log once a day.

enum Capacity {
    /// Your usual day: the median and the best of the last `days` full days.
    struct Usual: Equatable { var typical: Int; var best: Int; var days: Int }

    static let window = 14     // full days looked at
    static let minDays = 5     // fewer days of history than this: no usual day yet
    static let bigDay = 120    // a day this long makes the next one light

    /// The median and best focused minutes over the last `window` full days before `today` (days with nothing count
    /// as 0), counting only days since your first session. Nil until there are `minDays` of them.
    static func measure(days: [Date: Int], first: Date?, today: Date) -> Usual? {
        guard let first else { return nil }
        let cal = Calendar.current
        var vals: [Int] = []
        for i in 1...window {
            guard let d = cal.date(byAdding: .day, value: -i, to: today), d >= first else { break }
            vals.append(days[d] ?? 0)
        }
        guard vals.count >= minDays else { return nil }
        let s = vals.sorted(), n = s.count
        let median = n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2] + 1) / 2
        return Usual(typical: median, best: s.last ?? 0, days: n)
    }

    static func round5(_ m: Int) -> Int { max(5, Int((Double(m) / 5).rounded()) * 5) }
    /// What Trim to fit and a light day aim for: your usual day, at least 30 minutes.
    static func cap(_ typical: Int) -> Int { max(30, round5(typical)) }
    /// The week planner's most deadline work per day: your usual day rounded up to 15 minutes, at least an hour
    /// (4 hours until there's enough history).
    static func weekCap(_ typical: Int?) -> Int {
        guard let t = typical else { return 240 }
        return max(60, Int((Double(t) / 15).rounded(.up)) * 15)
    }

    /// Whether a session can be moved off the day by a trim: open, not started, not running, not a calendar event,
    /// repeat or habit, and not at a time you set.
    static func movable(_ t: Todo, keep: String?) -> Bool {
        !t.isDone && (t.spent ?? 0) == 0 && t.source == nil && !(t.pinned ?? false) && t.id != keep
    }

    /// A day trimmed to `budget` minutes of open sessions: the least important movable ones come off first (not due
    /// soon before due soon, easy before hard, latest first) until the rest fits. At least one open session stays.
    static func trim(_ items: [Todo], budget: Int, keep: String? = nil, daysLeft: (Todo) -> Int? = { _ in nil }) -> (kept: [Todo], moved: [Todo]) {
        func open(_ l: [Todo]) -> [Todo] { l.filter { !$0.isDone && !$0.isHabit } }
        var total = open(items).reduce(0) { $0 + $1.left }
        guard total > budget else { return (items, []) }
        let order = items.indices.filter { movable(items[$0], keep: keep) }.sorted { a, b in
            func key(_ i: Int) -> (Int, Int, Int) {
                let t = items[i]
                let urgent = daysLeft(t).map { $0 <= 1 ? 1 : 0 } ?? 0
                return (urgent, t.effort ?? Todo.weight(t.minutes), -i)
            }
            return key(a) < key(b)
        }
        var gone = Set<Int>()
        var openCount = open(items).count
        for i in order {
            guard total > budget, openCount > 1 else { break }
            gone.insert(i); total -= items[i].left; openCount -= 1
        }
        return (items.indices.filter { !gone.contains($0) }.map { items[$0] }, items.indices.filter { gone.contains($0) }.map { items[$0] })
    }
}

extension Todo {
    /// Sessions longer than this that lockin sized itself are split (sweet-spot sizing).
    static let sweetMax = 50
    /// lockin picked this session's length (a guess, or one sitting of a to-do list task, or the week planner's),
    /// rather than you typing it. Sessions from before 3.1 go by where they came from.
    var lockinSized: Bool { sized ?? (task_id != nil || isAuto) }
}

/// When you keep sessions best: the kept rate by start hour over the last 3 weeks.
enum PrimeTime {
    static let days = 21
    static let minSessions = 8
    static let span = 4         // hours in the window
    static let minInWindow = 3

    /// A session worth your best hours: hard (effort 3, or an hour or more when you didn't say) or missed before.
    static func wants(_ t: Todo) -> Bool { (t.effort ?? Todo.weight(t.minutes)) >= 3 || (t.missed ?? 0) >= 1 }

    /// Every finished session in the log: when it started and whether it was kept (see Stats.kept).
    static func sessions(log text: String) -> [(start: Date, kept: Bool)] {
        text.split(separator: "\n").compactMap { line in
            guard line.contains("\"block_end\""),
                  let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  o["type"] as? String == "block_end", o["how"] as? String != "replaced",
                  let ts = (o["ts"] as? String).flatMap(Stats.logTime.date(from:)) else { return nil }
            let m = (o["elapsed_min"] as? Int) ?? (o["focused_min"] as? Int) ?? 0
            return (ts.addingTimeInterval(-Double(m) * 60), Stats.kept(o))
        }
    }

    /// The `span`-hour window (start hour, end hour) with the best kept rate over the last `days` days, when it beats
    /// your overall rate. Nil with fewer than `minSessions` sessions.
    static func window(_ sessions: [(start: Date, kept: Bool)], now: Date = Date()) -> (from: Int, to: Int)? {
        let since = now.addingTimeInterval(-Double(days) * 86400)
        let recent = sessions.filter { $0.start >= since && $0.start <= now }
        guard recent.count >= minSessions else { return nil }
        var n = Array(repeating: 0, count: 24), k = Array(repeating: 0, count: 24)
        for s in recent {
            let h = Calendar.current.component(.hour, from: s.start)
            n[h] += 1; if s.kept { k[h] += 1 }
        }
        let overall = Double(k.reduce(0, +)) / Double(recent.count)
        var best: (from: Int, rate: Double, count: Int)?
        for h in 0...(24 - span) {
            let c = n[h..<h + span].reduce(0, +), kk = k[h..<h + span].reduce(0, +)
            guard c >= minInWindow else { continue }
            let r = Double(kk) / Double(c)
            if best == nil || r > best!.rate || (r == best!.rate && c > best!.count) { best = (h, r, c) }
        }
        guard let b = best, b.rate > overall else { return nil }
        return (b.from, b.from + span)
    }
}

@MainActor
enum CapacityCache {
    static var usual: (day: String, value: Capacity.Usual?)?
    static var prime: (day: String, value: (from: Int, to: Int)?)?
}

extension Engine {
    // MARK: your usual day

    /// Your usual day (see Capacity.measure), worked out once a day.
    func capacity() -> Capacity.Usual? {
        if let c = CapacityCache.usual, c.day == today() { return c.value }
        let st = stats()
        let u = Capacity.measure(days: st.days, first: st.first, today: Stats.today)
        CapacityCache.usual = (today(), u)
        return u
    }

    /// When the day's last open session ends (today only).
    func doneAround(_ day: PlanDay) -> Date? {
        guard day == .today else { return nil }
        return list(day).filter { !$0.isDone && !$0.isHabit }
            .compactMap { t in parsePlanTime(t.start ?? "", day: day.date()).map { $0.addingTimeInterval(Double(t.left * 60)) } }.max()
    }

    /// Your usual day (minutes, rounded) when the day's plan is bigger than it: open sessions, and today what you've
    /// already done too. Nil when it fits, for later days, or with the capacity guard off.
    func overCapacity(_ day: PlanDay) -> Int? {
        guard cfg.capacity_guard ?? true, !day.isLater, let u = capacity() else { return nil }
        let open = list(day).filter { !$0.isDone && !$0.isHabit }.reduce(0) { $0 + $1.left }
        let planned = open + (day == .today ? finishedToday() : 0)
        return planned > Capacity.cap(u.typical) ? Capacity.round5(u.typical) : nil
    }

    /// Trim to fit: the least important sessions come off the day until it fits your usual day (see Capacity.trim).
    /// To-do list sessions go back to the list (they're still on it); the rest move to the next day. Remembered, so
    /// "Plan it full" can put them back.
    func trimToFit(_ day: PlanDay, quiet: Bool = false) {
        guard !day.isLater, let u = capacity() else { return }
        let done = day == .today ? finishedToday() : 0
        let keep = day == .today ? block?.todoId : nil
        let due = Dictionary(listTasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let base = day.date()
        var d = TodoDoc.load()
        let r = Capacity.trim(d.list(day), budget: max(0, Capacity.cap(u.typical) - done), keep: keep) { t in
            t.task_id.flatMap { due[$0]?.lastWorkDay }.flatMap { Calendar.current.dateComponents([.day], from: base, to: $0).day }
        }
        guard !r.moved.isEmpty else { if !quiet { showPlanNote("It already fits your usual day") }; return }
        let next = PlanDay(day.offset + 1)
        let toNext = r.moved.filter { $0.task_id == nil }.map { t -> Todo in var x = t; x.start = ""; x.pinned = nil; return x }
        d.edit(day) { $0 = r.kept }
        if !toNext.isEmpty { d.edit(next) { $0 += toNext } }
        d.sortItems(); d.save(); reloadTodos()
        var all = trimmedStore
        all[day.key()] = (all[day.key()] ?? []) + r.moved
        trimmedStore = all
        let back = r.moved.count - toNext.count
        let parts = (toNext.isEmpty ? [] : ["\(toNext.count) to \(next.phrase)"]) + (back == 0 ? [] : ["\(back) back to your to-do list"])
        showPlanNote("Trimmed to your usual day (~\(fmtMinutes(Capacity.round5(u.typical)))): " + parts.joined(separator: ", "))
    }

    /// Puts back what Trim to fit took off a day (from the next day, or the to-do list).
    func restoreTrimmed(_ day: PlanDay) {
        var all = trimmedStore
        guard let moved = all[day.key()], !moved.isEmpty else { return }
        all[day.key()] = nil; trimmedStore = all
        var d = TodoDoc.load()
        let next = PlanDay(day.offset + 1)
        var back: [Todo] = []
        for t in moved {
            if t.task_id == nil {   // moved to the next day: only if it's still there, untouched
                guard let x = d.list(next).first(where: { $0.id == t.id }), !x.isDone, (x.spent ?? 0) == 0 else { continue }
                d.edit(next) { $0.removeAll { $0.id == t.id } }
            } else if d.list(day).contains(where: { $0.task_id == t.task_id && !$0.isDone }) { continue }
            var x = t; x.start = day == .today ? "00:00" : ""; x.pinned = nil   // timed after what's planned (see arrangeDay)
            back.append(x)
        }
        guard !back.isEmpty else { return }
        d.edit(day) { $0 += back }
        d.save(); reloadTodos()
        arrangeDay(day, reorder: false)
        var after = TodoDoc.load()
        let ids = Set(back.map(\.id))
        if after.list(day).contains(where: { ids.contains($0.id) && $0.start == "00:00" }) {
            after.edit(day) { for i in $0.indices where ids.contains($0[i].id) && $0[i].start == "00:00" { $0[i].start = "" } }
            after.save(); reloadTodos()
        }
        showPlanNote("Planned full: \(back.count) session\(back.count == 1 ? "" : "s") back on \(day.phrase)")
    }

    /// What Trim to fit took off each day ("yyyy-MM-dd"), for putting back. Only the last few days are kept.
    private var trimmedStore: [String: [Todo]] {
        get { UserDefaults.standard.data(forKey: "trimmedSessions").flatMap { try? JSONDecoder().decode([String: [Todo]].self, from: $0) } ?? [:] }
        set {
            let keep = newValue.filter { $0.key >= PlanDay.today.key() }
            UserDefaults.standard.set(try? JSONEncoder().encode(keep), forKey: "trimmedSessions")
        }
    }

    // MARK: light days

    /// "on" (you turned Light day on), "off" (off, or "Plan it full"), or nil (automatic) for each day.
    private var lightMarks: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "lightDays") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue.filter { $0.key >= PlanDay.today.key() }, forKey: "lightDays") }
    }

    /// The day before this one had 2 hours or more and light days after big ones are on.
    func lightByItself(_ day: PlanDay) -> Bool {
        guard cfg.light_after_big ?? true, !day.isLater, capacity() != nil else { return false }
        let st = stats()
        let before = Calendar.current.date(byAdding: .day, value: -1, to: day.date()) ?? day.date()
        return st.minutes(before) >= Capacity.bigDay
    }

    /// Whether a day is planned light: your toggle, else after a big day.
    func isLight(_ day: PlanDay) -> Bool {
        switch lightMarks[day.key()] {
        case "on"?: return true
        case "off"?: return false
        default: return lightByItself(day)
        }
    }

    /// The Light day toggle (and "Plan it full"). Today: on trims it now, off puts back what was trimmed. Tomorrow:
    /// it's trimmed when it becomes today.
    func setLightDay(_ on: Bool, day: PlanDay) {
        guard !day.isLater else { return }
        var m = lightMarks; m[day.key()] = on ? "on" : "off"; lightMarks = m
        objectWillChange.send()
        if day == .today {
            UserDefaults.standard.set(today(), forKey: "lightApplied")
            if on { trimToFit(.today) } else { restoreTrimmed(.today) }
        } else {
            showPlanNote(on ? "\(day.name) is planned light: it's trimmed to your usual day in the morning" : "\(day.name) is planned full")
        }
    }

    /// Once a day, when the day starts (or the morning screen comes up): a light day is trimmed to your usual day.
    func applyLightDayIfDue() {
        guard UserDefaults.standard.string(forKey: "lightApplied") != today(), isLight(.today) else { return }
        UserDefaults.standard.set(today(), forKey: "lightApplied")
        trimToFit(.today, quiet: true)
    }

    /// The recap's "Big day. Tomorrow is planned light." and its "Plan it full", after 2 hours or more.
    func lightRecap(_ st: Stats) -> (line: CardLine, button: CardButton)? {
        guard cfg.light_after_big ?? true, st.todayMinutes >= Capacity.bigDay, capacity() != nil,
              lightMarks[PlanDay.tomorrow.key()] != "off" else { return nil }
        return (CardLine(text: "Big day. Tomorrow is planned light.", bullet: false), CardButton(label: "Plan it full", action: .planFull))
    }

    // MARK: sweet-spot pieces

    /// The open, unstarted pieces of one cut-up task on a day, in order (more than one, or nothing).
    func loosePieces(_ group: String, day: PlanDay) -> [Todo] {
        let all = list(day).filter { $0.group == group }
        guard all.count > 1, all.allSatisfy({ !$0.isDone && ($0.spent ?? 0) == 0 && $0.id != block?.todoId }) else { return [] }
        return all.sorted { ($0.part ?? 0) < ($1.part ?? 0) }
    }

    /// The pieces chip's tap: a task's pieces joined back into one session, which then stays whole.
    func joinPieces(_ group: String, day: PlanDay) {
        var d = TodoDoc.load()
        var joined = false
        d.edit(day) { list in
            let ix = list.indices.filter { list[$0].group == group }
            guard ix.count > 1, ix.allSatisfy({ !list[$0].isDone && (list[$0].spent ?? 0) == 0 }) else { return }
            let first = ix.min { (list[$0].part ?? 0) < (list[$1].part ?? 0) }!
            var w = list[first]
            w.minutes = ix.reduce(0) { $0 + list[$1].minutes }
            w.task = w.wholeTask; w.group = nil; w.whole = nil; w.part = nil; w.parts = nil; w.full = nil; w.sized = false
            list[first] = w
            for i in ix.sorted(by: >) where i != first { list.remove(at: i) }
            joined = true
        }
        guard joined else { return }
        d.save(); reloadTodos()
        if !day.isLater { arrangeDay(day, reorder: false) }
    }

    // MARK: prime time

    /// Your best hours lately (see PrimeTime.window), worked out once a day from the log and written to prime.json
    /// for the helper's "Soonest".
    func primeWindow() -> (from: Int, to: Int)? {
        if let c = CapacityCache.prime, c.day == today() { return c.value }
        let text = (try? String(contentsOf: Paths.log, encoding: .utf8)) ?? ""
        let w = PrimeTime.window(PrimeTime.sessions(log: text))
        CapacityCache.prime = (today(), w)
        var out: [String: Any] = ["date": today()]
        if let w { out["from"] = w.from; out["to"] = w.to }
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]) {
            try? data.write(to: Paths.dir.appendingPathComponent("prime.json"))
        }
        return w
    }

    /// Today's best hours as times, while they're still ahead (nil with prime time off or not enough history).
    func primeSlot(now: Date = Date()) -> (start: Date, end: Date)? {
        guard cfg.prime_time ?? true, let w = primeWindow() else { return nil }
        let base = Stats.day(of: now)
        func at(_ h: Int) -> Date { base.addingTimeInterval(Double(h + (h < Stats.dayStartsAt ? 24 : 0)) * 3600) }
        let s = at(w.from), e = w.to > w.from ? at(w.to) : s.addingTimeInterval(Double(PrimeTime.span) * 3600)
        return e > now ? (s, e) : nil
    }
}

// MARK: - Views

/// "4 sessions · 3 hr 50 min · done around 9:40 PM", and when that's more than your usual day,
/// "· you usually do ~45 min" in orange with Trim to fit. Today's plan and the morning screen.
struct PlanSummary: View {
    @EnvironmentObject var e: Engine
    let day: PlanDay
    var size: CGFloat = 11.5
    var weight: Font.Weight = .regular

    var body: some View {
        let open = e.list(day).filter { !$0.isDone && !$0.isHabit }
        let mins = open.reduce(0) { $0 + $1.left }
        let end = e.doneAround(day).map { " · done around \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        let over = e.overCapacity(day)
        HStack(spacing: 8) {
            Text("\(open.count) session\(open.count == 1 ? "" : "s") · \(fmtMinutes(mins))\(end)\(over.map { Text(" · you usually do ~\(fmtMinutes($0))").foregroundColor(.orange) } ?? Text(""))")
                .font(.system(size: size, weight: weight)).foregroundStyle(.secondary).monospacedDigit()
                .help(e.capacity().map { "Your usual day: the middle of your last \($0.days) days. Best lately: \(fmtMinutes($0.best)). Just a heads-up, not a limit." } ?? "")
            if over != nil {
                Button("Trim to fit") { e.trimToFit(day) }
                    .buttonStyle(.plain).font(.system(size: size, weight: .semibold)).foregroundStyle(Theme.accent)
                    .disabled(e.planning)
                    .help("Moves the least important sessions to \(PlanDay(day.offset + 1).phrase) (to-do list ones back to the list) until the day fits")
            }
        }
    }
}

/// One toggle for a lighter day: the day is trimmed to your usual day. On by itself after a 2 hr+ day.
struct LightDayToggle: View {
    @EnvironmentObject var e: Engine
    let day: PlanDay
    var body: some View {
        if let u = e.capacity() {
            let auto = e.lightByItself(day)
            Toggle(isOn: Binding(get: { e.isLight(day) }, set: { e.setLightDay($0, day: day) })) {
                Label("Light day", systemImage: "leaf")
            }
            .toggleStyle(.button).controlSize(.small)
            .help((auto ? "On after a big day. " : "")
                  + "A light day fits your usual day (~\(fmtMinutes(Capacity.cap(u.typical)))): extra sessions move to \(PlanDay(day.offset + 1).phrase). Turn it off to plan it full")
        }
    }
}

/// "2 × 40" on the first piece of a task lockin split up; tap to join the pieces back into one session.
struct PiecesChip: View {
    @EnvironmentObject var e: Engine
    let t: Todo
    let day: PlanDay
    var body: some View {
        if let g = t.group {
            let pieces = e.loosePieces(g, day: day)
            if let first = pieces.first, first.id == t.id {
                let sizes = pieces.map(\.minutes)
                let label = Set(sizes).count == 1 ? "\(sizes.count) × \(sizes[0])" : sizes.map(String.init).joined(separator: " + ")
                Button { e.joinPieces(g, day: day) } label: {
                    Text(label).font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.accent.opacity(0.15)))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
                .help("lockin split this into \(sizes.count) shorter sessions. Click to make it one \(sizes.reduce(0, +))-min session again")
            }
        }
    }
}

/// Settings > Day: the 3.1 planning helpers, each on by default.
struct PlanSmartsSection: View {
    @EnvironmentObject var e: Engine
    var body: some View {
        Section {
            toggle("Say when a plan is bigger than my usual day", "capacity_guard", e.cfg.capacity_guard)
            toggle("Plan the day after a 2-hour day light", "light_after_big", e.cfg.light_after_big)
            toggle("Split long sessions lockin sizes into 30-45 min pieces", "sweet_spot", e.cfg.sweet_spot)
            toggle("Put hard or often-missed sessions in my best hours", "prime_time", e.cfg.prime_time)
        } header: { Text("Plan sizing") } footer: {
            Text("Your usual day is the middle of your last 14 days. lockin only warns and suggests: lengths you type stay as they are.")
        }
    }
    private func toggle(_ label: String, _ key: String, _ value: Bool?) -> some View {
        Toggle(label, isOn: Binding(get: { value ?? true }, set: { v in editConfig { $0[key] = v }; e.reloadConfig() }))
    }
}
