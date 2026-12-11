import SwiftUI

/// Learned tight allowlists: a task rule's session allows only the rule's apps you really used (a minute or more, the
/// log's block_end "used") in 2 or more similar past sessions, plus the rule's browsers and always-fine apps. Without
/// that much history it's the rule's full list. The cover's "Add to this session" still lets one in.
extension TaskMatch {
    static let learnMinSessions = 2

    static func tightApps(rule r: Preset, task: String, history: [Past], cfg: Config) -> [String]? {
        let ra = r.apps ?? []
        guard !ra.isEmpty else { return nil }
        let tw = words(task)
        let similar = history.filter { p in
            !p.used.isEmpty && (p.name.caseInsensitiveCompare(r.name) == .orderedSame
                                || words(p.task).intersection(tw).reduce(0) { $0 + $1.count } >= 3)
        }
        guard similar.count >= learnMinSessions else { return nil }
        func usedIn(_ a: String) -> Int {
            similar.filter { p in p.used.contains { $0.key.caseInsensitiveCompare(a) == .orderedSame && $0.value >= 1 } }.count
        }
        let keep = ra.filter { a in
            Detect.browsers[a] != nil || anyIn(a, cfg.always_ok_apps) != nil || usedIn(a) >= learnMinSessions
        }
        guard !keep.isEmpty, keep.count < ra.count else { return nil }
        return keep
    }

    /// For a plan item: the rule's full list when its apps are a learned subset of it, else nil.
    static func fullList(for t: Todo, cfg: Config) -> [String]? {
        guard cfg.learn_apps != false, !t.block.isEmpty, let r = cfg.blocks.first(where: { $0.name == t.block }),
              let full = r.apps, let apps = t.apps, !apps.isEmpty else { return nil }
        let a = Set(apps), f = Set(full)
        return a.isSubset(of: f) && a.count < f.count ? full : nil
    }
}

/// "3 apps (learned) · show all" on a planner row whose apps were trimmed to what you use.
struct LearnedAppsNote: View {
    @EnvironmentObject var e: Engine
    let t: Todo
    var body: some View {
        if !t.isDone, let full = TaskMatch.fullList(for: t, cfg: e.cfg) {
            HStack(spacing: 3) {
                Text("\(t.apps?.count ?? 0) app\((t.apps?.count ?? 0) == 1 ? "" : "s") (learned)").foregroundStyle(.tertiary)
                    .help("Only the apps you really used on similar sessions. Add one from the cover if you need it.")
                Text("·").foregroundStyle(.tertiary)
                Button("show all") { e.updateTodo(t.id, apps: full) }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    .help("Allow all \(full.count) apps of \(t.block)")
            }
        }
    }
}
