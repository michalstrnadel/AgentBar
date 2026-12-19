import Foundation

/// Gemini CLI's per-model quota, asked of the server Gemini CLI itself asks
/// (`cloudcode-pa.googleapis.com`), with the login Gemini CLI saved in
/// `~/.gemini/oauth_creds.json`. Off until switched on; see `ToolQuota` for the
/// rules every one of these keeps.
///
/// Two calls, the CLI's own: `loadCodeAssist` names the Google Cloud project the
/// login's quota belongs to (asked once per run of AgentBar and remembered in
/// memory — it is an id, not a secret), and `retrieveUserQuota` returns one bucket
/// per model with the fraction left and when it resets. The CLI groups those by
/// tier (Pro, Flash, Flash Lite) and shows the lowest in each; so does this.
///
/// Only a login made with "Sign in with Google" has a file here. An API key or
/// Vertex AI has no quota of this kind to ask about, and reads as no login.
enum GeminiQuota {
    static let host = "cloudcode-pa.googleapis.com"

    static let source = ToolQuotaSource(
        provider: "Gemini", tool: "Gemini CLI", renew: "Run gemini once to renew it",
        host: host, defaultsKey: "geminiQuotaNetwork", fetch: fetch)

    // MARK: - The credential

    static func credsURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".gemini/oauth_creds.json")
    }

    /// The access token out of Gemini CLI's own file, by name, or why not.
    /// `expiry_date` is milliseconds; a token without one is sent and the server
    /// decides.
    static func credential(json data: Data?, now: Date = Date()) -> Result<ToolQuota.Credential, ToolQuota.Status> {
        guard let data,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = o["access_token"] as? String, !token.isEmpty
        else { return .failure(.noLogin) }
        if let ms = ToolQuota.number(o["expiry_date"]), ms > 0 {
            let at = Date(timeIntervalSince1970: ms > 1e11 ? ms / 1000 : ms)
            if at <= now { return .failure(.expired(at: at)) }
        }
        return .success(.init(token: token))
    }

    // MARK: - The calls

    /// Remembered for the life of the process: the project a login's quota
    /// belongs to does not move, and asking for it every five minutes would be a
    /// second call for nothing.
    private static let projectLock = NSLock()
    private static var project: String?

    private static func url(_ method: String) -> URL {
        URL(string: "https://\(host)/v1internal:\(method)")!
    }

    private static func fetch(_ done: @escaping (ToolQuota.Outcome) -> Void) {
        let cred: ToolQuota.Credential
        switch credential(json: try? Data(contentsOf: credsURL())) {
        case .success(let c): cred = c
        case .failure(let why): done(.failed(why)); return
        }
        projectLock.lock(); let known = project; projectLock.unlock()
        // An environment the app was started from may name one, as it does for
        // the CLI; a GUI launch usually has none.
        let env = ProcessInfo.processInfo.environment
        if let p = known ?? env["GOOGLE_CLOUD_PROJECT"] ?? env["GOOGLE_CLOUD_PROJECT_ID"], !p.isEmpty {
            quota(project: p, token: cred.token, done)
            return
        }
        let body: [String: Any] = ["metadata": ["ideType": "IDE_UNSPECIFIED",
                                                "platform": "PLATFORM_UNSPECIFIED",
                                                "pluginType": "GEMINI"]]
        ToolQuota.post(url("loadCodeAssist"), token: cred.token, body: body) { answer in
            guard case .ok(let data) = answer else { done(answer.outcome ?? .failed(.unexpected(0))); return }
            guard let p = projectID(inLoadResponse: data) else { done(.failed(.notSetUp)); return }
            projectLock.lock(); project = p; projectLock.unlock()
            quota(project: p, token: cred.token, done)
        }
    }

    private static func quota(project: String, token: String,
                              _ done: @escaping (ToolQuota.Outcome) -> Void) {
        ToolQuota.post(url("retrieveUserQuota"), token: token, body: ["project": project]) { answer in
            guard case .ok(let data) = answer else {
                // A project that stopped answering for this login is forgotten,
                // so the next turn asks for it again.
                if case .failed(.declined) = answer { projectLock.lock(); Self.project = nil; projectLock.unlock() }
                done(answer.outcome ?? .failed(.unexpected(0))); return
            }
            switch parse(data) {
            case .some(let windows) where !windows.isEmpty:
                done(.success(.init(windows: windows, note: nil, at: Date())))
            case .some: done(.noLimit)
            case .none: done(.failed(.unexpected(200)))
            }
        }
    }

    // MARK: - Parsing (pure)

    /// `cloudaicompanionProject` is a string in the CLI's reading of it; an
    /// object with an `id` is accepted too, because the field is the server's.
    static func projectID(inLoadResponse data: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let s = o["cloudaicompanionProject"] as? String, !s.isEmpty { return s }
        if let p = o["cloudaicompanionProject"] as? [String: Any],
           let s = p["id"] as? String, !s.isEmpty { return s }
        return nil
    }

    /// One meter per tier, the lowest bucket in it, in the CLI's order. Nil for
    /// a body that is not the expected shape; an empty array for one that has no
    /// bucket with a fraction.
    static func parse(_ data: Data) -> [UsageWindow]? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let buckets = o["buckets"] as? [[String: Any]] else {
            // `{}` is a real answer: an account with nothing metered.
            return o.isEmpty ? [] : nil
        }
        var lowest: [String: (fraction: Double, reset: Date?)] = [:]
        for b in buckets {
            guard let model = b["modelId"] as? String, !model.isEmpty,
                  let f = ToolQuota.number(b["remainingFraction"]),
                  ToolQuota.usedPercent(remainingFraction: f) != nil
            else { continue }
            let name = tier(of: model)
            let reset = ToolQuota.plausible((b["resetTime"] as? String).flatMap(ToolQuota.parseISO))
            if let have = lowest[name], have.fraction <= f { continue }
            lowest[name] = (f, reset)
        }
        let order = ["Pro", "Flash", "Flash Lite"]
        let names = lowest.keys.sorted { a, b in
            let (x, y) = (order.firstIndex(of: a) ?? order.count, order.firstIndex(of: b) ?? order.count)
            return x == y ? a < b : x < y
        }
        return names.compactMap { name in
            guard let v = lowest[name], let used = ToolQuota.usedPercent(remainingFraction: v.fraction)
            else { return nil }
            return UsageWindow(name: name, usedPercent: used, resetsAt: v.reset)
        }
    }

    /// "gemini-2.5-flash-lite" → "Flash Lite". A model outside the three tiers
    /// keeps its own id.
    static func tier(of model: String) -> String {
        let m = model.lowercased()
        if m.contains("flash-lite") || m.contains("flash_lite") { return "Flash Lite" }
        if m.contains("flash") { return "Flash" }
        if m.contains("pro") { return "Pro" }
        return model
    }
}
