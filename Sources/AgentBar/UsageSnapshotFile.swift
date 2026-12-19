import Foundation

/// What the usage block knows, written to `~/.agentbar/usage.json` after each refresh
/// that changed it, so the CLI (`agentbar usage`) and anything reading the folder
/// see what the menu sees — Claude's windows included, which only the app can ask
/// for. Local and private (0600), like everything else under the root; it holds
/// percentages, times and project names, never a token or an account's email.
enum UsageSnapshotFile {
    static var url: URL { AgentBarHome.url("usage.json") }

    static func payload(_ readings: [UsageCenter.Reading], now: Date = Date()) -> [String: Any] {
        func ms(_ d: Date?) -> Any { d.map { Int($0.timeIntervalSince1970 * 1000) } ?? NSNull() }
        let providers: [[String: Any]] = readings.map { r in
            let windows: [[String: Any]] = r.windows.map { w in
                var o: [String: Any] = ["name": w.name, "usedPercent": w.usedPercent,
                                        "resetsAt": ms(w.resetsAt), "expired": w.expired(now: now)]
                if let d = w.duration { o["durationSec"] = d }
                if let e = UsagePace.even(w, now: now) {
                    o["pace"] = ["expected": e.expected, "delta": e.delta, "runsOutAt": ms(e.runsOutAt),
                                 "sentence": UsagePace.sentence(e, now: now) ?? NSNull(),
                                 "describe": UsagePace.describe(e, now: now)]
                }
                if let f = UsagePace.shared.forecast(provider: r.provider, window: w) {
                    o["forecast"] = ["runsOutAt": ms(f.runsOutAt), "perHour": f.perHour,
                                     "sentence": UsagePace.sentence(f, now: now)]
                }
                let shares = UsageAttribution.shared.shares(provider: r.provider, window: w)
                if !shares.isEmpty { o["spentBy"] = shares.map { ["label": $0.label, "percent": $0.percent] } }
                return o
            }
            var o: [String: Any] = ["provider": r.provider, "text": r.text, "windows": windows,
                                    "stale": r.isStale(now: now), "asOf": ms(r.asOf)]
            if let n = r.note { o["note"] = n }
            return o
        }
        return ["v": 1, "ts": Int(now.timeIntervalSince1970 * 1000), "providers": providers]
    }

    private static var lastWritten: Data?

    /// Atomic, and skipped when nothing but the clock changed.
    static func write(_ readings: [UsageCenter.Reading], now: Date = Date()) {
        var body = payload(readings, now: now)
        body["ts"] = 0
        guard let comparable = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys),
              comparable != lastWritten else { return }
        lastWritten = comparable
        body["ts"] = Int(now.timeIntervalSince1970 * 1000)
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.appendingPathExtension("tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? fm.replaceItemAt(url, withItemAt: tmp)
        if !fm.fileExists(atPath: url.path) { try? fm.moveItem(at: tmp, to: url) }
    }
}
