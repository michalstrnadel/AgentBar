import Foundation
import Network
import Testing
@testable import AgentBar

/// A dev server for one test: answers by path, on loopback only, and keeps what it was asked.
private final class DevServer: @unchecked Sendable {
    let port: Int
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.dev-server")
    private let lock = NSLock()
    private var _asked: [String] = [], _open = 0, _most = 0
    var asked: [String] { lock.withLock { _asked } }
    var most: Int { lock.withLock { _most } }

    init() async throws {
        var made: (NWListener, Int)?
        for _ in 0..<20 where made == nil {
            let p = Int.random(in: 21_000..<39_000)
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(p))!)
            if let l = try? NWListener(using: params) { made = (l, p) }
        }
        (listener, port) = try #require(made)
        listener.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.read(c, Data()) }
        listener.start(queue: queue)
        for _ in 0..<500 where listener.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        try #require(listener.state == .ready)
    }
    deinit { listener.cancel() }

    private func read(_ c: NWConnection, _ had: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, end, e in
            guard let self, let d else { return }
            let all = had + d, text = String(decoding: all, as: UTF8.self)
            guard let head = text.range(of: "\r\n\r\n") else { if !end, e == nil { self.read(c, all) }; return }
            let length = text.range(of: #"(?i)content-length: (\d+)"#, options: .regularExpression)
                .flatMap { Int(text[$0].split(separator: " ")[1]) } ?? 0
            guard text[head.upperBound...].utf8.count >= length else { self.read(c, all); return }
            self.lock.withLock { self._asked.append(text); self._open += 1; self._most = max(self._most, self._open) }
            let path = text.split(separator: " ")[1]
            let slow = path.hasPrefix("/slow") ? 0.3 : path == "/never" ? 30 : 0
            self.queue.asyncAfter(deadline: .now() + slow) {
                self.lock.withLock { self._open -= 1 }
                c.send(content: Self.answer(String(path)), completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }

    private static func answer(_ path: String) -> Data {
        func http(_ status: String, _ headers: [String], _ body: Data) -> Data {
            Data(([ "HTTP/1.1 " + status, "Content-Length: \(body.count)", "Connection: close, X-Hop", "Keep-Alive: timeout=5"] + headers)
                .joined(separator: "\r\n").utf8) + Data("\r\n\r\n".utf8) + body
        }
        switch path {
        case "/go": return http("302 Found", ["Location: http://example.com/away"], Data())
        case "/big": return http("200 OK", ["Content-Type: application/octet-stream"], Data((0..<300_000).map { UInt8($0 % 251) }))
        case "/huge": return http("200 OK", [], Data(count: PhonePreview.mostAnswer + 1))
        default: return http("200 OK", ["Content-Type: text/html", "Set-Cookie: a=1"], Data("<html><title>My &amp; shop</title>hi</html>".utf8))
        }
    }
}

@MainActor private final class Phone {
    var got: [LinkFetched] = []
    var backlog = 0
    let id = NSObject()
    var end: PhonePreview.Phone {
        .init(id: ObjectIdentifier(id), send: { m in if case .fetched(let f) = m { MainActor.assumeIsolated { self.got.append(f) } } },
              backlog: { MainActor.assumeIsolated { self.backlog } })
    }
    func of(_ id: String) -> [LinkFetched] { got.filter { $0.id == id } }
    func body(_ id: String) -> Data { of(id).reduce(Data()) { $0 + ($1.chunk ?? Data()) } }
    func wait(_ until: () -> Bool) async throws {
        for _ in 0..<1500 { if until() { return }; try await Task.sleep(for: .milliseconds(10)) }
        Issue.record("nothing came")
    }
    func done(_ id: String) async throws { try await wait { of(id).last?.done == true } }
}

@Suite @MainActor struct PhonePreviewTests {
    /// The answers come on the main queue, which the whole suite shares: on a small CI
    /// machine it was busy for longer than a page is given.
    private func patient() -> PhonePreview { PhonePreview(patience: 180) }

    private func ask(_ s: DevServer, _ path: String, id: String = "1", method: String = "GET", headers: [String: String] = [:], body: Data? = nil) -> LinkFetch {
        LinkFetch(id: id, port: s.port, method: method, path: path, headers: headers, body: body)
    }

    @Test func aPageComesBackAndTheServerSeesLocalhost() async throws {
        let s = try await DevServer(), p = Phone(), v = patient()
        v.fetch(ask(s, "/a?b=1", method: "POST",
                    headers: ["Host": "evil.example", "Origin": "agentbar-page://x", "Referer": "agentbar-page://x/from?q=1", "Connection": "X-Mine",
                              "X-Mine": "no", "Cookie": "c=2", "Upgrade": "websocket"], body: Data("hello".utf8)),
                for: p.end, allowed: true, ports: [s.port])
        try await p.done("1")
        let first = try #require(p.of("1").first)
        #expect(first.status == 200 && first.error == nil)
        let names = Set((first.headers ?? [:]).keys.map { $0.lowercased() })
        #expect(names.contains("set-cookie") && names.contains("content-type"))
        #expect(names.isDisjoint(with: ["connection", "keep-alive"]))
        #expect(String(decoding: p.body("1"), as: UTF8.self).hasSuffix("hi</html>"))
        let asked = try #require(s.asked.first), low = asked.lowercased()
        #expect(asked.hasPrefix("POST /a?b=1 HTTP/1.1") && asked.hasSuffix("hello"))
        #expect(low.contains("\r\nhost: localhost:\(s.port)\r\n"))
        #expect(low.contains("\r\norigin: http://localhost:\(s.port)\r\n"))
        #expect(low.contains("\r\nreferer: http://localhost:\(s.port)/from?q=1\r\n"))
        #expect(low.contains("\r\ncookie: c=2\r\n"))
        #expect(!low.contains("evil") && !low.contains("x-mine") && !low.contains("websocket"))
    }

    @Test func aServerNoAgentStartedIsOnlyLookedAt() async throws {
        let s = try await DevServer(), p = Phone(), v = patient()
        v.fetch(ask(s, "/a", method: "POST"), for: p.end, allowed: true, ports: [s.port], mayChange: false)
        try await p.done("1")
        #expect(p.of("1").first?.error != nil && s.asked.isEmpty)
        v.fetch(ask(s, "/a", id: "2"), for: p.end, allowed: true, ports: [s.port], mayChange: false)
        try await p.done("2")
        #expect(p.of("2").first?.status == 200)
    }

    @Test func aRedirectIsThePhonesToFollow() async throws {
        let s = try await DevServer(), p = Phone(), v = patient()
        v.fetch(ask(s, "/go"), for: p.end, allowed: true, ports: [s.port])
        try await p.done("1")
        #expect(p.of("1").first?.status == 302)
        #expect(p.of("1").first?.headers?["Location"] == "http://example.com/away")
        #expect(s.asked.count == 1)
    }

    @Test func aLargeAnswerComesInPiecesThatWaitForTheLink() async throws {
        let s = try await DevServer(), p = Phone(), v = patient()
        p.backlog = 1 << 20
        v.fetch(ask(s, "/big"), for: p.end, allowed: true, ports: [s.port])
        try await p.wait { s.asked.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(p.got.isEmpty)
        p.backlog = 0
        try await p.done("1")
        #expect(p.body("1") == Data((0..<300_000).map { UInt8($0 % 251) }))
        #expect(p.of("1").count >= 5 && p.of("1").allSatisfy { ($0.chunk?.count ?? 0) <= PhonePreview.chunk })
        #expect(p.of("1").dropFirst().allSatisfy { $0.status == nil } && p.of("1").filter(\.done).count == 1)
    }

    @Test func tooLargeIsCutWithAReason() async throws {
        let s = try await DevServer(), p = Phone(), v = patient()
        v.fetch(ask(s, "/huge"), for: p.end, allowed: true, ports: [s.port])
        try await p.done("1")
        #expect(p.of("1").last?.error == "It is larger than 32 MB")
        #expect(p.body("1").count <= PhonePreview.mostAnswer)
    }

    @Test func onlyAnAgentsPortAndOnlyWhenAllowed() async throws {
        let s = try await DevServer(), p = Phone(), v = patient()
        v.fetch(ask(s, "/", id: "off"), for: p.end, allowed: false, ports: [s.port])
        v.fetch(ask(s, "/", id: "port"), for: p.end, allowed: true, ports: [])
        v.fetch(ask(s, "@example.com/", id: "path"), for: p.end, allowed: true, ports: [s.port])
        v.fetch(ask(s, "/", id: "verb", method: "CONNECT"), for: p.end, allowed: true, ports: [s.port])
        #expect(p.got.map(\.id) == ["off", "port", "path", "verb"])
        #expect(p.got.allSatisfy { $0.done && $0.error != nil })
        #expect(s.asked.isEmpty && v.busy == 0)
        #expect(PhonePreview.url(port: 3000, path: "//example.com/x")?.host == "localhost")
        #expect(PhonePreview.url(port: 22, path: "/") == nil)
        #expect(PhonePreview.url(port: 3000, path: "/a b") == nil && PhonePreview.url(port: 3000, path: "/\r\nX: y") == nil)
    }

    @Test func sixAtOnceAndNoneAfterThePhoneLeft() async throws {
        let s = try await DevServer(), p = Phone(), v = patient()
        for i in 0..<9 { v.fetch(ask(s, "/slow\(i)", id: "\(i)"), for: p.end, allowed: true, ports: [s.port]) }
        try await p.wait { p.got.filter(\.done).count == 9 }
        #expect(p.got.allSatisfy { $0.error == nil })
        #expect(s.most <= 6 && s.most > 1)
        p.got = []
        v.fetch(ask(s, "/never", id: "n"), for: p.end, allowed: true, ports: [s.port])
        v.fetch(ask(s, "/never", id: "m"), for: p.end, allowed: true, ports: [s.port])
        v.fetch(ask(s, "", id: "n", method: "CANCEL"), for: p.end, allowed: true, ports: [s.port])
        #expect(v.busy == 1)
        v.left(p.end.id)
        #expect(v.busy == 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(p.got.isEmpty)
    }

    @Test func aServerThatIsGoneSaysSo() async throws {
        let p = Phone(), v = patient()
        v.fetch(LinkFetch(id: "1", port: 20_999, method: "GET", path: "/", headers: [:]), for: p.end, allowed: true, ports: [20_999])
        try await p.done("1")
        #expect(p.got.last?.error == "Nothing answered on port 20999")
    }

    @Test func thePageSaysWhatItIsCalled() async throws {
        let s = try await DevServer()
        #expect(await PageTitles.fetch(s.port) == "My & shop")
        #expect(await PageTitles.fetch(20_998) == nil)
        #expect(PageTitles.title(in: "<TITLE lang=en>\n A\u{202E}b \n</TITLE>") == "Ab")
        #expect(PageTitles.title(in: "<p>x") == nil)
    }
}

@Suite struct PhoneMachineTests {
    @Test func theReadingsArePlausible() throws {
        let m = PhoneMachine.read(ports: [], previewAllowed: false, shareBlock: "no")
        for v in [m.cpu, m.memory] { let v = try #require(v); #expect((0...100).contains(v)) }
        let free = try #require(m.diskFree), size = try #require(m.diskSize)
        #expect(free > 0 && free <= size)
        #expect(try #require(m.uptime) > 0)
        #expect(!m.previewAllowed)
    }

    /// macOS then repeats an old answer, and there was no figure at all.
    @Test func theLoadIsThereAlsoWhenAskedOften() {
        PhoneMachine.rest()
        for _ in 0 ..< 40 { _ = CPULoad.ticks() }
        #expect(PhoneMachine.read(ports: [], previewAllowed: false, shareBlock: nil).cpu != nil)
    }

    @Test func aPortBelongsToOneSession() throws {
        func s(_ id: String, _ project: String) throws -> Session {
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(id).json")
            defer { try? FileManager.default.removeItem(at: u) }
            try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": "tool", "label": "", "project": project, "sessionId": id,
                                                        "cwd": "/x/\(project)", "ts": 1, "pid": 1]).write(to: u)
            return try #require(Session(fileURL: u))
        }
        let a = try s("a", "shop"), b = try s("b", "blog")
        let ports = PhoneMachine.ports([a, b], of: { $0.id == a.id ? [5173, 3000] : [3000, 4000] })
        #expect(ports.map(\.port) == [3000, 4000, 5173])
        #expect(ports.map(\.project) == ["shop", "blog", "shop"])
    }
}
