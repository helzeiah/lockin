import SwiftUI

/// The week under Today's title: one pill per day with how full it is and its deadlines. Click one to plan it.
/// "Plan my week" spreads the work for your deadlines over the days before them.
struct WeekStrip: View {
    @EnvironmentObject var e: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(PlanDay.week) { d in pill(d) }
            }
            HStack(spacing: 10) {
                Button { e.planWeek() } label: {
                    Label("Plan my week", systemImage: "calendar.badge.clock").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accent).disabled(e.planning || e.weekPlanning)
                .help("Spreads the work for your to-do list's deadlines over the days before them. Your own sessions stay put")
                Text("up to \(fmtMinutes(e.weekCap)) a day").font(.system(size: 12)).foregroundStyle(.secondary)
                    .help("The most deadline work Plan my week puts on one day: your usual day lately, so the plan matches what you really do")
                Spacer()
                if let n = e.nextDeadlineAfterWeek {
                    Label("Next: \(n.title) · \(n.deadlineNote())", systemImage: n.isExam ? "graduationcap" : "flag")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                if !e.weekShort.isEmpty {
                    let names = e.weekShort.map { "\($0.0) (\(fmtMinutes($0.1)) short)" }.joined(separator: ", ")
                    Label("\(e.weekShort.count) won't fit in time", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.flame)
                        .help("\(names). Start sooner, or plan longer days yourself")
                }
            }
        }
    }

    private func pill(_ d: PlanDay) -> some View {
        let on = e.planDay == d
        let load = e.load(d)
        let due = e.deadlines(on: d)
        let date = d.date()
        let fill = min(1, Double(load.total) / Double(max(60, e.weekCap)))
        return Button { withAnimation(.easeOut(duration: 0.15)) { e.planDay = d } } label: {
            VStack(spacing: 5) {
                HStack(spacing: 3) {
                    Text(d == .today ? "Today" : date.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(on ? .primary : .secondary)
                    if !due.isEmpty {
                        Circle().fill(Theme.flame).frame(width: 5, height: 5)
                    }
                }
                Text(date.formatted(.dateTime.day())).font(Theme.number(17)).foregroundStyle(on ? .primary : .secondary)
                // How full the day is: deadline work in the accent, your own sessions lighter.
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(Theme.accent.opacity(0.45)).frame(width: g.size.width * fill)
                        Capsule().fill(Theme.accent).frame(width: g.size.width * min(fill, Double(load.auto) / Double(max(60, e.weekCap))))
                    }
                }
                .frame(height: 4)
                Text(load.total > 0 ? fmtMinutes(load.total) : "–").font(.system(size: 10, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 8).padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(on ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(on ? Theme.accent.opacity(0.6) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(([fmtMinutes(load.total) + " planned"] + due.map { $0.deadlineNote() + ": " + $0.title }).joined(separator: "\n"))
    }
}

/// What's due on a day, from your to-do list, as chips above its plan.
struct DeadlineChips: View {
    @EnvironmentObject var e: Engine
    let day: PlanDay
    var body: some View {
        let due = e.deadlines(on: day)
        if !due.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(due) { t in
                    HStack(spacing: 5) {
                        Image(systemName: t.isExam ? "graduationcap.fill" : "flag.fill").font(.system(size: 9.5, weight: .bold))
                        Text(t.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        Text(t.isExam ? "today" : (t.due_at.map { "by " + clockLabel($0) + (parsePlanTime($0, day: day.date()).map(e.homeSuffix) ?? "") } ?? "due")).font(.system(size: 11)).opacity(0.8)
                    }
                    .foregroundStyle(Theme.flame)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.flame.opacity(0.13)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 10)
        }
    }
}

/// Today's daily habits: check one off (or lock in on it), with its streak. "+" adds one.
struct HabitsRow: View {
    @EnvironmentObject var e: Engine
    /// Off on the morning screen: there a habit is checked off, not started (the screen's one Lock in button starts).
    var canLockIn = true
    @State private var adding = false
    @State private var text = ""
    @State private var hover: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(text: "Daily habits")
                Spacer()
                Button { adding.toggle() } label: { Image(systemName: adding ? "xmark" : "plus").font(.system(size: 10.5, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(adding ? "Cancel" : "Add a daily habit")
            }
            if e.habitsToday.isEmpty && !adding {
                Button { adding = true } label: {
                    Label("Add things you do every day, each with its own streak: typing practice, Spanish, a workout", systemImage: "flame")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                let week = Habits.weekMinutes(e.routines)   // cached on the log; the floor shouldn't become the ceiling
                FlowLayout(spacing: 8) {
                    ForEach(e.habitsToday, id: \.todo.id) { h in chip(h, week: week[h.routine.id] ?? 0) }
                }
            }
            if adding {
                HStack(spacing: 8) {
                    TextField("e.g. typing practice 15, spanish 30 (minutes after the name)", text: $text).textFieldStyle(.plain).font(.system(size: 13))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
                        .onSubmit(add)
                    Button("Add", action: add).buttonStyle(PrimaryButtonStyle()).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.035)))
    }

    private func add() {
        for part in text.split(separator: ",") { e.addHabit(String(part)) }
        text = ""; adding = false
    }

    private func chip(_ h: (todo: Todo, routine: Routine, streak: Int), week: Int = 0) -> some View {
        let done = h.todo.isDone
        return HStack(spacing: 8) {
            // The whole chip (circle and name) checks it off. The circle alone is only an outline, and a plain
            // button only takes clicks on what it draws, so it needs a solid hit area.
            Button { e.setDone(h.todo.id, !done) } label: {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().strokeBorder(done ? Theme.accent : Color.secondary.opacity(0.5), lineWidth: 1.5)
                        if done {
                            Circle().fill(Theme.accent)
                            Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.black.opacity(0.85))
                        }
                    }
                    .frame(width: 17, height: 17)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(h.todo.task).font(.system(size: 12.5, weight: .medium)).strikethrough(done).foregroundStyle(done ? .secondary : .primary).lineLimit(1)
                        HStack(spacing: 3) {
                            StreakFire(streak: h.streak, size: 10)
                            Text((h.streak > 0 ? "\(h.streak) day\(h.streak == 1 ? "" : "s") · " : "") + "\(Engine.habitFloor)+ min"
                                 + (week > 0 ? " · \(fmtMinutes(week)) this week" : "") + ((h.routine.after_first ?? false) ? " · after 1st session" : ""))
                                .font(.system(size: 10.5)).monospacedDigit()
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(done ? "Not done yet" : "Done for today. A session counts it at \(Engine.habitFloor) min; \(h.routine.minutes) min is the full length")
            if canLockIn && hover == h.todo.id && !done && e.block == nil {
                Button("Lock in") { e.startTodo(h.todo) }.buttonStyle(SecondaryButtonStyle())
            }
            if hover == h.todo.id {
                Menu {
                    Menu("Length · \(h.routine.minutes) min") {
                        ForEach([5, 10, 15, 20, 25, 30, 45, 60, 90], id: \.self) { m in
                            Button("\(m) min") { e.setHabitMinutes(h.routine.id, m) }.disabled(m == h.routine.minutes)
                        }
                    }
                    Toggle("After my first session", isOn: Binding(get: { h.routine.after_first ?? false }, set: { e.setHabitAfterFirst(h.routine.id, $0) }))
                    Divider()
                    Button("Stop this habit", role: .destructive) { e.deleteHabit(h.routine.id) }
                } label: { Image(systemName: "ellipsis").font(.system(size: 11)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 9).padding(.trailing, 11).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(done ? Theme.accent.opacity(0.12) : Color.primary.opacity(0.05)))
        .onHover { hover = $0 ? h.todo.id : (hover == h.todo.id ? nil : hover) }
    }
}

/// Today's and tomorrow's pace and shape in one row: session size, then breaks and finish time.
struct DaySetupBar: View {
    @EnvironmentObject var e: Engine
    let day: PlanDay
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DayShapeCard(day: day, ask: false)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.035)))
    }
}
