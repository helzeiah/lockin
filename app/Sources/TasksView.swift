import AppKit
import SwiftUI

/// The running to-do list: everything you need to do, with due dates, lengths and stars, until it's done. Planning a
/// day pulls from it. A task without a due date gets one-tap chips for one, and deadlines on the calendar are offered.
struct TasksView: View {
    @EnvironmentObject var e: Engine
    @State private var text = ""
    @State private var editingId: String?
    @State private var hoverId: String?
    @State private var showDone = false
    @State private var effort = 0                // difficulty for what you add next; 0 = not set
    @FocusState private var addFocused: Bool

    private var open: [ListTask] { TaskList.ranked(e.listTasks) }
    private var finished: [ListTask] { e.listTasks.filter(\.isDone).sorted { ($0.done ?? "") > ($1.done ?? "") } }

    var body: some View {
        VStack(spacing: 0) {
            header
            // Everything under the title scrolls together (as on Today), so the page never needs more height than
            // the window has.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    addField.padding(.horizontal, 12).padding(.bottom, 12)
                    DeadlineSuggestions().padding(.horizontal, 12).padding(.bottom, 8)
                    if let err = e.listError { Text(err).font(.system(size: 12)).foregroundStyle(Theme.danger).padding(.horizontal, 16).padding(.bottom, 6) }
                    if e.listTasks.isEmpty { empty } else { list }
                }
                .padding(.horizontal, 12).padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppBackground())
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 6) {
                Text(subtitle).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Text("To-do").font(.system(size: 28, weight: .bold)).tracking(-0.5)
            }
            Spacer()
        }
        .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 14)
    }

    private var subtitle: String {
        let due = open.filter { ($0.daysLeft() ?? 99) <= 7 }.count
        return "\(open.count) open" + (due > 0 ? " · \(due) due this week" : "")
    }

    private var addField: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill").font(.system(size: 16)).foregroundStyle(Theme.accent)
                TextField("Add a task: physics midterm due thu 5h, essay due wed 9am 2h", text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...6)
                    .focused($addFocused).onSubmit(add)
                Picker("", selection: $effort) {
                    Text("Difficulty").tag(0)
                    ForEach(1...3, id: \.self) { Text(ListTask.effortNames[$0]!).tag($0) }
                }
                .labelsHidden().fixedSize().help("How hard it is to get into. Harder tasks get planned earlier in the day")
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
            Text("\"due fri\", \"due wed 9am\", \"by 12/5\", \"exam thu\", \"next mon\", \"4h\", \"1h 30m\", a leading * (star) and \"hard\" or \"easy\" at the end work. Tasks with a due date get spread over your week. Separate tasks with commas, or paste a list to add one per line.")
                .font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 4)
        }
    }

    private func add() {
        if e.logSolved(text) != nil { text = ""; addFocused = true; return }   // "solved 696": redos (see Practice)
        guard !e.addListTasks(text, effort: effort == 0 ? nil : effort).isEmpty else { return }
        text = ""; addFocused = true
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "checklist").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
            Text("Nothing on your list").font(.system(size: 16, weight: .semibold))
            Text("Add everything you need to do, with due dates if they have them.\nWhen you plan a day, lockin suggests what to work on.")
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
    }

    /// Open tasks in sections (overdue, due today, starred, coming up, anytime), then the finished ones, folded.
    private var sections: [(String, [ListTask])] {
        func tier(_ t: ListTask) -> Int {
            guard let n = t.daysLeft() else { return t.isStarred ? 2 : 4 }
            return n < 0 ? 0 : n == 0 ? 1 : t.isStarred ? 2 : 3
        }
        let names = ["Overdue", "Due today", "Starred", "Coming up", "Anytime"]
        return names.indices.compactMap { i in
            let l = open.filter { tier($0) == i }
            return l.isEmpty ? nil : (names[i], l)
        }
    }

    private var list: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(sections, id: \.0) { name, tasks in
                SectionLabel(text: name).padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
                ForEach(tasks) { row($0) }
            }
            if !finished.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.15)) { showDone.toggle() } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(showDone ? 90 : 0))
                        Text("Completed (\(finished.count))").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 14)
                }
                .buttonStyle(.plain)
                if showDone { ForEach(finished.prefix(50)) { row($0) } }
            }
        }
    }

    @ViewBuilder private func row(_ t: ListTask) -> some View {
        if editingId == t.id { ListTaskEditor(t: t) { editingId = nil }.padding(.vertical, 4) }
        else { ListTaskRow(t: t, hoverId: $hoverId, editingId: $editingId) }
    }
}

/// A task on the list: done circle, title, its notes, due date and length; star, plan-today and remove on hover.
struct ListTaskRow: View {
    @EnvironmentObject var e: Engine
    let t: ListTask
    @Binding var hoverId: String?
    @Binding var editingId: String?
    private var hover: Bool { hoverId == t.id }
    /// Planned already, so "Today" wouldn't add it (see Engine.plannedTasks).
    private var onToday: Bool { e.plannedTasks(for: .today).contains(t.id) }
    /// The days this week it's planned on, for the chip: "Today, Wed, Thu".
    private var plannedDays: [PlanDay] { PlanDay.week.filter { d in e.list(d).contains { $0.task_id == t.id && !$0.isDone } } }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button { e.setListDone(t.id, !t.isDone) } label: {
                ZStack {
                    Circle().strokeBorder(t.isDone ? Theme.accent : Color.secondary.opacity(0.5), lineWidth: 1.5)
                    if t.isDone {
                        Circle().fill(Theme.accent)
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.black.opacity(0.85))
                    }
                }
                .frame(width: 20, height: 20).padding(4).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(t.isDone ? "Mark not done" : "Mark done")
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title).font(.system(size: 14, weight: .medium)).strikethrough(t.isDone)
                    .foregroundStyle(t.isDone ? .tertiary : .primary).lineLimit(2)
                // Notes on one line, the first step on the next.
                if let n = t.notes, !n.isEmpty {
                    Text(n.split(whereSeparator: \.isNewline).joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                if let f = t.first_step, !f.isEmpty, !t.isDone {
                    Label(f, systemImage: "arrow.turn.down.right").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        .help("First step: \(f)")
                }
                if !t.isDone, chips {
                    HStack(spacing: 6) {
                        if t.parked != nil {
                            chip("Parked", icon: "lightbulb", tint: .secondary)
                                .help("Parked from the cover. Star it or give it a date to keep it; untouched ideas are archived after \(Engine.parkedKeepDays) days")
                        }
                        if !t.dueLabel().isEmpty { chip(t.dueLabel() + (t.due_at.map { " " + clockLabel($0) } ?? ""), icon: t.isExam ? "graduationcap" : "clock", tint: dueTint) }
                        chip((t.minutes == nil || t.estimated == true ? "~" : "") + fmtMinutes(t.length), icon: "hourglass", tint: .secondary)
                            .help(t.minutes == nil || t.estimated == true ? "Estimated generously. Click the task to set it yourself" : "How long it takes")
                        effortChip
                        if let w = t.worked, w > 0 { chip("\(fmtMinutes(w)) done", icon: "checkmark", tint: Theme.accent) }
                        if !plannedDays.isEmpty {
                            chip(plannedDays.prefix(4).map { $0 == .today ? "Today" : $0.date().formatted(.dateTime.weekday(.abbreviated)) }.joined(separator: ", ")
                                 + (plannedDays.count > 4 ? " +\(plannedDays.count - 4)" : ""), icon: "calendar", tint: Theme.accent)
                                .help("Planned this week")
                        }
                    }
                    if t.due == nil, !(t.skipped ?? false) { quickDue }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { editingId = t.id }
            if !t.isDone && hover && !onToday {
                Button("Today") { e.planFromList([t], day: .today) }.buttonStyle(SecondaryButtonStyle()).disabled(e.planning)
                    .help("Put it on today's plan at the soonest open time")
            }
            if !t.isDone {   // kept in place while not hovered, so its popover stays open when the mouse moves onto it
                SmallestStepButton(task: t.title, taskId: t.id).opacity(hover ? 1 : 0).allowsHitTesting(hover)
            }
            if hover {
                Button { e.deleteListTask(t.id) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove")
            }
            if !t.isDone {
                Button { e.updateListTask(t.id) { $0.starred = !$0.isStarred } } label: {
                    Image(systemName: t.isStarred ? "star.fill" : "star").font(.system(size: 13))
                        .foregroundStyle(t.isStarred ? Theme.flame : Color.secondary.opacity(hover ? 0.8 : 0.35))
                }
                .buttonStyle(.plain).help(t.isStarred ? "Unstar" : "Star: one of the few that matter most")
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover ? Color.primary.opacity(0.045) : .clear))
        .onHover { hoverId = $0 ? t.id : (hoverId == t.id ? nil : hoverId) }
        .animation(.easeOut(duration: 0.12), value: hoverId)
    }

    private var chips: Bool { true }

    /// No due date yet: one tap sets one (the week planner spreads dated tasks over the week), or "No date" stops asking.
    private var quickDue: some View {
        HStack(spacing: 5) {
            Text("Due?").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
            ForEach(DeadlineSuggest.quickDues, id: \.self) { w in
                Button(w) { e.setQuickDue(t.id, w) }.buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Theme.accent.opacity(0.1)))
            }
            Button("No date") { e.setQuickDue(t.id, nil) }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    /// Its difficulty, click to change (only on hover while it isn't set).
    @ViewBuilder private var effortChip: some View {
        if t.effort != nil || hover {
            Menu {
                ForEach(1...3, id: \.self) { n in Button(ListTask.effortNames[n]!) { e.updateListTask(t.id) { $0.effort = n } } }
                if t.effort != nil { Divider(); Button("Not set") { e.updateListTask(t.id) { $0.effort = nil } } }
            } label: {
                chip(t.effort.flatMap { ListTask.effortNames[$0] } ?? "Difficulty", icon: "flame",
                     tint: t.effort == 3 ? Theme.flame : t.effort == nil ? Color.secondary.opacity(0.6) : .secondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("How hard it is to get into. Harder tasks get planned earlier in the day")
        }
    }
    private var dueTint: Color {
        guard let n = t.daysLeft() else { return .secondary }
        return n < 0 ? Theme.danger : n <= 1 ? Theme.flame : .secondary
    }
    private func chip(_ text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            Text(text).font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().strokeBorder(tint.opacity(0.35)))
    }
}

/// Click a task to change it: title, notes, due date, length, first step.
struct ListTaskEditor: View {
    @EnvironmentObject var e: Engine
    let t: ListTask
    let onClose: () -> Void
    @State private var title = ""
    @State private var notes = ""
    @State private var hasDue = false
    @State private var due = Date()
    @State private var minutes = 0
    @State private var firstStep = ""
    @State private var effort = 0
    @FocusState private var titleFocused: Bool

    /// The lengths to pick from, with the one it has when that's none of them ("1h 15m", a typed "10h").
    private var lengths: [Int] {
        let common = [15, 30, 45, 60, 90, 120, 180, 240, 300, 360, 480]
        return t.estimated == true || common.contains(t.minutes ?? 0) ? common : (common + [t.minutes ?? 0]).filter { $0 > 0 }.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Task", text: $title).textFieldStyle(.plain).font(.system(size: 14, weight: .semibold))
                .focused($titleFocused).onSubmit(save)
            TextField("Notes", text: $notes, axis: .vertical).textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...5)
            HStack(spacing: 14) {
                Toggle("Due", isOn: $hasDue).toggleStyle(.checkbox)
                DatePicker("", selection: $due, displayedComponents: .date).labelsHidden().disabled(!hasDue)
                Picker("Length", selection: $minutes) {
                    Text("Estimate (~\(fmtMinutes(t.minutes ?? t.length)))").tag(0)
                    ForEach(lengths, id: \.self) { Text(fmtMinutes($0)).tag($0) }
                }
                .frame(width: 170)
                Picker("Difficulty", selection: $effort) {
                    Text("Not set").tag(0)
                    ForEach(1...3, id: \.self) { Text(ListTask.effortNames[$0]!).tag($0) }
                }
                .frame(width: 170)
            }
            .font(.system(size: 12.5))
            TextField("First step", text: $firstStep).textFieldStyle(.plain).font(.system(size: 12.5)).onSubmit(save)
            if let steps = t.steps, !steps.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Steps (from the AI)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        Text("\(i + 1). \(s.task) · \(s.minutes) min").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else if e.breakingDown == t.id {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Breaking it into steps…").font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
            HStack {
                Button("Delete") { e.deleteListTask(t.id); onClose() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Theme.danger)
                Spacer()
                Button("Cancel", action: onClose).controlSize(.small).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(PrimaryButtonStyle()).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline))
        .onAppear {
            title = t.title; notes = t.notes ?? ""; hasDue = t.dueDate != nil; due = t.dueDate ?? Stats.today
            minutes = t.estimated == true ? 0 : (t.minutes ?? 0); firstStep = t.first_step ?? ""; effort = t.effort ?? 0
            titleFocused = true
        }
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        e.updateListTask(t.id) { x in
            x.title = name
            x.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            let newDue = hasDue ? DateFormatter.ymd.string(from: due) : (x.due == nil ? nil : "")
            if newDue != x.due { x.due_at = nil }   // its time was for the old date ("due wed 9am")
            x.due = newDue
            if minutes > 0 { x.minutes = minutes; x.estimated = false }   // a length you set replaces the estimate
            x.effort = effort > 0 ? effort : nil
            let step = firstStep.trimmingCharacters(in: .whitespaces)
            x.first_step = step.isEmpty ? nil : step   // cleared: no first step
        }
        onClose()
    }
}

/// 👣: the one smallest thing you could do on a task right now (see Engine.smallestStep), and a 5-minute session on it.
/// For the moments when even a small session feels like too much.
struct SmallestStepButton: View {
    @EnvironmentObject var e: Engine
    let task: String
    var taskId: String? = nil
    var spent = 0
    var apps: [String]? = nil
    var todoId: String? = nil       // a plan item it was opened from: the session counts toward that one
    @State private var open = false
    @State private var step: String?

    var body: some View {
        Button { open = true } label: { Image(systemName: "shoeprints.fill").font(.system(size: 11)) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("The smallest step you could take right now")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Smallest step").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    if let step {
                        Text(step).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Another one") { self.step = nil; fetch() }.buttonStyle(SecondaryButtonStyle())
                            Spacer()
                            if e.block == nil {
                                Button("Lock in 5 min") {
                                    open = false
                                    e.startSession(task: step, minutes: 5, apps: apps ?? TaskMatch.apps(for: task, cfg: e.cfg).apps, todoId: todoId)
                                }
                                .buttonStyle(PrimaryButtonStyle())
                            }
                        }
                    } else {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Finding the smallest way in…").font(.system(size: 12.5)).foregroundStyle(.secondary) }
                    }
                }
                .padding(14).frame(width: 320)
                .onAppear { if step == nil { fetch() } }
            }
    }

    private func fetch() {
        Task { step = await e.smallestStep(task: task, taskId: taskId, spent: spent) }
    }
}
