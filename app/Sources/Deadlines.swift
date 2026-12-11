import Foundation
import SwiftUI

/// Deadlines from the calendar: events in the next two weeks that look like a test or a due date ("Physics final",
/// "Essay due") are offered as to-dos, one tap to add, one to dismiss. Never added on their own; each one is offered
/// once (added or dismissed, it's remembered).
enum DeadlineSuggest {
    struct Suggestion: Identifiable, Hashable {
        var title: String
        var day: String          // "yyyy-MM-dd"
        var at: String?          // "HH:MM", for a timed event
        var id: String { DeadlineSuggest.key(title, day) }
    }

    static let days = 14
    private static let seenKey = "deadlineSuggestionsSeen"

    static func key(_ title: String, _ day: String) -> String { title.lowercased() + "|" + day }

    /// An exam, final, midterm or quiz (see ListTask.examLike), or something due.
    static func looksLikeDeadline(_ title: String) -> Bool {
        ListTask.examLike(title) || title.range(of: #"(?i)\bdue\b"#, options: .regularExpression) != nil
    }

    /// The events worth offering: deadline-like, not repeating (a weekly quiz section is a class), not gone by, not
    /// already on the list (same title, or a task due that day sharing a word of 4+ letters), not offered before.
    static func suggestions(_ events: [CalEvent], tasks: [ListTask], seen: Set<String>, now: Date = Date()) -> [Suggestion] {
        let today = Stats.day(of: now)
        guard let until = Calendar.current.date(byAdding: .day, value: days, to: today) else { return [] }
        func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 }) }
        var out: [Suggestion] = []
        for ev in events.sorted(by: { $0.start < $1.start }) where !ev.recurring && looksLikeDeadline(ev.title) {
            let d = Stats.day(of: ev.allDay ? Calendar.current.startOfDay(for: ev.start).addingTimeInterval(12 * 3600) : ev.start)
            guard d >= today, d < until else { continue }
            let day = DateFormatter.ymd.string(from: d)
            let s = Suggestion(title: ev.title, day: day, at: ev.allDay ? nil : hhmm(ev.start))
            guard !seen.contains(s.id), !out.contains(where: { $0.id == s.id }) else { continue }
            let w = words(ev.title)
            let onList = tasks.contains { t in
                t.title.lowercased() == ev.title.lowercased() || (t.due == day && !w.isDisjoint(with: words(t.title)))
            }
            if !onList { out.append(s) }
        }
        return out
    }

    /// The to-do a suggestion becomes: the event's title, due that day (at its time, for a timed one).
    static func task(_ s: Suggestion, now: Date = Date()) -> ListTask {
        var t = ListTask(id: Todo.newId(), title: s.title, created: today(now))
        t.due = s.day; t.due_at = s.at
        return t
    }

    static var seen: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(300)), forKey: seenKey) }
    }

    /// The calendar's next two weeks, read once (off the main thread; see TasksView).
    static func upcomingEvents(now: Date = Date()) -> [CalEvent] {
        let today = Stats.day(of: now)
        return (0..<days).flatMap { n in Calendar.current.date(byAdding: .day, value: n, to: today).map { CalendarFeed.events(on: $0) } ?? [] }
    }

    /// One-tap due dates for a task that has none yet: Tomorrow, Fri, Next week (nil = "No date").
    static let quickDues = ["Tomorrow", "Fri", "Next week"]
}

extension Engine {
    /// A suggestion taken: on the list, and not offered again.
    func addSuggestedDeadline(_ s: DeadlineSuggest.Suggestion) {
        var t = DeadlineSuggest.task(s)
        t.minutes = Estimate.minutes(t.title); t.estimated = true
        editList { $0.insert(t, at: 0) }
        DeadlineSuggest.seen.insert(s.id)
        breakDownNext()
    }
    func dismissSuggestedDeadline(_ s: DeadlineSuggest.Suggestion) { DeadlineSuggest.seen.insert(s.id) }

    /// A one-tap due date ("Tomorrow", "Fri", "Next week"), or nil for "No date" (it stops offering).
    func setQuickDue(_ id: String, _ word: String?) {
        updateListTask(id) { t in
            guard let w = word else { t.due = ""; return }
            if let d = TaskList.dueDate(w) { t.due = DateFormatter.ymd.string(from: d); t.due_at = nil }
        }
    }
}

/// "Add as deadline?": calendar events that look like deadlines, above the to-do list. Read when the page opens.
struct DeadlineSuggestions: View {
    @EnvironmentObject var e: Engine
    @State private var events: [CalEvent] = []
    @State private var hidden: Set<String> = []   // taken or dismissed while the page is open

    private var shown: [DeadlineSuggest.Suggestion] {
        Array(DeadlineSuggest.suggestions(events, tasks: e.listTasks, seen: DeadlineSuggest.seen.union(hidden)).prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { s in
                HStack(spacing: 8) {
                    Image(systemName: "calendar.badge.plus").font(.system(size: 12)).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text("On your calendar " + label(s) + ". Add as a deadline?").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("Add") { hidden.insert(s.id); e.addSuggestedDeadline(s) }.buttonStyle(SecondaryButtonStyle())
                    Button { hidden.insert(s.id); e.dismissSuggestedDeadline(s) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Don't suggest this one")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.07)))
            }
        }
        .task {
            guard CalendarFeed.allowed, (e.cfg.calendar_mode ?? "ask") != "off" else { return }
            events = await Task.detached(priority: .utility) { DeadlineSuggest.upcomingEvents() }.value
        }
    }

    private func label(_ s: DeadlineSuggest.Suggestion) -> String {
        guard let d = DateFormatter.ymd.date(from: s.day) else { return "" }
        let t = ListTask(id: "", title: "", due: s.day)
        let n = t.daysLeft() ?? 0
        let day = n == 0 ? "today" : n == 1 ? "tomorrow" : d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return day + (s.at.map { " at " + clockLabel($0) } ?? "")
    }
}
