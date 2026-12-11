import SwiftUI

/// The week reset: on the first morning screen of a week (Monday, or the next day you're at the Mac up to Wednesday),
/// one screen closes last week and opens this one: hours, kept %, planned vs kept, the best time to start, the top
/// pull, parked ideas to keep or drop, this week's deadlines, then "Plan the week" (the normal morning screen). It
/// replaces that morning's screen rather than adding one. Off in Settings (Config.weekly_reset).
enum WeekReset {
    /// The Monday the week of `day` started on (local midnight), whatever the locale's first weekday.
    static func monday(of day: Date) -> Date {
        var cal = Calendar.current
        cal.firstWeekday = 2
        return cal.dateInterval(of: .weekOfYear, for: day)?.start ?? day
    }
    /// Whether this morning's screen is the week reset: on, not shown yet this week, Monday to Wednesday, and not the
    /// screen coming back for a missed start time.
    static func isDue(cfg: Config, state: AppState, now: Date = Date()) -> Bool {
        guard cfg.weekly_reset ?? true else { return false }
        let day = Stats.day(of: now), mon = monday(of: day)
        let n = Calendar.current.dateComponents([.day], from: mon, to: day).day ?? 0
        return n <= 2 && state.week_reset != DateFormatter.ymd.string(from: mon) && state.gate_again != today(now)
    }
    static func markShown(now: Date = Date()) {
        var s = AppState.load()
        s.week_reset = DateFormatter.ymd.string(from: monday(of: Stats.day(of: now)))
        s.save()
    }
}

/// Last week in numbers, from Stats and the log.
struct WeekReview: Equatable {
    var minutes = 0, prevMinutes = 0
    var kept = 0, ended = 0
    var planned = 0                       // sessions on the plan each morning (the morning screen's count), added up
    var bestWindow: (label: String, keptPct: Int)? = nil
    var topPull: (what: String, count: Int)? = nil
    var keptPct: Int? { ended > 0 ? Int((Double(kept) / Double(ended) * 100).rounded()) : nil }
    var isEmpty: Bool { minutes == 0 && ended == 0 && planned == 0 }

    static func == (a: WeekReview, b: WeekReview) -> Bool {
        a.minutes == b.minutes && a.prevMinutes == b.prevMinutes && a.kept == b.kept && a.ended == b.ended && a.planned == b.planned
            && a.bestWindow?.label == b.bestWindow?.label && a.bestWindow?.keptPct == b.bestWindow?.keptPct
            && a.topPull?.what == b.topPull?.what && a.topPull?.count == b.topPull?.count
    }

    /// When a session started, as a part of the day.
    static func window(_ hour: Int) -> String {
        switch hour {
        case 5..<12: return "mornings"
        case 12..<17: return "12–5 pm"
        case 17..<21: return "5–9 pm"
        default: return "after 9 pm"
        }
    }

    /// The week starting `weekStart` (a Monday, local midnight): minutes and kept sessions as Stats counts them, the rest
    /// from the log's lines that week.
    static func build(stats: Stats, log: String, weekStart: Date) -> WeekReview {
        let cal = Calendar.current
        var r = WeekReview()
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
        let prev = (1...7).compactMap { cal.date(byAdding: .day, value: -$0, to: weekStart) }
        r.minutes = days.reduce(0) { $0 + stats.minutes($1) }
        r.prevMinutes = prev.reduce(0) { $0 + stats.minutes($1) }
        r.kept = days.reduce(0) { $0 + stats.keptCount($1) }
        r.ended = days.reduce(0) { $0 + stats.ended($1) }
        guard let end = cal.date(byAdding: .day, value: 7, to: weekStart) else { return r }
        var planned: [Date: Int] = [:]
        var windows: [String: (minutes: Int, kept: Int, n: Int)] = [:]
        var pulls: [String: (name: String, n: Int)] = [:]
        for line in log.split(separator: "\n") {
            guard line.contains("\"gate_") || line.contains("\"block_end\"") || line.contains("\"blocked\"") || line.contains("\"drift\""),
                  let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let ts = (obj["ts"] as? String).flatMap(Stats.logTime.date(from:)) else { continue }
            let d = Stats.day(of: ts)
            guard d >= weekStart, d < end else { continue }
            switch obj["type"] as? String {
            case "gate_passed", "gate_skipped":
                if planned[d] == nil { planned[d] = obj["planned"] as? Int ?? 0 }   // the day's first look
            case "block_end":
                guard obj["how"] as? String != "replaced" else { break }
                let m = obj["focused_min"] as? Int ?? 0
                let start = ts.addingTimeInterval(-Double((obj["elapsed_min"] as? Int) ?? (obj["planned_min"] as? Int) ?? m) * 60)
                let w = window(cal.component(.hour, from: start))
                var x = windows[w] ?? (0, 0, 0)
                x.minutes += m; x.n += 1; if Stats.kept(obj) { x.kept += 1 }
                windows[w] = x
            case "blocked", "drift":
                guard obj["name"] as? String != "free time", let what = obj["what"] as? String, !what.isEmpty else { break }
                let key = what.lowercased()
                pulls[key] = (pulls[key]?.name ?? what, (pulls[key]?.n ?? 0) + 1)
            default: break
            }
        }
        r.planned = planned.values.reduce(0, +)
        if windows.values.reduce(0, { $0 + $1.n }) >= 2,
           let best = windows.filter({ $0.value.minutes > 0 }).max(by: { ($0.value.minutes, $1.key) < ($1.value.minutes, $0.key) }) {
            r.bestWindow = (best.key, Int((Double(best.value.kept) / Double(best.value.n) * 100).rounded()))
        }
        if let top = pulls.values.max(by: { ($0.n, $1.name) < ($1.n, $0.name) }), top.n >= 2 { r.topPull = (top.name, top.n) }
        return r
    }

    static func load(stats: Stats, now: Date = Date()) -> WeekReview {
        let mon = WeekReset.monday(of: Stats.day(of: now))
        let last = Calendar.current.date(byAdding: .day, value: -7, to: mon) ?? mon
        return build(stats: stats, log: (try? String(contentsOf: Paths.log, encoding: .utf8)) ?? "", weekStart: last)
    }
}

/// The week reset screen, in place of the morning screen's plan (see GateView).
struct WeekResetView: View {
    @EnvironmentObject var e: Engine
    var onDone: () -> Void
    @State private var review = WeekReview()

    private var parked: [ListTask] { e.listTasks.filter { !$0.isDone && $0.parked != nil } }
    private var deadlines: [ListTask] {
        e.listTasks.filter { t in !t.isDone && (t.daysLeft().map { (0...6).contains($0) } ?? false) }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
                Text("NEW WEEK").font(.system(size: 12, weight: .semibold)).tracking(1.2).foregroundStyle(.secondary)
                Text("Close last week, open this one").font(.system(size: 34, weight: .bold)).tracking(-0.6)
            }
            .padding(.top, 70)
            card {
                SectionLabel(text: "Last week")
                HStack(spacing: 10) {
                    tile(fmtMinutes(review.minutes), "focused" + (review.prevMinutes > 0 ? " · \(fmtMinutes(review.prevMinutes)) the week before" : ""))
                    tile(review.keptPct.map { "\($0)%" } ?? "–", "kept" + (review.ended > 0 ? " · \(review.kept) of \(review.ended)" : ""))
                    if review.planned > 0 { tile("\(review.kept)/\(review.planned)", "planned sessions kept") }
                }
                if let w = review.bestWindow {
                    line("sun.max.fill", "Best time to start: \(w.label) (\(w.keptPct)% kept)")
                }
                if let p = review.topPull {
                    line("hand.raised.fill", "Top pull: \(p.what) (\(p.count) time\(p.count == 1 ? "" : "s"))")
                }
            }
            .padding(.top, 30)
            if !parked.isEmpty {
                card {
                    SectionLabel(text: "Parked ideas")
                    ForEach(parked) { t in
                        HStack(spacing: 10) {
                            Text(t.title).font(.system(size: 14)).lineLimit(1)
                            Spacer(minLength: 8)
                            Button("Drop") { e.deleteListTask(t.id) }.buttonStyle(SecondaryButtonStyle())
                            Button("Keep") { e.updateListTask(t.id) { $0.parked = nil } }.buttonStyle(SecondaryButtonStyle())
                                .help("Make it a normal to-do")
                        }
                    }
                }
                .padding(.top, 14)
            }
            if !deadlines.isEmpty {
                card {
                    SectionLabel(text: "Due this week")
                    ForEach(deadlines) { t in
                        HStack(spacing: 10) {
                            Image(systemName: t.isExam ? "graduationcap.fill" : "flag.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.flame)
                            Text(t.title).font(.system(size: 14)).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(t.dueLabel()).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 14)
            }
            Button { planWeek() } label: { Label("Plan the week", systemImage: "calendar") }
                .buttonStyle(PrimaryButtonStyle(large: true))
                .padding(.top, 22)
        }
        .onAppear {
            review = WeekReview.load(stats: e.stats())
            WeekReset.markShown()
        }
    }

    private func planWeek() {
        if (e.cfg.week_plan ?? true) && e.listTasks.contains(where: { !$0.isDone && $0.dueDate != nil }) { e.planWeek(quiet: true) }
        onDone()
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.08)))
    }
    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(Theme.number(22, .semibold)).monospacedDigit()
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.05)))
    }
    private func line(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accent).frame(width: 16)
            Text(text).font(.system(size: 13.5))
        }
    }
}
