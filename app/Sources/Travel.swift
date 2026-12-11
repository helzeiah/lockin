import Foundation

// Travel mode. "travel jan 12" in the plan box, or skipping the morning screen with a reason that says travel or flight,
// marks a travel day: no morning screen, no missed sessions, and the streak is frozen (neither kept nor broken).
// Kept in the log as {"type": "travel", "day": "yyyy-MM-dd", "on": true}. A home time zone (Settings) adds that zone's
// time to calendar events and deadlines while you're somewhere else ("· 9:00 AM ET").

enum Travel {
    static func isTravelReason(_ s: String) -> Bool {
        s.range(of: #"(?i)\b(?:travel\w*|flight\w*|flying|fly)\b"#, options: .regularExpression) != nil
    }

    private static var cache: (stamp: String, days: Set<String>)?
    /// Travel days ("yyyy-MM-dd"), from the log. Read again only when the log changes.
    static func days() -> Set<String> {
        let stamp = LogStamp.current()
        if let c = cache, c.stamp == stamp { return c.days }
        var out = Set<String>()
        let text = (try? String(contentsOf: Paths.log, encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") where line.contains("\"travel\"") || line.contains("\"gate_skipped\"") {
            guard let e = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            switch e["type"] as? String {
            case "travel":
                guard let d = e["day"] as? String else { continue }
                if e["on"] as? Bool == false { out.remove(d) } else { out.insert(d) }
            case "gate_skipped":
                if isTravelReason(e["reason"] as? String ?? ""), let ts = (e["ts"] as? String).flatMap(Stats.logTime.date(from:)) {
                    out.insert(DateFormatter.ymd.string(from: Stats.day(of: ts)))
                }
            default: continue
            }
        }
        cache = (stamp, out)
        return out
    }
    static func isTravel(_ day: String = today()) -> Bool { days().contains(day) }

    static func mark(_ day: String, on: Bool = true) {
        appendLog(["type": "travel", "day": day, "on": on])
    }
}

/// The UTC offset now, as "+01:00": new log lines carry it in "tz" ("ts" stays local time, as always).
func utcOffset(_ d: Date = Date(), zone: TimeZone = .current) -> String {
    let s = zone.secondsFromGMT(for: d), a = abs(s)
    return String(format: "%@%02d:%02d", s < 0 ? "-" : "+", a / 3600, (a % 3600) / 60)
}

enum HomeTime {
    /// Zones offered in Settings ("" = off). Your Mac's own zone is added when it isn't one of these.
    static let choices = ["", "America/New_York", "America/Chicago", "America/Denver", "America/Los_Angeles", "America/Anchorage",
                          "Pacific/Honolulu", "America/Sao_Paulo", "Europe/London", "Europe/Paris", "Africa/Johannesburg",
                          "Asia/Dubai", "Asia/Kolkata", "Asia/Singapore", "Asia/Tokyo", "Australia/Sydney"]

    static func name(_ id: String) -> String {
        guard let z = TimeZone(identifier: id) else { return "Off" }
        return (z.localizedName(for: .generic, locale: .current) ?? id) + " (\(zoneShort(z, at: Date())))"
    }

    /// "ET" for EST/EDT and the other US zones; otherwise the zone's own short name ("GMT+1").
    static func zoneShort(_ z: TimeZone, at d: Date) -> String {
        let a = z.abbreviation(for: d) ?? ""
        let us = ["EST", "EDT", "CST", "CDT", "MST", "MDT", "PST", "PDT", "AKST", "AKDT", "HST"]
        if us.contains(a) { return a.count == 4 ? String(a.prefix(2)) + "T" : String(a.prefix(1)) + "T" }
        return a
    }

    /// " · 9:00 AM ET" when the home zone is set and differs from where the Mac is now; "" otherwise.
    static func suffix(_ d: Date, home: String?, current: TimeZone = .current) -> String {
        guard let id = home, !id.isEmpty, let z = TimeZone(identifier: id), z.secondsFromGMT(for: d) != current.secondsFromGMT(for: d) else { return "" }
        let f = DateFormatter(); f.timeZone = z; f.dateStyle = .none; f.timeStyle = .short
        return " · \(f.string(from: d)) \(zoneShort(z, at: d))"
    }
}

extension Engine {
    var homeSuffix: (Date) -> String { let h = cfg.home_tz; return { HomeTime.suffix($0, home: h) } }

    /// "travel jan 12" typed in the plan box: marked, and nothing else of it goes to the plan.
    func takeTravel(_ text: String) -> String {
        guard let day = PlanParser.travelDay(text, now: Stats.day(of: Date())) else { return text }
        Travel.mark(day)
        statsCache = nil
        let label = DateFormatter.ymd.date(from: day).map { $0.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) } ?? day
        showPlanNote("Travel day: \(label). No morning screen, no misses, and your streak is frozen")
        return ""
    }
}
