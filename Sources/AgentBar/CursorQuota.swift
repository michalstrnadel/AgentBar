import Foundation

/// Cursor's usage for the current billing period, asked of the server Cursor
/// itself asks (`api2.cursor.sh`, `DashboardService/GetCurrentPeriodUsage`), with
/// the login Cursor saved in its own `state.vscdb` under `cursorAuth/accessToken`.
/// Off until switched on; see `ToolQuota` for the rules every one of these keeps.
///
/// The database is opened immutable (`EditorStateDB`), and the token is a JWT
/// whose `exp` is read — not verified, only read — so an expired one is never
/// sent.
///
/// The answer is the plan's included usage against its limit for the billing
/// month, split into Auto and API where the plan splits it, plus the on-demand
/// spend against the limit the person set, when there is one.
enum CursorQuota {
    static let host = "api2.cursor.sh"

    static let source = ToolQuotaSource(
        provider: "Cursor", tool: "Cursor", renew: "Open Cursor to renew it",
        host: host, defaultsKey: "cursorQuotaNetwork", fetch: fetch)

    static let tokenKey = "cursorAuth/accessToken"

    // MARK: - The credential

    static func credential(token raw: String?, now: Date = Date()) -> Result<ToolQuota.Credential, ToolQuota.Status> {
        guard let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty
        else { return .failure(.noLogin) }
        if let exp = jwtExpiry(token), exp <= now { return .failure(.expired(at: exp)) }
        return .success(.init(token: token))
    }

    /// The `exp` claim of a JWT, read and not verified — it only decides whether
    /// the token is worth sending. Nil when the token is not a JWT or says nothing.
    static func jwtExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = ToolQuota.number(o["exp"]), exp > 0
        else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    // MARK: - The call

    private static func fetch(_ done: @escaping (ToolQuota.Outcome) -> Void) {
        let raw = EditorStateDB.value(at: EditorStateDB.url(app: "Cursor"), key: tokenKey)
        let cred: ToolQuota.Credential
        switch credential(token: raw) {
        case .success(let c): cred = c
        case .failure(let why): done(.failed(why)); return
        }
        let url = URL(string: "https://\(host)/aiserver.v1.DashboardService/GetCurrentPeriodUsage")!
        ToolQuota.post(url, token: cred.token, body: [:],
                       extraHeaders: ["Connect-Protocol-Version": "1"]) { answer in
            guard case .ok(let data) = answer else { done(answer.outcome ?? .failed(.unexpected(0))); return }
            switch parse(data) {
            case .some(let p) where !p.windows.isEmpty || p.note != nil:
                done(.success(.init(windows: p.windows, note: p.note, at: Date())))
            case .some: done(.noLimit)
            case .none: done(.failed(.unexpected(200)))
            }
        }
    }

    // MARK: - Parsing (pure)

    struct Parsed: Equatable {
        var windows: [UsageWindow] = []
        var note: String?
    }

    /// The Connect JSON form of `GetCurrentPeriodUsageResponse`: camelCase, money
    /// in cents, 64-bit times as strings of milliseconds. Nil for a body that is
    /// not an object; an empty `Parsed` for one with nothing to draw.
    static func parse(_ data: Data) -> Parsed? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var out = Parsed()
        let start = ToolQuota.number(o["billingCycleStart"]).flatMap(millis)
        let end = ToolQuota.plausible(ToolQuota.number(o["billingCycleEnd"]).flatMap(millis))
        let length = start.flatMap { s in end.map { $0.timeIntervalSince(s) } }.flatMap { $0 > 0 ? $0 : nil }

        if let plan = o["planUsage"] as? [String: Any] {
            func window(_ name: String, _ percent: Double?) -> UsageWindow? {
                guard let p = percent, p.isFinite, p >= 0 else { return nil }
                return UsageWindow(name: name, usedPercent: min(p, 100), resetsAt: end, duration: length)
            }
            // The plan's own total when it states one; otherwise what was spent
            // of the included amount against its limit.
            var total = ToolQuota.number(plan["totalPercentUsed"])
            if total == nil, let limit = ToolQuota.number(plan["limit"]), limit > 0 {
                let spent = ToolQuota.number(plan["includedSpend"]) ?? ToolQuota.number(plan["totalSpend"])
                total = spent.map { $0 / limit * 100 }
            }
            if let w = window("month", total) { out.windows.append(w) }
            if let w = window("Auto", ToolQuota.number(plan["autoPercentUsed"])) { out.windows.append(w) }
            if let w = window("API", ToolQuota.number(plan["apiPercentUsed"])) { out.windows.append(w) }
        }
        if let spend = o["spendLimitUsage"] as? [String: Any] {
            let limit = ToolQuota.number(spend["individualLimit"]) ?? ToolQuota.number(spend["pooledLimit"])
            let used = ToolQuota.number(spend["individualLimit"]) != nil
                ? ToolQuota.number(spend["individualUsed"]) : ToolQuota.number(spend["pooledUsed"])
            if let limit, limit > 0, let used, used >= 0 {
                out.note = "On-demand \(dollars(used / 100)) of \(dollars(limit / 100)) this month"
            }
        }
        return out
    }

    private static func millis(_ v: Double) -> Date? {
        guard v > 0 else { return nil }
        return Date(timeIntervalSince1970: v > 1e11 ? v / 1000 : v)
    }

    static func dollars(_ v: Double) -> String {
        v.rounded() == v ? String(format: "$%.0f", v) : String(format: "$%.2f", v)
    }
}
