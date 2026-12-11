import AppKit
import Foundation

/// One-click resume: when a session ends, where you last worked (the app, and for a browser the page's host and path
/// only: no query or #fragment, which can carry tokens) is kept per task in resume.json. The next session of that task
/// flashes "Reopening docs.google.com/… in Dia" and switches there.
struct ResumeSpot: Codable, Equatable {
    var app: String
    var page: String     // "host/path", "" for an app
    var at: String       // the day it was saved
}

enum ResumeStore {
    static var file: URL { Paths.dir.appendingPathComponent("resume.json") }
    static let maxEntries = 200

    /// A list task by its id, anything else by its words (so "Essay intro" and "essay  intro" are the same task).
    static func key(taskId: String?, task: String?) -> String? {
        if let id = taskId, !id.isEmpty { return "id:" + id }
        let words = (task ?? "").lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        return words.isEmpty ? nil : "task:" + words
    }

    /// "https://docs.google.com/document/d/x/edit?usp=sharing#h" -> "docs.google.com/document/d/x/edit". Nil for
    /// pages that aren't on the web (about:, chrome:, file:).
    static func page(_ url: String) -> String? {
        guard let c = URLComponents(string: url), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty else { return nil }
        let path = c.path == "/" ? "" : c.path
        return host.lowercased() + path
    }

    static func load() -> [String: ResumeSpot] {
        guard let d = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: ResumeSpot].self, from: d)) ?? [:]
    }
    static func save(_ all: [String: ResumeSpot]) {
        var all = all
        if all.count > maxEntries {   // the oldest go first
            for k in all.sorted(by: { $0.value.at < $1.value.at }).prefix(all.count - maxEntries).map(\.key) { all.removeValue(forKey: k) }
        }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(all) { try? d.write(to: file, options: .atomic) }
    }

    /// Whether a spot is a distraction (never reopened, never saved).
    static func blocked(_ s: ResumeSpot, cfg: Config) -> Bool {
        if !s.page.isEmpty, anyIn(s.page, cfg.block_sites + cfg.distractions.sites) != nil { return true }
        return anyIn(s.app, cfg.distractions.apps) != nil
    }

    /// The spot to save from where you were working this session (newest first), or nil.
    static func spot(from work: [(app: String, url: String)], cfg: Config, day: String = today()) -> ResumeSpot? {
        for w in work {
            let isBrowser = Detect.browsers[w.app] != nil
            let page = isBrowser ? (ResumeStore.page(w.url) ?? "") : ""
            if isBrowser && page.isEmpty { continue }
            let s = ResumeSpot(app: w.app, page: page, at: day)
            if !blocked(s, cfg: cfg) { return s }
        }
        return nil
    }
}

extension Engine {
    /// Called as a focus session ends (stopBlock): remembers where you were working on this task.
    func rememberResumeSpot(_ b: ActiveBlock) {
        guard cfg.resume_last_spot != false, let key = ResumeStore.key(taskId: b.taskId, task: b.task),
              let spot = ResumeStore.spot(from: recentWork, cfg: cfg) else { return }
        var all = ResumeStore.load(); all[key] = spot; ResumeStore.save(all)
    }

    /// Called as a focus session starts: if this task has a saved spot the session allows, flash it and switch there.
    func resumeLastSpot() {
        guard cfg.resume_last_spot != false, let b = block, b.kind == "focus",
              let key = ResumeStore.key(taskId: b.taskId, task: b.task), let s = ResumeStore.load()[key],
              !ResumeStore.blocked(s, cfg: cfg) else { return }
        let allowed = (b.apps ?? []) + (cfg.always_ok_apps ?? [])
        guard anyIn(s.app, allowed) != nil else { return }   // it would only get covered
        let shown = s.page.count > 42 ? String(s.page.prefix(41)) + "…" : s.page
        showFlash(s.page.isEmpty ? "Reopening \(s.app)" : "Reopening \(shown) in \(s.app)", icon: "arrow.uturn.forward", tint: "green", seconds: 3)
        appendLog(["type": "resumed_spot", "app": s.app, "host": s.page.components(separatedBy: "/").first ?? ""])
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.4) {
            if s.page.isEmpty { Detect.focus(s.app); return }
            let url = "https://" + s.page
            if !Detect.selectTab(s.app, url: url) && !Detect.selectTab(s.app, url: "http://" + s.page) { Detect.openTab(s.app, url: url) }
        }
    }
}
