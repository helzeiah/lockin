import Foundation

/// "Park it" on the cover: an idea that pulled you away goes on the to-do list, marked parked, and you're back at work.
/// Parked ideas nobody touched for two weeks are archived (ticked off with a note; untick to bring one back).
/// Also the away card's "Phone" button: a phone pull, on the record for the recap.
extension Engine {
    nonisolated static let parkedKeepDays = 14

    /// Adds the idea to the to-do list (top, marked parked, no due date so it isn't asked about) and logs it.
    /// Returns the new task, or nil for empty text.
    @discardableResult func parkIdea(_ text: String) -> ListTask? {
        let title = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !title.isEmpty else { return nil }
        let t = Engine.parkedTask(title)
        editList { $0.insert(t, at: 0) }
        appendLog(["type": "parked", "id": t.id, "during": block?.task ?? block?.name ?? ""])
        showFlash("Parked it. Back to work", icon: "lightbulb.fill", tint: "green", seconds: 2.5)
        return t
    }

    nonisolated static func parkedTask(_ title: String, now: Date = Date()) -> ListTask {
        var t = ListTask(id: Todo.newId(), title: title, created: today(now))
        t.due = ""   // "no due date": parked ideas aren't asked about or planned into the week
        t.parked = today(now)
        t.minutes = Estimate.minutes(title); t.estimated = true
        return t
    }

    /// Parked ideas from `keepDays` or more days ago that you never touched (starred, gave a due date, worked on) get
    /// archived: ticked off with a note, so they leave the list but can be brought back.
    nonisolated static func archiveParked(_ tasks: inout [ListTask], now: Date = Date(), keepDays: Int = parkedKeepDays) -> Int {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -keepDays, to: Stats.day(of: now)) else { return 0 }
        let last = DateFormatter.ymd.string(from: cutoff)
        var n = 0
        for i in tasks.indices {
            let t = tasks[i]
            guard let p = t.parked, !t.isDone, p <= last, !t.isStarred, (t.due ?? "").isEmpty, (t.worked ?? 0) == 0 else { continue }
            tasks[i].done = today(now)
            let note = "Parked idea, archived after \(keepDays) days untouched"
            tasks[i].notes = (t.notes ?? "").isEmpty ? note : (t.notes! + "\n" + note)
            n += 1
        }
        return n
    }

    /// Once a day (and at launch): archives stale parked ideas.
    func archiveStaleParked() {
        guard TaskListDoc.load().tasks.contains(where: { $0.parked != nil && !$0.isDone }) else { return }
        var n = 0
        editList { n = Engine.archiveParked(&$0) }
        if n > 0 { appendLog(["type": "parked_archived", "count": n]) }
    }

    /// "Phone" on the away card: you picked up your phone. Counted in the recap; the session carries on.
    func notePhonePull() {
        appendLog(["type": "phone", "task": block?.task ?? block?.name ?? ""])
        driftSince = nil; lastNudge = nil; drifting = false
        showFlash("Phone noted. Put it face down and back to it", icon: "iphone", tint: "orange", seconds: 3)
    }
}
