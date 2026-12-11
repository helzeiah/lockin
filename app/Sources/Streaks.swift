import Foundation

// Never miss twice. A day keeps the streak going with `streak_min` focused minutes (25 by default; separate from the
// daily goal, which still pays its +25 XP) or one kept session. One missed day is forgiven; a second in a row breaks
// it, unless a freeze covers it. A 2-hour day banks a freeze (two held at most). Travel days don't count either way.
// Today never breaks it: it isn't over yet.

struct StreakState: Equatable {
    var current = 0        // counted days in the run going now
    var best = 0
    var freezes = 0        // held right now
    var missesInRow = 0    // missed days since the last counted one (forgiven, or covered by a freeze)
    /// Yesterday (or the last day before it that wasn't travel) was a zero and the run is still alive: today keeps it.
    var rescue: Bool { current > 0 && missesInRow > 0 }
}

enum StreakRule {
    static let freezeMinutes = 120
    static let maxFreezes = 2

    /// Walks every day from `first` through `today`. `onRun` hears the run length on each counted day (for badges).
    static func walk(first: Date?, today: Date, counts: (Date) -> Bool, big: (Date) -> Bool, travel: (Date) -> Bool,
                     onRun: ((Date, Int) -> Void)? = nil) -> StreakState {
        var s = StreakState()
        guard var d = first else { return s }
        let cal = Calendar.current
        while d <= today {
            defer { d = cal.date(byAdding: .day, value: 1, to: d) ?? today.addingTimeInterval(86400) }
            if counts(d) {
                s.current += 1; s.missesInRow = 0
                if big(d) { s.freezes = min(maxFreezes, s.freezes + 1) }
                s.best = max(s.best, s.current)
                onRun?(d, s.current)
                continue
            }
            if d == today || travel(d) { continue }      // not over yet / frozen
            guard s.current > 0 else { continue }
            s.missesInRow += 1
            if s.missesInRow == 1 { continue }            // one miss is forgiven
            if s.freezes > 0 { s.freezes -= 1; continue } // a freeze covers the second
            s.current = 0; s.missesInRow = 0
        }
        return s
    }
}

extension Stats {
    /// A day keeps the streak: enough minutes, or a kept session.
    func streakCounts(_ d: Date) -> Bool { minutes(d) >= streakMin || keptCount(d) > 0 }

    var streakState: StreakState {
        StreakRule.walk(first: first, today: Stats.today, counts: streakCounts, big: { self.minutes($0) >= StreakRule.freezeMinutes },
                        travel: { self.travel.contains($0) })
    }
    var freezes: Int { streakState.freezes }

    // MARK: honest record (restarts, planned vs kept)

    func restartCount(_ d: Date) -> Int { restarts[d] ?? 0 }
    private func weekTotal(_ m: [Date: Int]) -> Int { week.reduce(0) { $0 + (m[$1.date] ?? 0) } }
    var weekRestarts: Int { weekTotal(restarts) }
    /// Planned sessions this week: each day, what the morning screen saw planned, or the plan items started or missed
    /// if that's more.
    var weekPlanned: Int {
        week.reduce(0) { n, day in
            let d = day.date
            return n + max(gatePlanned[d] ?? 0, (planTouched[d]?.count ?? 0) + (missed[d] ?? 0))
        }
    }
    /// Plan items kept (ran their planned length) this week.
    var weekKeptPlanned: Int { week.reduce(0) { $0 + (planKept[$1.date]?.count ?? 0) } }

    /// The line on the Stats page: "This week: 4 of 11 planned sessions kept (36%)".
    var plannedVsKeptLine: String? {
        let k = weekKeptPlanned, p = max(weekPlanned, k)
        guard p > 0 else { return nil }
        return "Planned vs kept this week: \(k) of \(p) planned session\(p == 1 ? "" : "s") kept (\(k * 100 / p)%)"
    }

    /// Counts one log line (already checked: signed and valid, or old enough). Shared by the live log and the archives.
    mutating func tally(_ obj: [String: Any], ts: Date, blocks: inout [String: Int]) {
        let d = Stats.day(of: ts)
        switch obj["type"] as? String {
        case "block_end":
            let m = (obj["focused_min"] as? Int) ?? 0
            for p in Stats.split(obj, at: ts) { add(p.minutes, day: p.day) }
            if m > 0 { blocks[(obj["name"] as? String) ?? "Other", default: 0] += m }
            if Stats.kept(obj) { kept[d, default: 0] += 1 }
            else if obj["how"] as? String != "replaced" { endedEarly[d, default: 0] += 1 }
            if let todo = obj["todo"] as? String {
                planTouched[d, default: []].insert(todo)
                if Stats.kept(obj) { planKept[d, default: []].insert(todo) }
            }
        case "block_restart": restarts[d, default: 0] += 1
        case "gate_skipped":
            if Travel.isTravelReason(obj["reason"] as? String ?? "") { travel.insert(d) } else { skips[d, default: 0] += 1 }
            gatePlanned[d] = max(gatePlanned[d] ?? 0, obj["planned"] as? Int ?? 0)
        case "gate_passed": gatePlanned[d] = max(gatePlanned[d] ?? 0, obj["planned"] as? Int ?? 0)
        case "pass": passes[d, default: 0] += 1
        case "missed": missed[d, default: 0] += 1
        case "travel":
            if let k = obj["day"] as? String, let day = DateFormatter.ymd.date(from: k) {
                let start = Calendar.current.startOfDay(for: day)
                if obj["on"] as? Bool == false { travel.remove(start) } else { travel.insert(start) }
            }
        default: break
        }
    }

    /// Missed sessions on travel days don't count; skipped mornings that were travel neither.
    mutating func dropTravelMisses() {
        for d in travel { missed[d] = nil }
    }
}

extension Engine {
    /// The evening reminder, by the streak rule: nil when today already keeps it (or there's nothing to keep and the
    /// week's goal is met). Its session length: what's left of the streak minutes, 25 at least.
    func streakReminderText(_ st: Stats) -> (title: String, subtitle: String, minutes: Int)? {
        guard !st.streakCounts(Stats.today) else { return nil }
        let s = st.streakState
        guard s.current > 0 || st.weekDaysCounted < st.weekGoal else { return nil }
        let need = max(1, st.streakMin - st.todayMinutes), minutes = max(need, 25)
        if s.rescue && s.freezes == 0 {
            return ("Keep your \(s.current)-day streak", "Yesterday was a zero. One \(minutes)-min session keeps your streak.", minutes)
        }
        let title = s.current > 0 ? "Keep your \(s.current)-day streak" : "Put today on the board"
        let sub = st.todayMinutes > 0 ? "\(need) more minutes, or one kept session, keeps it going."
                                      : "One \(minutes)-minute session keeps it going. \(st.weekDaysCounted)/\(st.weekGoal) days this week."
        return (title, sub, minutes)
    }
}
