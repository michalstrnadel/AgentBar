import Foundation

/// Lets the paired iPhone look at a page an agent is building: one HTTP request at a time,
/// carried over the link to a dev server on this Mac and back in pieces.
///
/// It is a window onto what the agents' own servers show and not a way into the Mac's
/// network: only a port `AgentPorts` matched to a session, only on loopback, only while
/// **Preview of local pages** is on. Redirects are handed to the phone, never followed.
/// A WebSocket is not carried, so a page does not reload itself. Main queue only.
final class PhonePreview: NSObject, URLSessionDataDelegate {
    static let shared = PhonePreview()

    static let atOnce = 6
    static let inLine = 64
    static let chunk = 64 * 1024
    static let mostAnswer = 32 * 1024 * 1024
    static let mostAsked = 512 * 1024
    static let methods: Set<String> = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]

    /// How the answers go out. `backlog` is what was handed to the connection and has not
    /// left yet; `slow` is a relay, which meters what passes.
    struct Phone {
        var id: ObjectIdentifier
        var send: (MacMessage) -> Void
        var backlog: () -> Int
        var slow = false
    }

    private final class Fetch {
        let id: String, phone: Phone, request: URLRequest
        var task: URLSessionDataTask?
        var head: (Int, [String: String])?
        var waiting = Data()
        var got = 0
        var ended = false
        var error: String?
        var paused = false
        init(_ id: String, _ phone: Phone, _ request: URLRequest) { self.id = id; self.phone = phone; self.request = request }
    }

    /// How long a server may stay silent.
    private let patience: TimeInterval
    init(patience: TimeInterval = 20) { self.patience = patience }

    private lazy var session = URLSession(configuration: Self.configuration(patience: patience), delegate: self, delegateQueue: .main)
    private var running: [Fetch] = []
    private var line: [Fetch] = []
    private var pump: Timer?
    /// What a relay will still take now, refilled over time.
    private var allowance: [ObjectIdentifier: (left: Double, at: Date)] = [:]

    var busy: Int { running.count + line.count }

    /// Nothing remembered between requests, and no proxy: a system one would send
    /// `localhost` somewhere else.
    static func configuration(patience: TimeInterval = 20) -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = patience
        c.timeoutIntervalForResource = patience * 3
        c.httpMaximumConnectionsPerHost = atOnce
        return c
    }

    // MARK: - Asking

    func fetch(_ f: LinkFetch, for phone: Phone, allowed: Bool, ports: Set<Int>, mayChange: Bool = true) {
        // The phone closed the page, or moved on.
        if f.method == "CANCEL" { drop { $0.phone.id == phone.id && $0.id == f.id }; return }
        func no(_ why: String) { phone.send(.fetched(LinkFetched(id: f.id, done: true, error: why))) }
        guard allowed else { no("Turn on Preview of local pages on the Mac: Settings ▸ iPhone App"); return }
        guard ports.contains(f.port) else { no("Nothing an agent started listens on port \(f.port) any more"); return }
        // A server that only runs in the project may be the person's own: that one is looked at.
        guard mayChange || ["GET", "HEAD", "OPTIONS"].contains(f.method) else { no("No agent started this server, so the iPhone can only look at it"); return }
        guard !f.id.isEmpty, f.id.count <= 64, !(running + line).contains(where: { $0.phone.id == phone.id && $0.id == f.id }),
              let r = Self.request(f) else { no("This Mac will not send that request"); return }
        guard line.count < Self.inLine else { no("Too many requests at once"); return }
        line.append(Fetch(f.id, phone, r))
        next()
    }

    private func next() {
        while running.count < Self.atOnce, !line.isEmpty {
            let f = line.removeFirst()
            running.append(f)
            f.task = session.dataTask(with: f.request)
            f.task?.resume()
        }
        if running.isEmpty { pump?.invalidate(); pump = nil }
        else if pump == nil {
            let t = Timer(timeInterval: 0.015, repeats: true) { [weak self] _ in self?.drain() }
            RunLoop.main.add(t, forMode: .common)
            pump = t
        }
    }

    /// The phone is gone, or the switch went off.
    func left(_ phone: ObjectIdentifier) { drop { $0.phone.id == phone }; allowance[phone] = nil }
    func stop() {
        let all = running + line
        drop { _ in true }
        for f in all { f.phone.send(.fetched(LinkFetched(id: f.id, done: true, error: "The preview was switched off on the Mac"))) }
    }

    private func drop(_ which: (Fetch) -> Bool) {
        line.removeAll(where: which)
        let out = running.filter(which)
        running.removeAll(where: which)
        out.forEach { $0.task?.cancel() }
        next()
    }

    // MARK: - The request

    /// Always this Mac's own loopback: `localhost` is looked up by the system as nothing
    /// else, over IPv4 or IPv6, wherever the server listens.
    static func url(port: Int, path: String) -> URL? {
        guard AgentPorts.plausible.contains(port), path.hasPrefix("/"), path.utf8.count <= 8_192,
              path.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != UInt8(ascii: "\\") }) else { return nil }
        let u = URL(string: "http://localhost:\(port)" + (path.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "/"))
        guard let u, u.host == "localhost", u.port == port, u.user == nil, u.scheme == "http" else { return nil }
        return u
    }

    /// Between two ends of one connection, and nobody else's (RFC 9110, 7.6.1).
    static let hops: Set<String> = ["connection", "keep-alive", "proxy-connection", "proxy-authenticate", "proxy-authorization",
                                    "te", "trailer", "transfer-encoding", "upgrade"]

    static func request(_ f: LinkFetch) -> URLRequest? {
        guard methods.contains(f.method), let url = url(port: f.port, path: f.path), (f.body?.count ?? 0) <= mostAsked,
              f.headers.count <= 100 else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = f.method
        r.httpShouldHandleCookies = false
        r.httpBody = f.body
        let named = Set((f.headers.first { $0.key.lowercased() == "connection" }?.value ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        for (k, v) in f.headers {
            let low = k.lowercased()
            // The length and the encoding are this end's business.
            guard !hops.contains(low), !named.contains(low), !["host", "content-length", "accept-encoding", "expect"].contains(low),
                  !k.isEmpty, k.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != UInt8(ascii: ":") }),
                  !v.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\t" }) else { continue }
            switch low {
            case "origin": r.setValue(v == "null" ? v : "http://localhost:\(f.port)", forHTTPHeaderField: k)
            case "referer": r.setValue(referer(v, port: f.port), forHTTPHeaderField: k)
            default: r.setValue(v, forHTTPHeaderField: k)
            }
        }
        return r
    }

    /// The page it came from, at its address on this Mac.
    static func referer(_ v: String, port: Int) -> String {
        let c = URLComponents(string: v)
        let path = c?.percentEncodedPath ?? ""
        return "http://localhost:\(port)" + (path.hasPrefix("/") ? path : "/") + (c?.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    /// The body arrives here unpacked, so what described it packed goes.
    static func headers(_ r: HTTPURLResponse) -> [String: String] {
        var out: [String: String] = [:]
        for case let (k as String, v as String) in r.allHeaderFields where !hops.contains(k.lowercased()) { out[k] = v }
        let packed = out.contains { $0.key.lowercased() == "content-encoding" && $0.value.lowercased() != "identity" }
        return out.filter { k, _ in
            let low = k.lowercased()
            return low != "strict-transport-security" && low != "alt-svc" && !(packed && (low == "content-encoding" || low == "content-length"))
        }
    }

    // MARK: - The answer

    private func find(_ t: URLSessionTask) -> Fetch? { running.first { $0.task === t } }

    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let f = find(dataTask), let h = r as? HTTPURLResponse else { completionHandler(.cancel); return }
        f.head = (h.statusCode, Self.headers(h))
        completionHandler(.allow)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let f = find(dataTask), !f.ended else { return }
        f.got += data.count
        if f.got > Self.mostAnswer {
            f.error = "It is larger than 32 MB"
            f.ended = true
            dataTask.cancel()
            return
        }
        f.waiting.append(data)
        // The server is faster than the link: it waits, rather than this Mac's memory filling.
        if f.waiting.count > 1024 * 1024, !f.paused { f.paused = true; dataTask.suspend() }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let f = find(task), !f.ended else { return }
        f.ended = true
        guard let e = e as? URLError else { if e != nil { f.error = "The page could not be read" }; return }
        switch e.code {
        case .cannotConnectToHost, .networkConnectionLost: f.error = "Nothing answered on port \(f.request.url?.port ?? 0)"
        case .timedOut: f.error = "The page took too long"
        default: f.error = "The page could not be read"
        }
    }

    /// Sends what came, a piece of each in turn, and never so much ahead that a request
    /// waiting on the person or a Stop's answer would queue behind a picture: above that
    /// line `PhonePost` holds the newest snapshot back, so nothing here may keep it there.
    private func drain() {
        for f in running {
            guard f.head != nil || f.ended || !f.waiting.isEmpty, f.phone.backlog() < PhonePost.full else { continue }
            let piece = f.waiting.prefix(Self.chunk), done = f.ended && piece.count == f.waiting.count
            guard !f.phone.slow || spend(piece.count, f.phone.id) else { continue }
            f.phone.send(.fetched(LinkFetched(id: f.id, status: f.head?.0, headers: f.head?.1,
                                              chunk: piece.isEmpty ? nil : Data(piece), done: done, error: done ? f.error : nil)))
            f.head = nil
            f.waiting = Data(f.waiting.dropFirst(piece.count))
            if f.paused, f.waiting.count < 256 * 1024 { f.paused = false; f.task?.resume() }
            if done { running.removeAll { $0 === f } }
        }
        next()
    }

    /// The relay takes about a megabyte and thirty messages a second, and
    /// closes on more; this stays at half, with every message costing something.
    private func spend(_ bytes: Int, _ phone: ObjectIdentifier, now: Date = Date()) -> Bool {
        let most = 3.0 * 1024 * 1024, rate = 500.0 * 1024
        var a = allowance[phone] ?? (most, now)
        a.left = min(most, a.left + now.timeIntervalSince(a.at) * rate)
        a.at = now
        let cost = Double(max(bytes, 32 * 1024))
        let ok = a.left >= cost
        if ok { a.left -= cost }
        allowance[phone] = a
        return ok
    }
}
