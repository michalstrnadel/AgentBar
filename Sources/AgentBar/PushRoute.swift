import Foundation

/// The ways out to Apple: straight from this Mac with the owner's own key, or through
/// their relay when it holds one (`POST /v1/push`). The relay sees what Apple
/// sees and no more. Main queue; `carry` does the network.
final class PushRoute {
    struct Reply: Equatable { var status: Int; var reason = ""; var retryAfter: TimeInterval? }
    /// What came of a push, in the terms the sender acts on.
    enum Outcome: Equatable {
        case sent
        /// The token is no phone's any more.
        case gone
        /// The key, the bundle or the relay is wrong: nothing will get through until a person changes it.
        case refused(String)
        /// Apple or the network, for now.
        case later(TimeInterval?, String)
        /// This one push is at fault; the next may be fine.
        case dropped(String)
    }

    /// The network, whole; nothing else here can reach anyone. Answers on the main queue,
    /// with nil when nobody was there.
    typealias Got = (status: Int, headers: [String: String], body: Data)
    typealias Carry = (URLRequest, @escaping (Got?) -> Void) -> Void

    private let carry: Carry
    var now: () -> Date = Date.init
    var relay: () -> String = { PhoneHub.Prefs.relay }
    /// Apple's two doors, or a stand-in on this machine for a sandbox under test.
    let host: (String) -> URL?

    private(set) var key: ApplePushKey?
    private var token = ApplePushToken()
    /// What the relay said about itself; nil while it is not known.
    private var relaySends: (server: String, yes: Bool, at: Date)?
    private var asking = false

    init(key: ApplePushKey? = nil, host: @escaping (String) -> URL? = PushRoute.apple,
         carry: @escaping Carry = PushRoute.network) {
        self.key = key; self.host = host; self.carry = carry
    }

    func use(_ k: ApplePushKey?) { key = k; token.forget() }

    var ready: Bool { key != nil || relayReady }
    private var relayReady: Bool { !relay().isEmpty && relaySends?.server == relay() && relaySends?.yes == true }

    /// Why nothing can be sent, or "".
    var missing: String {
        if ready { return "" }
        return relay().isEmpty ? "Notifications need an Apple push key on the Mac, because this copy of AgentBar was built without iCloud: Settings, iPhone App, Advanced"
            : "The relay cannot send notifications, and the Mac has no Apple push key: Settings, iPhone App"
    }

    // MARK: - The relay's half

    static func relayURL(_ server: String) -> URL? {
        guard var c = URLComponents(string: server.trimmingCharacters(in: .whitespaces)), let host = c.host else { return nil }
        switch c.scheme?.lowercased() {
        case "https", "wss": c.scheme = "https"
        case "http", "ws": guard host == "localhost" || host == "127.0.0.1" else { return nil }; c.scheme = "http"
        default: return nil
        }
        c.path = "/v1/push"; c.query = nil
        return c.url
    }

    /// Whether the relay can send: asked when it is set, then once an hour.
    func askRelay(then changed: @escaping () -> Void) {
        let server = relay()
        guard !server.isEmpty, !asking, let url = Self.relayURL(server) else { return }
        if let r = relaySends, r.server == server, now().timeIntervalSince(r.at) < 3_600 { return }
        asking = true
        carry(URLRequest(url: url, timeoutInterval: 10)) { [weak self] r in
            guard let self else { return }
            self.asking = false
            let o = r.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
            // No answer is not a no: ask again in five minutes.
            self.relaySends = (server, o?["push"] as? Bool == true, r == nil ? self.now().addingTimeInterval(-3_300) : self.now())
            changed()
        }
    }

    // MARK: - Sending

    func send(_ p: ApplePush, done: @escaping (Outcome) -> Void) { send(p, again: true, done: done) }

    private func send(_ p: ApplePush, again: Bool, done: @escaping (Outcome) -> Void) {
        let direct = key != nil
        guard let r = direct ? appleRequest(p) : relayRequest(p) else { done(.refused(missing.isEmpty ? "The push key cannot sign" : missing)); return }
        carry(r) { [weak self] got in
            guard let self else { return }
            guard let got else { done(.later(nil, direct ? "Apple could not be reached" : "The relay could not be reached")); return }
            let reply = direct ? Self.apple(got.status, got.headers, got.body) : Self.relayed(got.status, got.headers, got.body)
            guard let reply else { done(got.status == 429 || got.status >= 500 ? .later(nil, "The relay is busy") : .refused("The relay refused to send (\(got.status))")); return }
            if direct, reply.reason == "ExpiredProviderToken", again { self.token.forget(); self.send(p, again: false, done: done); return }
            done(Self.outcome(reply))
        }
    }

    func appleRequest(_ p: ApplePush) -> URLRequest? {
        guard let key, let jwt = token.current(key, now: now()), let url = host(p.environment)?.appendingPathComponent("3/device/" + p.token) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.httpBody = p.payload
        r.setValue("bearer " + jwt, forHTTPHeaderField: "authorization")
        r.setValue(p.topic, forHTTPHeaderField: "apns-topic")
        r.setValue(p.kind.rawValue, forHTTPHeaderField: "apns-push-type")
        r.setValue(String(p.priority), forHTTPHeaderField: "apns-priority")
        r.setValue(String(Int(p.expires.timeIntervalSince1970)), forHTTPHeaderField: "apns-expiration")
        if let c = p.collapse { r.setValue(c, forHTTPHeaderField: "apns-collapse-id") }
        return r
    }

    func relayRequest(_ p: ApplePush) -> URLRequest? {
        guard relayReady, let url = Self.relayURL(relay()), let payload = try? JSONSerialization.jsonObject(with: p.payload) else { return nil }
        var o: [String: Any] = ["token": p.token, "environment": p.environment, "type": p.kind.rawValue, "priority": p.priority,
                                "expiration": Int(p.expires.timeIntervalSince1970), "payload": payload]
        if let c = p.collapse { o["collapse"] = c }
        guard let body = try? JSONSerialization.data(withJSONObject: o) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        return r
    }

    private static func apple(_ status: Int, _ headers: [String: String], _ body: Data) -> Reply? {
        let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return Reply(status: status, reason: o?["reason"] as? String ?? "", retryAfter: headers["retry-after"].flatMap(TimeInterval.init))
    }

    /// The relay answers 200 with what Apple said inside; any other status is its own.
    private static func relayed(_ status: Int, _ headers: [String: String], _ body: Data) -> Reply? {
        guard status == 200, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let s = o["status"] as? Int else { return nil }
        return Reply(status: s, reason: o["reason"] as? String ?? "", retryAfter: o["retryAfter"] as? TimeInterval)
    }

    static func outcome(_ r: Reply) -> Outcome {
        switch (r.status, r.reason) {
        case (200, _): return .sent
        case (410, _), (400, "BadDeviceToken"), (400, "DeviceTokenNotForTopic"): return .gone
        case (403, "InvalidProviderToken"): return .refused("Apple did not accept the push key. Check its Key ID and Team ID on the Mac")
        case (403, "BadEnvironmentKeyInToken"): return .refused("This push key is for Apple's other environment. Make one for both, Sandbox and Production")
        case (403, _), (400, "TopicDisallowed"), (400, "BadTopic"):
            return .refused("Apple refused the push key for this app (\(r.reason.isEmpty ? "403" : r.reason)). It has to belong to the team that signed the iPhone app")
        case (429, _), (500..., _): return .later(r.retryAfter, "Apple asked to slow down")
        default: return .dropped("Apple refused one notification (\(r.reason.isEmpty ? String(r.status) : r.reason))")
        }
    }

    // MARK: - The network

    static func apple(_ environment: String) -> URL? {
        guard !AgentBarHome.isSandbox else {
            // A copy under test has a stand-in on this machine, or nobody.
            guard let raw = ProcessInfo.processInfo.environment["AGENTBAR_APNS_URL"], let u = URL(string: raw), u.host == "127.0.0.1" else { return nil }
            return u
        }
        return URL(string: environment == "development" ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com")
    }

    /// No cache, no cookies, nothing kept on disk. HTTP/2 by itself, which Apple requires.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    static func network(_ r: URLRequest, done: @escaping (Got?) -> Void) {
        session.dataTask(with: r) { data, response, _ in
            let h = response as? HTTPURLResponse
            let headers = (h?.allHeaderFields ?? [:]).reduce(into: [String: String]()) { $0["\($1.key)".lowercased()] = "\($1.value)" }
            DispatchQueue.main.async { done(h.map { ($0.statusCode, headers, data ?? Data()) }) }
        }.resume()
    }
}
