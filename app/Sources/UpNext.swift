import Foundation

/// "Co-op in 25m" next to the menu-bar ring: the next planned session's short name and the minutes until it starts,
/// only within an hour of it and never during a session. Worked out once a minute (Engine.minute).
enum UpNext {
    static let window = 60   // minutes before a start it shows

    /// "Co-op: finish the web UI" -> "Co-op"; long names are cut to 14 characters.
    static func shortName(_ task: String) -> String {
        var s = task
        for sep in [":", " - ", " – ", " (", ","] { if let r = s.range(of: sep) { s = String(s[..<r.lowerBound]) } }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { s = task.trimmingCharacters(in: .whitespaces) }
        return s.count > 14 ? String(s.prefix(13)).trimmingCharacters(in: .whitespaces) + "…" : s
    }

    /// The label for the soonest open session starting in 1-60 minutes, or nil.
    static func label(_ items: [Todo], now: Date = Date(), day: Date = Stats.day(of: Date())) -> String? {
        let next = items.filter { !$0.isDone && !$0.isHabit }
            .compactMap { t -> (Todo, Date)? in parsePlanTime(t.start ?? "", day: day).map { (t, $0) } }
            .filter { $0.1 > now }
            .min { $0.1 < $1.1 }
        guard let (t, at) = next else { return nil }
        let m = Int((at.timeIntervalSince(now) / 60).rounded(.up))
        guard m >= 1, m <= window else { return nil }
        return "\(shortName(t.task)) in \(m)m"
    }
}

extension Engine {
    func updateUpNext() {
        let v = block == nil && cfg.menu_countdown != false ? UpNext.label(todos) : nil
        if upNext != v { upNext = v }
    }
}
