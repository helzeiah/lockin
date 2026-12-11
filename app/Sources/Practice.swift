import Foundation
import SwiftUI

/// A silent line a task rule drops out of the notch so many minutes into its sessions ("10 min: stuck? Take the hint").
struct CheckIn: Codable, Hashable {
    var minutes: Int
    var message: String
}

/// Timed practice (a 10/20 rule for coding problems and the like): a task rule template with check-ins at 10 and 20
/// minutes, and "solved 696" scheduling redos a day and three days later. Nothing here is on unless you add it.
enum Practice {
    static let checkIns = [CheckIn(minutes: 10, message: "10 min: stuck? Take the hint"),
                           CheckIn(minutes: 20, message: "20 min: watch the solution, then code it from memory")]
    /// Days after solving a problem that its redos are due.
    static let redoDays = [1, 3]
    /// The redo's notes: what in the problem points to the technique, and the technique.
    static let notesTemplate = "Trigger: …\nTechnique: …"

    /// The practice template for Settings' task rules, named so it doesn't clash with `taken`.
    static func template(taken: [String]) -> Preset {
        var name = "leetcode / practice problems", n = 2
        while taken.contains(name) { name = "leetcode / practice problems \(n)"; n += 1 }
        var p = Preset(name: name, minutes: 30, apps: [])
        p.check_ins = checkIns
        return p
    }

    /// "solved 696", "Solved two sum!", "i solved lc 42": the problem. nil for anything else, or a long sentence.
    static func solved(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 80, !t.contains("\n"),
              let r = t.range(of: #"(?i)^(?:i\s+(?:just\s+)?)?solved\s+(.+?)[\s.!]*$"#, options: .regularExpression) else { return nil }
        let rest = t[r].replacingOccurrences(of: #"(?i)^(?:i\s+(?:just\s+)?)?solved\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        guard rest.contains(where: { $0.isLetter || $0.isNumber }), !rest.contains(",") else { return nil }
        return rest
    }

    static func redoTitle(_ problem: String) -> String { "Redo " + problem }

    /// The redo to-dos for a problem solved on `now`'s day: one due each of redoDays later, with the notes template.
    static func redos(for problem: String, now: Date = Date()) -> [ListTask] {
        let base = Stats.day(of: now)
        return redoDays.compactMap { n in
            guard let d = Calendar.current.date(byAdding: .day, value: n, to: base) else { return nil }
            var t = ListTask(id: Todo.newId(), title: redoTitle(problem), created: today(now))
            t.notes = notesTemplate; t.due = DateFormatter.ymd.string(from: d)
            t.minutes = 30; t.estimated = false
            t.steps = []   // nothing for the AI to break down
            t.first_step = "Code it from memory, no hints"
            return t
        }
    }

    /// What "solved X" does to the list: when a redo of it is open, the soonest one is done (that was the redo);
    /// otherwise the two redos are added. Returns the list and what it did, for the note.
    static func apply(_ problem: String, to tasks: [ListTask], now: Date = Date()) -> (tasks: [ListTask], note: String, added: [ListTask]) {
        var tasks = tasks
        let title = redoTitle(problem).lowercased()
        let open = tasks.indices.filter { !tasks[$0].isDone && tasks[$0].title.lowercased() == title }
        if let i = open.min(by: { (tasks[$0].due ?? "~") < (tasks[$1].due ?? "~") }) {
            tasks[i].done = today(now)
            let left = open.count - 1
            return (tasks, "Redo of \(problem) done" + (left > 0 ? " · \(left) more to go" : " · that's all of them"), [])
        }
        let new = redos(for: problem, now: now)
        tasks.insert(contentsOf: new, at: 0)
        let days = new.compactMap { $0.dueDate?.formatted(.dateTime.weekday(.abbreviated)) }.joined(separator: " and ")
        return (tasks, "Nice. Redos of \(problem) on \(days)", new)
    }

    /// The check-in due `elapsed` minutes into a session of `length` minutes that isn't in `shown` yet (the latest one,
    /// so a session opened late doesn't play them all). None at or past the session's end.
    static func due(_ checkIns: [CheckIn], elapsed: Double, length: Int, shown: Set<Int>) -> CheckIn? {
        checkIns.filter { $0.minutes > 0 && $0.minutes < length && !$0.message.trimmingCharacters(in: .whitespaces).isEmpty && Double($0.minutes) <= elapsed && !shown.contains($0.minutes) }
            .max { $0.minutes < $1.minutes }
    }
}

extension Engine {
    /// The rule check-ins already shown, for the running session (by its start time).
    private static var practiceShown: (session: Double, minutes: Set<Int>) = (0, [])

    /// The running session's task rule check-ins (see Practice.due): a silent flash, like halfway. Returns whether one
    /// showed. Called from checkIns() every second; it does no work for a rule without check-ins.
    func practiceCheckIn() -> Bool {
        guard let b = block, b.kind == "focus", !b.isPaused, card == nil, let list = preset?.check_ins, !list.isEmpty else { return false }
        if Engine.practiceShown.session != b.started {
            // Already past some at the first look (the app relaunched mid-session): those count as shown.
            let elapsed = b.lockedSeconds(at: now.timeIntervalSince1970) / 60
            Engine.practiceShown = (b.started, Set(list.filter { Double($0.minutes) + 1 < elapsed }.map(\.minutes)))
        }
        let elapsed = b.lockedSeconds(at: now.timeIntervalSince1970) / 60
        guard let c = Practice.due(list, elapsed: elapsed, length: b.minutes, shown: Engine.practiceShown.minutes) else { return false }
        Engine.practiceShown.minutes.formUnion(list.filter { $0.minutes <= c.minutes }.map(\.minutes))
        showFlash(c.message, icon: "timer", tint: "green", seconds: 6)
        return true
    }

    /// "solved 696" typed in the plan box or the to-do box: schedules its redos (see Practice.apply). Returns the redos
    /// added, or nil when the text isn't that.
    @discardableResult func logSolved(_ text: String) -> [ListTask]? {
        guard let problem = Practice.solved(text) else { return nil }
        var note = "", added: [ListTask] = []
        editList { list in
            let r = Practice.apply(problem, to: list)
            list = r.tasks; note = r.note; added = r.added
        }
        appendLog(["type": "solved", "problem": problem])
        showPlanNote(note)
        return added
    }
}

/// A task rule's check-ins in Settings: minutes and the line to show, added and removed by hand.
struct CheckInsEditor: View {
    @Binding var checkIns: [CheckIn]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Check-ins (a silent line from the notch)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
            ForEach(checkIns.indices, id: \.self) { i in
                HStack(spacing: 8) {
                    Stepper("\(checkIns[i].minutes) min", value: Binding(get: { i < checkIns.count ? checkIns[i].minutes : 1 },
                                                                     set: { if i < checkIns.count { checkIns[i].minutes = $0 } }), in: 1...240)
                        .fixedSize()
                    TextField("What to do then", text: Binding(get: { i < checkIns.count ? checkIns[i].message : "" },
                                                              set: { if i < checkIns.count { checkIns[i].message = $0 } }))
                        .textFieldStyle(.roundedBorder)
                    Button { if i < checkIns.count { checkIns.remove(at: i) } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this check-in")
                }
            }
            Button {
                checkIns.append(CheckIn(minutes: (checkIns.map(\.minutes).max() ?? 0) + 10, message: ""))
            } label: { Label("Add a check-in", systemImage: "plus").font(.system(size: 12, weight: .medium)) }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
    }
}
