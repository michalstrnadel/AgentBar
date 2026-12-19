import Foundation

/// Antigravity's model quota, asked of the server the Antigravity editor itself
/// asks (`retrieveUserQuotaSummary` on Google's Cloud Code API), with the login
/// the editor saved in its own `state.vscdb`. Off until switched on; see
/// `ToolQuota` for the rules every one of these keeps.
///
/// Where the login is: the editor keeps it under
/// `antigravityUnifiedStateSync.oauthToken`, a base64 protobuf holding the access
/// token and its expiry, beside a small JSON auth state that says whether the
/// account signed up under Google Cloud terms. Those accounts are served from
/// `cloudcode-pa.googleapis.com`; everyone else from
/// `daily-cloudcode-pa.googleapis.com` — the same choice the editor makes. An
/// older build kept a plain `antigravityAuthStatus` JSON instead, with the token
/// as `apiKey` and no expiry; that is read only where the newer record is absent.
///
/// Both editors' stores are looked in ("Antigravity IDE", then "Antigravity"),
/// opened immutable, and the freshest unexpired login wins.
enum AntigravityQuota {
    static let host = "daily-cloudcode-pa.googleapis.com"
    static let cloudHost = "cloudcode-pa.googleapis.com"

    static let source = ToolQuotaSource(
        provider: "Antigravity", tool: "Antigravity", renew: "Open Antigravity to renew it",
        host: host, defaultsKey: "antigravityQuotaNetwork", fetch: fetch)

    static let apps = ["Antigravity IDE", "Antigravity"]
    static let tokenKey = "antigravityUnifiedStateSync.oauthToken"
    static let legacyKey = "antigravityAuthStatus"
    static let gcpFlag = "gcpTos"

    // MARK: - The credential

    /// What one store holds: a token, when it lapses, and which host it is for.
    struct Stored: Equatable {
        let token: String
        let expiry: Date?
        let gcpTos: Bool
    }

    /// The newer record: `{1: {1: "<sentinel>", 2: {1: "<base64 inner>"}}}` per
    /// entry, the inner one `{1: access token, 2: type, 3: refresh, 4: {1: secs}}`.
    /// Only the access token and its expiry are taken; the refresh token is never
    /// read into a string.
    static func stored(oauthRecord raw: String) -> Stored? {
        guard let outer = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let top = ProtoWire.fields(outer)
        else { return nil }
        var token: String?
        var expiry: Date?
        var gcp = false
        for entry in ProtoWire.bytes(top, 1) {
            guard let e = ProtoWire.fields(entry),
                  let key = ProtoWire.string(e, 1),
                  let wrapped = ProtoWire.bytes(e, 2).first,
                  let w = ProtoWire.fields(wrapped),
                  let payload = ProtoWire.string(w, 1)
            else { continue }
            switch key {
            case "oauthTokenInfoSentinelKey":
                guard let innerData = Data(base64Encoded: payload),
                      let inner = ProtoWire.fields(innerData),
                      let t = ProtoWire.string(inner, 1), !t.isEmpty
                else { continue }
                token = t
                if let ts = ProtoWire.bytes(inner, 4).first.flatMap(ProtoWire.fields),
                   let secs = ProtoWire.varint(ts, 1), secs > 0, secs < 4_102_444_800 {
                    expiry = Date(timeIntervalSince1970: TimeInterval(secs))
                }
            case "authStateWithContextSentinelKey":
                if let d = payload.data(using: .utf8),
                   let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let ctx = o["context"] as? [String: Any] {
                    gcp = ctx["isGcpTos"] as? Bool ?? false
                }
            default:
                continue
            }
        }
        return token.map { Stored(token: $0, expiry: expiry, gcpTos: gcp) }
    }

    /// The older record: JSON with the token as `apiKey`, and no expiry.
    static func stored(legacyRecord raw: String) -> Stored? {
        guard let d = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let t = o["apiKey"] as? String, !t.isEmpty
        else { return nil }
        return Stored(token: t, expiry: nil, gcpTos: false)
    }

    /// The freshest usable login among what the stores hold, or why there is none.
    /// One with an expiry in the future beats one with none; one with none beats
    /// one already past.
    static func credential(_ found: [Stored], now: Date = Date()) -> Result<ToolQuota.Credential, ToolQuota.Status> {
        guard !found.isEmpty else { return .failure(.noLogin) }
        let live = found.filter { ($0.expiry ?? .distantFuture) > now }
        let pick = live.max { ($0.expiry ?? .distantPast) < ($1.expiry ?? .distantPast) }
            ?? live.first
        guard let pick else {
            return .failure(.expired(at: found.compactMap(\.expiry).max()))
        }
        return .success(.init(token: pick.token, flags: pick.gcpTos ? [gcpFlag] : []))
    }

    static func storedLogins(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Stored] {
        apps.compactMap { app in
            let db = EditorStateDB.url(app: app, home: home)
            if let raw = EditorStateDB.value(at: db, key: tokenKey) { return stored(oauthRecord: raw) }
            return EditorStateDB.value(at: db, key: legacyKey).flatMap { stored(legacyRecord: $0) }
        }
    }

    // MARK: - The calls

    private static let projectLock = NSLock()
    private static var project: String?

    private static func fetch(_ done: @escaping (ToolQuota.Outcome) -> Void) {
        let cred: ToolQuota.Credential
        switch credential(storedLogins()) {
        case .success(let c): cred = c
        case .failure(let why): done(.failed(why)); return
        }
        let base = "https://\(cred.flags.contains(gcpFlag) ? cloudHost : host)/v1internal:"
        projectLock.lock(); let known = project; projectLock.unlock()
        if let known {
            summary(base: base, project: known, token: cred.token, done)
            return
        }
        let body: [String: Any] = ["metadata": ["ideType": "ANTIGRAVITY", "ideName": "antigravity"]]
        ToolQuota.post(URL(string: base + "loadCodeAssist")!, token: cred.token, body: body) { answer in
            guard case .ok(let data) = answer else { done(answer.outcome ?? .failed(.unexpected(0))); return }
            guard let p = GeminiQuota.projectID(inLoadResponse: data) else { done(.failed(.notSetUp)); return }
            projectLock.lock(); project = p; projectLock.unlock()
            summary(base: base, project: p, token: cred.token, done)
        }
    }

    private static func summary(base: String, project: String, token: String,
                                _ done: @escaping (ToolQuota.Outcome) -> Void) {
        ToolQuota.post(URL(string: base + "retrieveUserQuotaSummary")!, token: token,
                       body: ["project": project]) { answer in
            guard case .ok(let data) = answer else {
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

    /// At most this many meters: a summary can list a bucket per model, and a
    /// usage row is not a table.
    static let maxWindows = 4

    /// `RetrieveUserQuotaSummaryResponse` in JSON: `groups[]`, each with a
    /// `displayName` and `buckets[]`, plus loose top-level `buckets[]`. A bucket
    /// says the fraction left, when it resets, and — sometimes — its window's
    /// length. Disabled buckets and buckets counted only in amounts (no fraction,
    /// so no ceiling) draw nothing.
    static func parse(_ data: Data) -> [UsageWindow]? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var out: [UsageWindow] = []
        func add(_ bucket: [String: Any], group: String?, single: Bool) {
            guard bucket["disabled"] as? Bool != true,
                  let f = ToolQuota.number(bucket["remainingFraction"]),
                  let used = ToolQuota.usedPercent(remainingFraction: f)
            else { return }
            let own = (bucket["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let id = (bucket["bucketId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let name: String
            if let group, single { name = group }
            else if let group, let own { name = "\(group) · \(own)" }
            else { name = own ?? group ?? id ?? "quota" }
            let reset = ToolQuota.plausible((bucket["resetTime"] as? String).flatMap(ToolQuota.parseISO))
            out.append(UsageWindow(name: name, usedPercent: used, resetsAt: reset,
                                   duration: (bucket["window"] as? String).flatMap(duration)))
        }
        let groups = o["groups"] as? [[String: Any]] ?? []
        for g in groups {
            let buckets = g["buckets"] as? [[String: Any]] ?? []
            let title = (g["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            for b in buckets { add(b, group: title, single: buckets.count == 1) }
        }
        for b in o["buckets"] as? [[String: Any]] ?? [] { add(b, group: nil, single: false) }
        if out.isEmpty, o["groups"] == nil, o["buckets"] == nil, !o.isEmpty, o["description"] == nil {
            return nil
        }
        // The ones closest to running out, in the order the server gave them.
        if out.count > maxWindows {
            let keep = Set(out.enumerated().sorted { $0.element.usedPercent > $1.element.usedPercent }
                .prefix(maxWindows).map(\.offset))
            out = out.enumerated().filter { keep.contains($0.offset) }.map(\.element)
        }
        return out
    }

    /// A window length as the API might spell it: protobuf's JSON duration
    /// ("18000s"), or "5h", "90m", "7d". Nil for anything else.
    static func duration(_ s: String) -> TimeInterval? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard let unit = t.last, let n = Double(t.dropLast()), n.isFinite, n > 0 else { return nil }
        switch unit {
        case "s": return n
        case "m": return n * 60
        case "h": return n * 3600
        case "d": return n * 86_400
        default: return nil
        }
    }
}
