import CryptoKit
import Foundation

/// Signs finished sessions (and the other lines that pay off) in the log, so XP and levels can't be inflated by editing
/// log.jsonl by hand. The key is a random secret in the data folder (owner-only), mirrored in lockin's preferences so
/// losing the file doesn't lose your history. lockin is open source, so this stops casual edits, not someone
/// rebuilding the app; that's the honest limit of any local scoreboard.
///   v1 lines (no "v") sign ts, task, the minutes and completed. v2 lines ("v": 2, all this version writes) also sign
///   the type, how a session ended (so "quit" can't become "stopped"), its name, elapsed minutes, the day's goal, its
///   plan item and its minutes by day. Each line verifies under the rule it was written with, so old ones still do.
enum Integrity {
    static let version = 2
    private static let v1 = ["ts", "task", "planned_min", "focused_min", "active_min", "offline_min", "completed"]
    private static let v2 = ["type", "ts", "task", "name", "planned_min", "elapsed_min", "focused_min", "active_min",
                             "offline_min", "completed", "how", "goal", "todo", "days"]

    /// This launch had to make a new key over signed history (see loadKey). The app says so, once.
    static private(set) var wasReset = false
    private static let key: SymmetricKey = {
        let k = loadKey(dir: Paths.dir)
        wasReset = k.reset
        return k.key
    }()
    /// Loads the key now, so a key reset's line is in the log before anything reads it.
    static func prepare() { _ = key }

    /// Where the key is mirrored: lockin's preferences, one per data folder (tests and demo data have their own).
    static func mirrorName(_ dir: URL) -> String { "integrity-" + dir.path }

    /// The key for a data folder. A new key is never written over an old one: a missing file comes back from the
    /// mirror, and a file that can't be read is set aside. Only with both copies gone is there a new key; if the log was
    /// already signed, a key_reset line (signed with the new key) says so and vouches for the log as it stood, so its
    /// history still counts in Stats (see vouched). Its XP can't be verified any more.
    static func loadKey(dir: URL, defaults: UserDefaults = .standard) -> (key: SymmetricKey, reset: Bool) {
        let fm = FileManager.default, file = dir.appendingPathComponent(".integrity"), name = mirrorName(dir)
        let mirror = defaults.data(forKey: name).flatMap { $0.count == 32 ? $0 : nil }
        func store(_ d: Data) {
            if (try? d.write(to: file, options: .withoutOverwriting)) != nil {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            if mirror != d { defaults.set(d, forKey: name) }
        }
        if let d = try? Data(contentsOf: file), d.count == 32 {
            if mirror != d { defaults.set(d, forKey: name) }
            return (SymmetricKey(data: d), false)
        }
        if fm.fileExists(atPath: file.path) {   // there, but unreadable or damaged: kept aside, never written over
            try? fm.moveItem(at: file, to: dir.appendingPathComponent(".integrity.unreadable-\(Int(Date().timeIntervalSince1970))"))
        }
        if let m = mirror { store(m); return (SymmetricKey(data: m), false) }
        let d = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        store(d)
        let k = SymmetricKey(data: d), log = dir.appendingPathComponent("log.jsonl")
        let text = (try? Data(contentsOf: log)) ?? Data()
        guard String(decoding: text, as: UTF8.self).contains("\"sig\"") else { return (k, false) }   // nothing signed yet
        var e: [String: Any] = ["type": "key_reset", "v": version, "ts": logTimestamp(),
                                "task": "key_reset:\(text.count):\(hex(SHA256.hash(data: text)))"]
        e["sig"] = mac(e, key: k)
        if let line = try? JSONSerialization.data(withJSONObject: e), let h = try? FileHandle(forWritingTo: log) {
            h.seekToEndOfFile(); h.write(line + Data("\n".utf8)); try? h.close()
        }
        return (k, true)
    }

    /// How much of the log (bytes from the start) a key reset vouched for, if that part hasn't changed since: lines in it
    /// were signed with a key that's gone, and still count as history.
    static func vouched(_ text: String) -> Int {
        guard text.contains("\"key_reset\"") else { return 0 }
        let data = Data(text.utf8)
        for line in text.split(separator: "\n").reversed() where line.contains("\"key_reset\"") {
            guard let e = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  e["type"] as? String == "key_reset", valid(e),
                  let parts = (e["task"] as? String)?.split(separator: ":"), parts.count == 3, parts[0] == "key_reset",
                  let n = Int(parts[1]), n <= data.count, hex(SHA256.hash(data: data.prefix(n))) == parts[2] else { continue }
            return n
        }
        return 0
    }

    /// Values the same way whether they came from Swift (Bool, Int) or back out of JSON (NSNumber); a dictionary (a
    /// session's minutes by day) as its sorted "key=value" pairs.
    private static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let d = v as? [String: Any] { return d.keys.sorted().map { "\($0)=\(text(d[$0]))" }.joined(separator: ",") }
        return ""
    }

    /// What gets signed: v1 joins its fields with "|" (kept exactly, so old lines verify); v2 names each field and
    /// gives its length, so no value can bleed into the next. Nil for a version this build doesn't know.
    private static func message(_ e: [String: Any]) -> String? {
        guard let v = e["v"] else { return v1.map { text(e[$0]) }.joined(separator: "|") }
        guard (v as? Int) == 2 else { return nil }
        return "v2|" + v2.map { k in let s = text(e[k]); return "\(k)=\(s.utf8.count):\(s)" }.joined(separator: "|")
    }

    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 { bytes.map { String(format: "%02x", $0) }.joined() }
    private static func mac(_ entry: [String: Any], key: SymmetricKey) -> String {
        guard let m = message(entry) else { return "" }
        return hex(HMAC<SHA256>.authenticationCode(for: Data(m.utf8), using: key))
    }

    static func sign(_ entry: [String: Any]) -> String { mac(entry, key: key) }

    static func valid(_ entry: [String: Any]) -> Bool {
        guard let sig = entry["sig"] as? String, message(entry) != nil else { return false }
        return sig == mac(entry, key: key)
    }
}
