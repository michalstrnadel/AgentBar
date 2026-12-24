import Foundation

/// What may be shared, for how long and with whom, and what `cloudflared` says. Pure.
enum PageShareRules {
    static let minutes = 5...240
    static let most = 3
    static let mostMails = 10
    /// The first version whose quick tunnels can be limited to e-mail addresses
    /// (`--allowed-mail`; docs/share.md).
    static let mailsSince = [2026, 9, 3]

    /// The addresses as they may be handed on, or nil when one of them is not an address.
    /// Whole addresses only: `*@example.com` would let in people nobody named, and a
    /// comma would make two of one.
    static func mails(_ raw: [String]) -> [String]? {
        var out: [String] = []
        for r in raw {
            let m = r.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if m.isEmpty { continue }
            let p = m.split(separator: "@", omittingEmptySubsequences: false)
            let word: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard m.count <= 254, p.count == 2, !p[0].isEmpty, p[0].count <= 64, !p[0].hasPrefix("-"),
                  p[0].allSatisfy({ word($0) || "._%+-".contains($0) }), p[1].contains("."),
                  p[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ l in
                      !l.isEmpty && !l.hasPrefix("-") && !l.hasSuffix("-") && l.allSatisfy { word($0) || $0 == "-" }
                  }) else { return nil }
            if !out.contains(m) { out.append(m) }
        }
        return out.count <= mostMails ? out : nil
    }

    /// `cloudflared version 2026.5.2 (built …)`.
    static func version(_ text: String) -> [Int]? {
        guard let r = text.range(of: #"\b\d{4}\.\d{1,2}\.\d{1,3}\b"#, options: .regularExpression) else { return nil }
        return text[r].split(separator: ".").compactMap { Int($0) }
    }

    static func limitsMails(_ v: [Int]) -> Bool { !v.lexicographicallyPrecedes(mailsSince) }

    static func arguments(config: String, port: Int, mails: [String]) -> [String] {
        // A config of our own, named: the person's `~/.cloudflared/config.yml` may hold a
        // tunnel of theirs, and its rules would win over `--url`.
        ["tunnel", "--config", config, "--no-autoupdate", "--url", "http://127.0.0.1:\(port)"] + mails.flatMap { ["--allowed-mail", $0] }
    }

    /// What its log has said so far.
    struct Heard: Equatable {
        var url: String?
        /// It said that visitors have to prove an address first.
        var limited = false
        /// It is connected to Cloudflare, so the address answers.
        var connected = false
        var problem: String?

        mutating func line(_ l: String) {
            if l.contains("Your protected quick Tunnel has been created") { limited = true }
            if l.contains("Registered tunnel connection") { connected = true }
            if url == nil, let r = l.range(of: #"https://[a-z0-9]+(-[a-z0-9]+)+\.trycloudflare\.com(?![\w.-])"#, options: .regularExpression) {
                url = String(l[r])
            }
            if l.contains("failed to request quick Tunnel") { problem = "Cloudflare could not be reached" }
            else if l.contains("429 Too Many Requests") { problem = "Cloudflare opens no more links from here for now, there were too many. Try again later" }
            else if l.contains("quick tunnel provisioning failed") { problem = "Cloudflare did not open a link. Try again in a while" }
            else if l.contains("flag provided but not defined") { problem = "This cloudflared does not know how to do that" }
        }
    }
}

/// The two heads of an HTTP exchange, rewritten so that a dev server sees a visitor from
/// this Mac and the visitor never sees this Mac's address. Pure.
enum PageShareHead {
    static let limit = 64 * 1_024

    struct Request: Equatable {
        var head: Data
        var socket: Bool
        /// A person's browser opening a page, as it says itself; not a picture or a script
        /// of the page, nor a messenger drawing a preview of the link.
        var page = false
    }

    /// Ways a dev server lets its own person act on the Mac: open an editor, restart,
    /// talk to its tools. A visitor looks at the page and gets none of them.
    static let tools = ["open-in-editor", "launch-editor", "open-stack-frame", "__nextjs_restart_dev", "/_next/mcp",
                        "open-editor", "webpack-dev-server/invalidate"]

    /// The request as the page gets it; nil refuses it.
    static func request(_ raw: Data, port: Int) -> Request? {
        guard var (first, fields) = parse(raw) else { return nil }
        let line = first.components(separatedBy: " ")
        guard line.count == 3, line[2].hasPrefix("HTTP/1."), line[0] != "CONNECT", line[1].hasPrefix("/") else { return nil }
        // One that does not decode is not compared undecoded, it is refused.
        guard let path = line[1].removingPercentEncoding?.lowercased(), !tools.contains(where: path.contains) else { return nil }
        func all(_ n: String) -> [String] { fields.filter { $0.0.lowercased() == n }.map(\.1) }
        // Two ways to say how long the body is are two requests in one.
        guard all("host").count <= 1, all("content-length").count + all("transfer-encoding").count <= 1 else { return nil }
        let host = all("host").first ?? ""
        let socket = all("upgrade").contains { $0.lowercased() == "websocket" }
            && all("connection").contains { $0.lowercased().contains("upgrade") }
        first = "\(line[0]) \(line[1]) HTTP/1.1"
        let drop: Set<String> = ["host", "connection", "keep-alive", "proxy-connection", "proxy-authorization", "expect", "te",
                                 "forwarded", "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "x-forwarded-port", "x-real-ip"]
        fields = fields.filter { n, _ in
            let n = n.lowercased()
            return !drop.contains(n) && !n.hasPrefix("cf-") && (socket || n != "upgrade")
        }.map { n, v in
            // The page's own origin becomes localhost; anybody else's stays what it is, so
            // the server's defence against other sites still works.
            guard ["origin", "referer"].contains(n.lowercased()), !host.isEmpty,
                  let u = URLComponents(string: v), let h = u.host, (h + (u.port.map { ":\($0)" } ?? "")).lowercased() == host.lowercased()
            else { return (n, v) }
            let tail = n.lowercased() == "referer" ? u.percentEncodedPath + (u.percentEncodedQuery.map { "?" + $0 } ?? "") : ""
            return (n, "http://localhost:\(port)" + tail)
        }
        fields.insert(("Host", "localhost:\(port)"), at: 0)
        fields.append(("Connection", socket ? "Upgrade" : "close"))
        let page = line[0] == "GET" && all("sec-fetch-dest").first?.lowercased() == "document"
        return Request(head: build(first, fields), socket: socket, page: page)
    }

    struct Response: Equatable { var head: Data; var status: Int }

    static func response(_ raw: Data, port: Int) -> Response? {
        guard var (first, fields) = parse(raw) else { return nil }
        let line = first.components(separatedBy: " ")
        guard line.count >= 2, line[0].hasPrefix("HTTP/1."), let status = Int(line[1]) else { return nil }
        first = "HTTP/1.1 " + line.dropFirst().joined(separator: " ")
        // 1xx is not the answer yet, and 101 keeps the line.
        guard status >= 200 else { return Response(head: build(first, fields), status: status) }
        fields = fields.filter { !["connection", "keep-alive", "x-robots-tag"].contains($0.0.lowercased()) }.map { n, v in
            guard n.lowercased() == "location" else { return (n, v) }
            for own in ["localhost", "127.0.0.1", "[::1]"] {
                let base = "http://\(own):\(port)"
                if v == base { return (n, "/") }
                if v.hasPrefix(base + "/") { return (n, String(v.dropFirst(base.count))) }
            }
            return (n, v)
        }
        fields.append(("X-Robots-Tag", "noindex, nofollow"))
        fields.append(("Connection", "close"))
        return Response(head: build(first, fields), status: status)
    }

    /// Where the head ends, blank line and all.
    static func end(_ d: Data) -> Int? { d.range(of: Data("\r\n\r\n".utf8)).map { $0.upperBound - d.startIndex } }

    private static func parse(_ raw: Data) -> (String, [(String, String)])? {
        guard let text = String(data: raw, encoding: .isoLatin1) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        while lines.last == "" { lines.removeLast() }
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst()
        var out: [(String, String)] = []
        for l in lines {
            // A lone line break, a folded line or a nameless one: read two ways by two readers.
            guard !l.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0.value == 0 }), let i = l.firstIndex(of: ":"), i > l.startIndex,
                  l[..<i].unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || CharacterSet.decimalDigits.contains($0) || "!#$%&'*+-.^_`|~".unicodeScalars.contains($0)) })
            else { return nil }
            out.append((String(l[..<i]), l[l.index(after: i)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))))
        }
        guard !first.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0.value == 0 }) else { return nil }
        return (first, out)
    }

    private static func build(_ first: String, _ fields: [(String, String)]) -> Data {
        (first + "\r\n" + fields.map { "\($0.0): \($0.1)\r\n" }.joined() + "\r\n").data(using: .isoLatin1) ?? Data()
    }
}
