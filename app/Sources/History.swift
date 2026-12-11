import Foundation

// History that survives upgrades. Stats and the heat map also read the archived logs in the data folder
// (log.backup-*.jsonl, and backup-*/log*.jsonl one level down), each line counted once by (ts, type, task). Signed lines
// must still verify; unsigned ones count only from before lockin signed sessions (like the live log's). Archives never
// pay XP: Rewards reads the live log only. And before a new version first runs, the data folder is copied into
// backup-<date>-<version>, so a migration can always be undone by hand.

enum LogArchive {
    /// The archived logs in `dir`, oldest name first.
    static func files(in dir: URL = Paths.dir) -> [URL] {
        let fm = FileManager.default
        let top = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out = top.filter { $0.lastPathComponent.hasPrefix("log.backup-") && $0.pathExtension == "jsonl" }
        for sub in top where sub.lastPathComponent.hasPrefix("backup-") && (try? sub.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            out += ((try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("log") && $0.pathExtension == "jsonl" }
        }
        return out.sorted { $0.path < $1.path }
    }

    private static var cache: (stamp: String, lines: [[String: Any]])?
    private static let lock = NSLock()
    /// Every line of every archive, parsed. Read again only when the archives change (they rarely do).
    static func lines(in dir: URL = Paths.dir) -> [[String: Any]] {
        let fs = files(in: dir)
        let stamp = fs.map { u -> String in
            let a = try? FileManager.default.attributesOfItem(atPath: u.path)
            return "\(u.path):\((a?[.size] as? NSNumber)?.intValue ?? 0):\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: "|")
        lock.lock(); defer { lock.unlock() }
        if let c = cache, c.stamp == stamp { return c.lines }
        var out: [[String: Any]] = []
        for u in fs {
            let text = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
            for line in text.split(separator: "\n") {
                if let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] { out.append(o) }
            }
        }
        cache = (stamp, out)
        return out
    }
}

extension Stats {
    /// One line's identity across copies of the log.
    static func lineKey(_ obj: [String: Any]) -> String {
        "\(obj["ts"] as? String ?? "")|\(obj["type"] as? String ?? "")|\(obj["task"] as? String ?? "")"
    }

    /// Adds what's in the archives and not in the live log (`skip`).
    mutating func addArchives(skip: Set<String>, signedSince: Date?, blocks: inout [String: Int], dir: URL = Paths.dir) {
        var keys = skip
        for obj in LogArchive.lines(in: dir) {
            guard let ts = (obj["ts"] as? String).flatMap(Stats.logTime.date(from:)), keys.insert(Stats.lineKey(obj)).inserted else { continue }
            if obj["type"] as? String == "block_end" {
                if obj["sig"] != nil { guard Integrity.valid(obj) else { continue } }
                else { guard signedSince.map({ ts <= $0.addingTimeInterval(36 * 3600) }) ?? true else { continue } }
            }
            tally(obj, ts: ts, blocks: &blocks)
        }
    }
}

enum DataSnapshot {
    static let marker = ".last-version"

    /// On the first launch of a new version (before anything migrates): config, plan, state, tasks and the log copied to
    /// backup-<yyyy-MM-dd>-<version>. Nothing happens for a brand-new data folder or a build without a version.
    @discardableResult
    static func takeIfNewVersion(dir: URL = Paths.dir, version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                 now: Date = Date()) -> URL? {
        guard let version, !version.isEmpty else { return nil }
        let fm = FileManager.default, mark = dir.appendingPathComponent(marker)
        let last = (try? String(contentsOf: mark, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard last != version else { return nil }
        defer { try? version.write(to: mark, atomically: true, encoding: .utf8) }
        guard fm.fileExists(atPath: dir.appendingPathComponent("log.jsonl").path) else { return nil }
        let safe = version.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        var dest = dir.appendingPathComponent("backup-\(DateFormatter.ymd.string(from: now))-\(safe)")
        if fm.fileExists(atPath: dest.path) { dest = dir.appendingPathComponent(dest.lastPathComponent + "-\(Int(now.timeIntervalSince1970))") }
        guard (try? fm.createDirectory(at: dest, withIntermediateDirectories: true)) != nil else { return nil }
        for f in ["config.json", "todos.json", "state.json", "tasks.json", "log.jsonl"] {
            try? fm.copyItem(at: dir.appendingPathComponent(f), to: dest.appendingPathComponent(f))
        }
        return dest
    }
}
