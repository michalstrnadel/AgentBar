import Foundation

/// The quota of a tool that keeps its percentages on its own servers and its
/// login on this Mac: Gemini CLI, Cursor, Antigravity. One engine, three callers
/// (`GeminiQuota`, `CursorQuota`, `AntigravityQuota`), so the rules below are kept
/// in one place and cannot drift apart between them.
///
/// - **Off until asked.** Each tool has its own switch on Settings ▸ Usage, off by
///   default, and while it is off nothing here reads a credential or opens a
///   connection. Turning it off forgets the last reading.
/// - **Borrowed, never refreshed.** The token is the one the tool stored for its
///   own login, read at the moment of the call and dropped after it. It is never
///   kept between calls, never written anywhere, never put into a status, a label
///   or a log. An expired one is reported as expired and **not sent**: renewing it
///   is the tool's job, and two processes racing on one refresh token is how
///   people get signed out.
/// - **Read-only.** Credential files are read; the tools' SQLite stores are opened
///   with `immutable=1`, which cannot write, lock or checkpoint anything.
/// - **Never a browser.** No cookie store, no browser profile — only what the tool
///   itself saved for its own sign-in.
/// - **Gentle.** One attempt per tool every five minutes at most, longer after an
///   error, much longer after a refusal or a rate limit.
/// - **Silent where the number would be, said beside the switch.** A failure
///   becomes a short note on the provider's row and a sentence in Settings —
///   never a crash and never a zero nobody measured.
enum ToolQuota {
    /// The three, in the order the usage block lists them.
    static let sources: [ToolQuotaSource] = [GeminiQuota.source, CursorQuota.source,
                                             AntigravityQuota.source]

    struct Snapshot: Equatable {
        let windows: [UsageWindow]
        let note: String?
        let at: Date
    }

    /// What the last attempt came to. No case carries anything from the
    /// credential.
    enum Status: Equatable, Error {
        case off
        case asking
        case ok(at: Date)
        /// Answered, and published no limit this app can draw against.
        case noLimit(at: Date)
        /// No login of the tool's own on this Mac.
        case noLogin
        /// The stored login is past its expiry; the tool renews it when it runs.
        case expired(at: Date?)
        /// The tool is signed in but has not finished setting up the account the
        /// quota belongs to.
        case notSetUp
        case declined(code: Int)
        case rateLimited(until: Date)
        case unreachable
        case unexpected(Int)
    }

    enum Outcome {
        case success(Snapshot)
        /// Answered 200 with nothing that has a ceiling.
        case noLimit
        case rateLimited
        case failed(Status)
    }

    /// The token, and only the token, for the length of one request.
    struct Credential {
        let token: String
        /// Where the same tool wants a different host (Antigravity's Google Cloud
        /// accounts), the credential's own record says so.
        var flags: Set<String> = []
    }

    // MARK: - The request

    enum Answer {
        case ok(Data)
        case rateLimited
        case failed(Status)

        /// The outcome for anything but a 200, which the caller reads itself.
        var outcome: Outcome? {
            switch self {
            case .ok: return nil
            case .rateLimited: return .rateLimited
            case .failed(let s): return .failed(s)
            }
        }
    }

    /// "AgentBar" and the version, and nothing that pretends to be the tool.
    static func userAgent() -> String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return v.map { "AgentBar/\($0)" } ?? "AgentBar"
    }

    /// One JSON POST with a bearer token. Ephemeral session: no cookie jar, no
    /// cache, nothing about the call outlives it. The completion gets the body on
    /// a 200 and a status for everything else.
    static func post(_ url: URL, token: String, body: [String: Any],
                     extraHeaders: [String: String] = [:],
                     _ done: @escaping (Answer) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent(), forHTTPHeaderField: "User-Agent")
        for (k, v) in extraHeaders { request.setValue(v, forHTTPHeaderField: k) }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let session = URLSession(configuration: config)
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard let http = response as? HTTPURLResponse else {
                done(.failed(error == nil ? .unexpected(0) : .unreachable)); return
            }
            switch http.statusCode {
            case 200: done(.ok(data ?? Data()))
            case 429: done(.rateLimited)
            case 401, 403: done(.failed(.declined(code: http.statusCode)))
            case let code: done(.failed(.unexpected(code)))
            }
        }.resume()
    }

    /// A JSON number that may arrive as a number or, for 64-bit fields in
    /// proto3's JSON form, as a string. Nil for anything else and anything not
    /// finite.
    static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = any as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)), d.isFinite {
            return d
        }
        return nil
    }

    /// A fraction left (0…1) as a percentage spent, clamped. Nil when it is not a
    /// fraction at all.
    static func usedPercent(remainingFraction f: Double) -> Double? {
        guard f.isFinite, f >= 0, f <= 1.0001 else { return nil }
        return min(max((1 - f) * 100, 0), 100)
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    /// RFC 3339, with or without fractions — and with more than three digits of
    /// them, which Google's JSON writes and `ISO8601DateFormatter` refuses.
    static func parseISO(_ s: String) -> Date? {
        if let d = isoFrac.date(from: s) ?? isoPlain.date(from: s) { return d }
        // "2026-12-20T00:00:00.123456789Z" → keep three digits.
        guard let dot = s.firstIndex(of: "."),
              let end = s[dot...].firstIndex(where: { !$0.isNumber && $0 != "." })
        else { return nil }
        let digits = s[s.index(after: dot)..<end]
        guard digits.count > 3 else { return nil }
        let trimmed = s[..<dot] + "." + digits.prefix(3) + s[end...]
        return isoFrac.date(from: String(trimmed))
    }

    /// A reset time that is a reset time, or nil: past 2100 is not a window
    /// resetting (`UsageCenter.resetTime`).
    static func plausible(_ d: Date?) -> Date? {
        guard let d, d.timeIntervalSince1970 > 0, d.timeIntervalSince1970 < 4_102_444_800 else { return nil }
        return d
    }

    // MARK: - Saying it

    /// The sentence under the switch.
    static func sentence(_ status: Status, tool: String, renew: String, host: String,
                         now: Date = Date()) -> String {
        switch status {
        case .off:
            return "Not asked yet."
        case .asking:
            return "Asking \(host)…"
        case .ok(let at):
            return "Read at \(UsageCenter.when(at, now: now))."
        case .noLimit(let at):
            return "Answered at \(UsageCenter.when(at, now: now)), with no limit to draw a meter against."
        case .noLogin:
            return "No \(tool) login on this Mac. Sign in to \(tool) first."
        case .expired(let at):
            let when = at.map { " at " + stamp($0) } ?? ""
            return "\(tool)'s login on this Mac expired\(when). \(renew) — AgentBar never renews it."
        case .notSetUp:
            return "\(tool) is signed in but has no account set up for its quota yet. Use it once."
        case .declined(let code):
            return "\(host) declined \(tool)'s login (\(code)). Sign in to \(tool) again."
        case .rateLimited(let until):
            return "Rate-limited. Trying again at \(UsageCenter.when(until, now: now))."
        case .unreachable:
            return "Couldn't reach \(host)."
        case .unexpected(let code):
            return "\(host) answered \(code) in a shape AgentBar doesn't know; nothing to show."
        }
    }

    /// The same, in the width of a usage row. Nil where there is nothing to say.
    static func shortReason(_ status: Status, tool: String) -> String? {
        switch status {
        case .off, .ok, .asking, .noLimit: return nil
        case .noLogin:      return "no \(tool) login on this Mac"
        case .expired:      return "sign in to \(tool) again"
        case .notSetUp:     return "use \(tool) once to set it up"
        case .declined:     return "sign in to \(tool) again"
        case .rateLimited:  return "rate-limited, trying later"
        case .unreachable:  return "can't reach the server"
        case .unexpected:   return "unexpected answer"
        }
    }

    private static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "d MMM HH:mm"
        return f.string(from: d)
    }
}

/// One tool's switch, schedule, last reading and last outcome. The network call
/// itself is the tool's own (`fetch`); everything around it is here.
final class ToolQuotaSource {
    let provider: String      // "Gemini" — the usage row's name
    let tool: String          // "Gemini CLI" — the name in sentences
    let renew: String         // "Run gemini once to renew it"
    let host: String          // what the caption names
    let defaultsKey: String
    private let fetch: (@escaping (ToolQuota.Outcome) -> Void) -> Void

    init(provider: String, tool: String, renew: String, host: String, defaultsKey: String,
         fetch: @escaping (@escaping (ToolQuota.Outcome) -> Void) -> Void) {
        self.provider = provider
        self.tool = tool
        self.renew = renew
        self.host = host
        self.defaultsKey = defaultsKey
        self.fetch = fetch
    }

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    /// Fired on the main queue when the status changes; the Settings page is the
    /// one reader, and only while it is open.
    var onStatus: (() -> Void)?

    private let lock = NSLock()
    private var snapshot: ToolQuota.Snapshot?
    private var _status: ToolQuota.Status = .off
    private var nextAllowed = Date.distantPast
    private var inFlight = false
    private var errorStep = 0

    static let interval: TimeInterval = 300
    /// A reading older than this says nothing about now. Longer than Claude's:
    /// these tools hold hour-long tokens and renew them only while they run, so
    /// the last good reading is often the only one there will be for a while —
    /// and the meter draws an old one faded and dated.
    static let maxAge: TimeInterval = 6 * 3600
    /// After an error the wait grows; a refusal or a rate limit waits longest,
    /// because asking again with the same login gets the same answer.
    static let backoff: [TimeInterval] = [600, 1200, 1800, 3600]

    var status: ToolQuota.Status {
        lock.lock(); defer { lock.unlock() }
        return _status
    }

    func latest(now: Date = Date()) -> ToolQuota.Snapshot? {
        lock.lock(); defer { lock.unlock() }
        guard let s = snapshot, now.timeIntervalSince(s.at) < Self.maxAge,
              now.timeIntervalSince(s.at) > -300 else { return nil }
        return s
    }

    /// With the lock held.
    private func set(_ new: ToolQuota.Status) {
        guard _status != new else { return }
        _status = new
        DispatchQueue.main.async { [weak self] in self?.onStatus?() }
    }

    /// What the usage block shows for this tool, or nil. The last reading when
    /// there is one; otherwise, while switched on, a row that says why there is
    /// no number — never a meter at zero.
    func reading(now: Date = Date()) -> UsageCenter.Reading? {
        guard enabled else { return nil }
        if let snap = latest(now: now) {
            return UsageCenter.reading(provider: provider, windows: snap.windows, now: now,
                                       note: snap.note, asOf: snap.at)
        }
        guard let why = ToolQuota.shortReason(status, tool: tool) else { return nil }
        return UsageCenter.Reading(provider: provider, text: why,
                                   detail: ToolQuota.sentence(status, tool: tool, renew: renew,
                                                              host: host, now: now),
                                   note: why)
    }

    func refreshIfDue(now: Date = Date(), changed: @escaping () -> Void) {
        guard enabled else {
            lock.lock()
            let had = snapshot != nil
            snapshot = nil
            set(.off)
            nextAllowed = .distantPast
            errorStep = 0
            lock.unlock()
            if had { changed() }
            return
        }
        lock.lock()
        guard !inFlight, now >= nextAllowed else { lock.unlock(); return }
        inFlight = true
        nextAllowed = now.addingTimeInterval(Self.interval)
        if snapshot == nil, case .off = _status { set(.asking) }
        lock.unlock()

        fetch { [weak self] outcome in
            guard let self else { return }
            self.lock.lock()
            self.inFlight = false
            var redraw = false
            switch outcome {
            case .success(let snap):
                self.errorStep = 0
                redraw = self.snapshot != snap
                self.snapshot = snap
                self.set(.ok(at: snap.at))
            case .noLimit:
                self.errorStep = 0
                redraw = self.snapshot != nil
                self.snapshot = nil
                self.set(.noLimit(at: Date()))
            case .rateLimited:
                let until = self.backOff()
                self.set(.rateLimited(until: until))
            case .failed(let why):
                switch why {
                case .declined, .unreachable, .unexpected: _ = self.backOff()
                default: break   // nothing was sent: no login, expired, not set up
                }
                let before = self.reasonSignature()
                self.set(why)
                redraw = before != self.reasonSignature()
            }
            self.lock.unlock()
            if redraw { changed() }
        }
    }

    /// Ask now, whatever the schedule said — the Settings switch and its button.
    func checkNow(changed: @escaping () -> Void) {
        lock.lock()
        nextAllowed = .distantPast
        errorStep = 0
        lock.unlock()
        refreshIfDue(changed: changed)
    }

    /// With the lock held.
    private func backOff() -> Date {
        let wait = Self.backoff[min(errorStep, Self.backoff.count - 1)]
        errorStep += 1
        let until = Date().addingTimeInterval(wait)
        nextAllowed = until
        return until
    }

    /// With the lock held: what a note-only row would say, so a new reason is
    /// drawn without waiting for the next minute's pass.
    private func reasonSignature() -> String? {
        snapshot == nil ? ToolQuota.shortReason(_status, tool: tool) : nil
    }

    /// For tests: a reading and an outcome in place, as if a call had returned them.
    func setForTesting(snapshot: ToolQuota.Snapshot?, status: ToolQuota.Status) {
        lock.lock(); self.snapshot = snapshot; _status = status; lock.unlock()
    }
}
