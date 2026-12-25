import AppKit
import Network
import Testing
@testable import AgentBar

/// Shared pages. No real tunnel is ever opened here: `cloudflared` is a script that prints
/// what the real one prints (2026.9.3, quick_tunnel.go) and then waits.
@MainActor @Suite(.serialized) struct PageShareTests {
    private func head(_ s: String) -> Data { Data(s.utf8) }

    // MARK: - Rules

    @Test func addressesAreWholeOrNotAtAll() {
        #expect(PageShareRules.mails([" Ann@Example.com ", "ann@example.com", ""]) == ["ann@example.com"])
        #expect(PageShareRules.mails([]) == [])
        for bad in ["*@example.com", "a@b", "a,b@example.com", "a@example.com,b@example.com", "--url=x@example.com", "a b@example.com", "@example.com", "a@-x.com", "a@x..com", "á@example.com"] {
            #expect(PageShareRules.mails([bad]) == nil, "\(bad)")
        }
        #expect(PageShareRules.mails((0..<11).map { "a\($0)@example.com" }) == nil)
    }

    @Test func theVersionDecidesWhetherItCanBeLimited() {
        #expect(PageShareRules.version("cloudflared version 2026.5.2 (built 2026-05-27T10:15:36Z)") == [2026, 5, 2])
        #expect(PageShareRules.version("nonsense") == nil)
        #expect(!PageShareRules.limitsMails([2026, 5, 2]) && !PageShareRules.limitsMails([2026, 9, 2]) && !PageShareRules.limitsMails([2025, 12, 1]))
        #expect(PageShareRules.limitsMails([2026, 9, 3]) && PageShareRules.limitsMails([2026, 10, 0]) && PageShareRules.limitsMails([2027, 1, 0]))
    }

    @Test func theLinkIsReadFromItsOwnWords() {
        var h = PageShareRules.Heard()
        h.line("INF Requesting new quick Tunnel on trycloudflare.com...")
        h.line(#"ERR Post "https://api.trycloudflare.com/tunnel": dial tcp"#)
        h.line("INF |  https://a-b.trycloudflare.com.evil.example  |")
        #expect(h.url == nil)
        h.line("INF |  https://quiet-lime-page-four.trycloudflare.com                      |")
        #expect(h.url == "https://quiet-lime-page-four.trycloudflare.com" && !h.limited && !h.connected)
        h.line("INF Registered tunnel connection connIndex=0")
        #expect(h.connected && h.problem == nil)
        // As cloudflared 2026.5.2 said it after a handful of links in half an hour.
        h.line(#" error="invalid character 'e' looking for beginning of value" status_code="429 Too Many Requests""#)
        #expect(h.problem?.contains("too many") == true)
    }

    @Test func aVisitorLooksLocalAndAStrangerDoesNot() throws {
        let r = try #require(PageShareHead.request(head("GET /a?b HTTP/1.1\r\nHost: x-y.trycloudflare.com\r\nOrigin: https://x-y.trycloudflare.com\r\n"
            + "Referer: https://x-y.trycloudflare.com/p?q\r\nCf-Connecting-Ip: 1.2.3.4\r\nX-Forwarded-Host: x\r\nCookie: a=b\r\n\r\n"), port: 5173))
        let t = String(decoding: r.head, as: UTF8.self)
        #expect(t == "GET /a?b HTTP/1.1\r\nHost: localhost:5173\r\nOrigin: http://localhost:5173\r\nReferer: http://localhost:5173/p?q\r\nCookie: a=b\r\nConnection: close\r\n\r\n")
        let other = try #require(PageShareHead.request(head("POST / HTTP/1.1\r\nHost: x-y.trycloudflare.com\r\nOrigin: https://evil.example\r\n\r\n"), port: 5173))
        #expect(String(decoding: other.head, as: UTF8.self).contains("Origin: https://evil.example"))
        let ws = try #require(PageShareHead.request(head("GET /hmr HTTP/1.1\r\nHost: h\r\nConnection: keep-alive, Upgrade\r\nUpgrade: websocket\r\n\r\n"), port: 1))
        #expect(ws.socket && String(decoding: ws.head, as: UTF8.self).contains("Connection: Upgrade"))
    }

    @Test func whatIsReadTwoWaysOrActsOnTheMacIsRefused() {
        for bad in ["GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n",
                    "GET http://169.254.169.254/ HTTP/1.1\r\nHost: a\r\n\r\n", "CONNECT a:1 HTTP/1.1\r\nHost: a\r\n\r\n", "GET / HTTP/1.1\r\nHost: a\r\n folded: x\r\n\r\n",
                    "GET / HTTP/1.1\r\nHost: a\r\nX: 1\nY: 2\r\n\r\n", "GET /\r\n\r\n", "GET /__open-in-editor?file=x HTTP/1.1\r\nHost: a\r\n\r\n",
                    "GET /__open%2Din-editor HTTP/1.1\r\nHost: a\r\n\r\n", "POST /_next/mcp HTTP/1.1\r\nHost: a\r\n\r\n"] {
            #expect(PageShareHead.request(head(bad), port: 3000) == nil, "\(bad)")
        }
    }

    @Test func anAnswerKeepsTheMacsAddressToItself() throws {
        let r = try #require(PageShareHead.response(head("HTTP/1.1 302 Found\r\nLocation: http://localhost:3000/login?x\r\nConnection: keep-alive\r\n\r\n"), port: 3000))
        #expect(r.status == 302 && String(decoding: r.head, as: UTF8.self) == "HTTP/1.1 302 Found\r\nLocation: /login?x\r\nX-Robots-Tag: noindex, nofollow\r\nConnection: close\r\n\r\n")
        let away = try #require(PageShareHead.response(head("HTTP/1.1 302 Found\r\nLocation: http://localhost:30001/\r\n\r\n"), port: 3000))
        #expect(String(decoding: away.head, as: UTF8.self).contains("Location: http://localhost:30001/"))
    }

    // MARK: - The door

    /// Raw bytes in, everything that comes back out.
    private func talk(_ port: Int, _ text: String, more: String? = nil, until: String? = nil) async -> String {
        await withCheckedContinuation { k in
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
            var got = Data(), told = false, sentMore = false
            func end() { guard !told else { return }; told = true; c.cancel(); k.resume(returning: String(decoding: got, as: UTF8.self)) }
            func read() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { d, _, done, e in
                    if let d { got.append(d) }
                    if let more, !sentMore, got.count > 0 { sentMore = true; c.send(content: Data(more.utf8), completion: .contentProcessed { _ in }) }
                    if done || e != nil || until.map({ got.range(of: Data($0.utf8)) != nil }) == true { end() } else { read() }
                }
            }
            c.stateUpdateHandler = { s in switch s { case .waiting, .failed: end(); default: break } }
            c.start(queue: .main)
            c.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
            read()
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { end() }
        }
    }
    private func open(_ p: PageShareProxy) async throws -> Int { try #require(await withCheckedContinuation { k in p.open { k.resume(returning: $0) } }) }
    private let get = "GET / HTTP/1.1\r\nHost: x-y.trycloudflare.com\r\n\r\n"

    @Test func theDoorPassesPagesAndSockets() async throws {
        let big = String(repeating: "x", count: 900_000)
        let page = try await LocalPage { _ in LocalPage.html(big) }
        let p = PageShareProxy(port: page.port), door = try await open(p)
        let whole = await talk(door, get)
        #expect(whole.hasSuffix(big) && whole.contains("X-Robots-Tag"))
        #expect(page.asked.first?.contains("Host: localhost:\(page.port)\r\n") == true)
        let ws = await talk(door, "GET /hmr HTTP/1.1\r\nHost: h\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n", more: "ping-and-back", until: "ping-and-back")
        #expect(ws.hasPrefix("HTTP/1.1 101") && ws.hasSuffix("ping-and-back"))
        #expect(await talk(door, "GET /__open-in-editor HTTP/1.1\r\nHost: h\r\n\r\n").hasPrefix("HTTP/1.1 403"))
        #expect(page.asked.count == 2)
        page.stop()
        #expect(await talk(door, get).hasPrefix("HTTP/1.1 502"))
        p.close()
        #expect(await talk(door, get) == "")
    }

    /// A page is counted, what it loads and what fails is not, and nobody is written down.
    @Test func onlyPagesThatOpenedAreCounted() async throws {
        let page = try await LocalPage { _ in LocalPage.html("x") }
        let p = PageShareProxy(port: page.port), door = try await open(p)
        var n = 0
        p.onOpened = { n += 1 }
        let asPage = "GET / HTTP/1.1\r\nHost: h\r\nSec-Fetch-Dest: document\r\n\r\n"
        _ = await talk(door, asPage)
        _ = await talk(door, "GET /a.js HTTP/1.1\r\nHost: h\r\nSec-Fetch-Dest: script\r\n\r\n")
        #expect(await eventually { n == 1 })
        page.stop()
        #expect(await talk(door, asPage).hasPrefix("HTTP/1.1 502"))
        #expect(n == 1)
        p.close()
    }

    @Test func closingTheDoorCutsWhoIsInside() async throws {
        let page = try await LocalPage { _ in LocalPage.html("") }
        let p = PageShareProxy(port: page.port), door = try await open(p)
        async let inside = talk(door, "GET /hmr HTTP/1.1\r\nHost: h\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
        try await Task.sleep(nanoseconds: 600_000_000)
        let t = Date()
        p.close()
        #expect(await inside.hasPrefix("HTTP/1.1 101"))
        #expect(Date().timeIntervalSince(t) < 2)
    }

    // MARK: - The whole of it

    private final class Bench {
        let folder = temporaryFolder("shares"), bin = temporaryFolder("bin")
        let share: PageShare
        var facts: [[String: Any]] = []
        var paused = false, allowed = true
        var owner: PageShare.Owner? = .init(session: "s1", project: "shop", cwd: "/w/shop")
        var tool: URL { bin.appendingPathComponent("cloudflared") }

        init(version: String = "2026.9.3", body: String? = nil, limits: Bool = true) throws {
            share = PageShare(folder: folder)
            let words = body ?? """
            echo "INF Requesting new quick Tunnel on trycloudflare.com..." >&2
            \(limits ? #"case "$*" in *--allowed-mail*) echo "INF |  Your protected quick Tunnel has been created! Visit it at |" >&2;; esac"# : "")
            echo "INF |  https://quiet-lime-page.trycloudflare.com  |" >&2
            echo "INF Registered tunnel connection connIndex=0" >&2
            exec sleep 600
            """
            try """
            #!/bin/sh
            if [ "$1" = --version ]; then echo "cloudflared version \(version) (built x)"; exit 0; fi
            echo "$@" > "\(bin.path)/args"; env > "\(bin.path)/env"; echo $$ > "\(bin.path)/pid"
            \(words)
            """.write(to: tool, atomically: true, encoding: .utf8)
            chmod(tool.path, 0o700)
            share.tool.places = [tool.path]
            share.isAllowed = { [unowned self] in allowed }
            share.isPaused = { [unowned self] in paused }
            share.owner = { [unowned self] _ in owner }
            share.record = { [unowned self] f, _ in facts.append(f) }
            share.onChange = {}
            share.name.first = 0; share.name.again = 0.05; share.name.most = 0.4
            share.name.ask = { [unowned self] _ in named }
        }
        /// What the name servers say about the link.
        var named = PageShareName.Said.there
        func read(_ n: String) -> String { (try? String(contentsOf: bin.appendingPathComponent(n), encoding: .utf8)) ?? "" }
        var pid: Int32 { Int32(read("pid").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        var running: Bool { pid > 0 && kill(pid, 0) == 0 }
    }

    private func start(_ b: Bench, _ port: Int = 3_000, _ minutes: Int = 30, _ mails: [String] = []) async -> (Bool, String) {
        await withCheckedContinuation { k in b.share.share(port: port, minutes: minutes, mails: mails, via: "phone") { k.resume(returning: ($0, $1)) } }
    }

    @Test func itOpensIsWrittenDownAndEndsWithItsProcess() async throws {
        setenv("TUNNEL_NAME", "somebodys", 1)
        defer { unsetenv("TUNNEL_NAME") }
        let b = try Bench()
        #expect(await start(b, 3_000, 60, ["ann@example.com"]) == (true, "Shared for an hour"))
        #expect(b.share.shares.map(\.url) == ["https://quiet-lime-page.trycloudflare.com"])
        let left = try #require(b.share.shares.first).until - Date().timeIntervalSince1970
        #expect(left > 3_590 && left < 3_601)
        let args = b.read("args")
        #expect(args.contains("--no-autoupdate") && args.contains("--allowed-mail ann@example.com") && args.contains("--config \(b.folder.path)/3000/cloudflared.yml"))
        // Our door, never the dev server itself.
        #expect(args.contains("--url http://127.0.0.1:") && !args.contains(":3000 "))
        #expect(!b.read("env").contains("TUNNEL_"))
        #expect(b.running)
        #expect(await start(b).0 == false)
        #expect(b.share.unshare(port: 3_000, via: "phone") && b.share.shares.isEmpty && !b.share.unshare(port: 3_000))
        #expect(await eventually(30) { !b.running })
        #expect(b.facts.map { $0["change"] as? String } == ["started", "ended"])
        let text = String(describing: b.facts)
        #expect(!text.contains("trycloudflare") && !text.contains("example.com"))
        for f in b.facts { #expect(EventsIngest.row(f, id: "event:x")?.display.contains("localhost:3000") == true) }
    }

    @Test func aStubbornOneIsKilled() async throws {
        let b = try Bench(body: """
        trap '' TERM
        echo "https://quiet-lime-page.trycloudflare.com"; echo "Registered tunnel connection"
        while :; do sleep 1; done
        """)
        #expect(await start(b).0)
        b.share.endAll("AgentBar quit", quitting: true)
        #expect(await eventually(30) { !b.running })
    }

    @Test func itIsRefusedBeforeAnythingRuns() async throws {
        let b = try Bench()
        b.allowed = false
        #expect(b.share.shareBlock?.contains("Settings") == true)
        #expect(await start(b).0 == false)
        b.allowed = true; b.paused = true
        #expect(await start(b).0 == false)
        b.paused = false
        #expect(b.share.shareBlock == nil)
        for (port, minutes, mails) in [(3_000, 4, []), (3_000, 241, []), (3_000, 30, ["*@x.com"]), (3_000, 30, [" "]), (80, 30, []), (60_000, 30, [String]())] {
            #expect(await start(b, port, minutes, mails).0 == false)
        }
        b.owner = nil
        #expect(await start(b).0 == false)
        b.share.tool.places = []
        #expect(b.share.shareBlock?.contains("cloudflared") == true)
        #expect(b.read("args").isEmpty && b.facts.isEmpty && b.share.shares.isEmpty)
    }

    @Test func threeAreTheMost() async throws {
        let b = try Bench()
        for p in 3_000..<3_003 { #expect(await start(b, p).0) }
        #expect(await start(b, 3_003).0 == false)
        b.share.endAll("everything was stopped")
        #expect(b.share.shares.isEmpty)
    }

    @Test func anOlderOneCannotLimitAndSaysSo() async throws {
        let b = try Bench(version: "2026.5.2")
        let r = await start(b, 3_000, 30, ["ann@example.com"])
        #expect(!r.0 && r.1.contains("2026.5.2") && r.1.contains("2026.9.3"))
        #expect(b.read("args").isEmpty)
        #expect(await start(b).0)
        b.share.endAll("done")
    }

    /// Asked for a limit and not told of one: it closes instead of standing open.
    @Test func aLimitThatIsNotConfirmedClosesIt() async throws {
        let b = try Bench(limits: false)
        #expect(await start(b, 3_000, 30, ["ann@example.com"]).0 == false)
        #expect(b.share.shares.isEmpty && b.facts.map { $0["change"] as? String } == ["started", "ended"])
        #expect(await eventually(30) { !b.running })
    }

    /// A link that is shown before its name is known makes the visitor's own network
    /// remember that there is none.
    @Test func theLinkIsShownOnceOthersCanFindIt() async throws {
        let b = try Bench()
        b.named = .notYet
        b.share.name.most = 20
        var said: (Bool, String)?
        b.share.share(port: 3_000, minutes: 30, mails: [], via: "phone") { said = ($0, $1) }
        #expect(await eventually { b.running })
        try await Task.sleep(for: .milliseconds(400))
        #expect(said == nil && b.share.shares.map(\.url) == [""])
        // Whoever knew the address could open it by now, so it is in the record already.
        #expect(b.facts.map { $0["change"] as? String } == ["started"])
        b.named = .there
        #expect(await eventually { said?.0 == true } && b.share.shares.first?.url.isEmpty == false)
        b.share.endAll("done")
        // One whose name never comes says so and closes.
        b.named = .notYet
        b.share.name.most = 0.4
        #expect(await start(b, 3_001) == (false, "The link did not come up in time. Try again"))
        #expect(b.share.shares.isEmpty && b.facts.map { $0["change"] as? String } == ["started", "ended", "started", "ended"])
    }

    @Test func whatTheNameServersSay() {
        #expect(PageShareName.read(";; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\na-b.trycloudflare.com. 300 IN A 104.16.230.132\n") == .there)
        #expect(PageShareName.read(";; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n") == .notYet)
        #expect(PageShareName.read(";; connection timed out; no servers could be reached\n") == .silent)
        #expect(PageShareName.read("") == .silent)
    }

    /// Said before anybody types an address for nothing.
    @Test func thatItIsTooOldToLimitIsKnownBeforehand() async throws {
        let b = try Bench(version: "2026.5.2"), new = try Bench()
        for x in [b, new] { #expect(x.share.mailBlock == nil); await withCheckedContinuation { k in x.share.lookAtTool { k.resume() } } }
        #expect(b.share.mailBlock?.contains("brew upgrade cloudflared") == true && new.share.mailBlock == nil)
        // Another one was installed since.
        b.share.tool.places = new.share.tool.places
        #expect(b.share.mailBlock == nil)
    }

    @Test func aTunnelThatFailsSaysWhy() async throws {
        let gone = try Bench(body: "exit 1")
        #expect(await start(gone) == (false, "cloudflared ended before there was a link"))
        let refused = try Bench(body: #"echo "ERR failed to request quick Tunnel: dial tcp"; exec sleep 60"#)
        #expect(await start(refused) == (false, "Cloudflare could not be reached"))
        let silent = try Bench(body: "exec sleep 60")
        silent.share.patience = 0.5
        #expect(await start(silent).0 == false)
        #expect(silent.share.shares.isEmpty && silent.facts.isEmpty)
    }

    @Test func itEndsWithItsTimeItsServerAndItsSession() async throws {
        let b = try Bench()
        #expect(await start(b, 3_000, 5).0)
        b.share.check(now: Date().addingTimeInterval(290))
        #expect(b.share.shares.count == 1)
        b.share.check(now: Date().addingTimeInterval(301))
        #expect(b.share.shares.isEmpty && b.facts.last?["why"] as? String == "its time was up")
        // A restart of the dev server is not its end; staying away is.
        #expect(await start(b).0)
        let own = b.owner, t = Date()
        b.owner = nil; b.share.check(now: t); b.share.check(now: t.addingTimeInterval(10))
        b.owner = own; b.share.check(now: t.addingTimeInterval(12))
        b.owner = nil; b.share.check(now: t.addingTimeInterval(25))
        #expect(b.share.shares.count == 1)
        b.share.check(now: t.addingTimeInterval(46))
        #expect(b.share.shares.isEmpty)
        b.owner = own
        #expect(await start(b).0)
        b.owner = .init(session: "s2", project: "other", cwd: "/w/other")
        b.share.check()
        #expect(b.share.shares.isEmpty && b.facts.last?["why"] as? String == "another session took the port")
    }

    // MARK: - After a crash

    /// AgentBar gone without a word: its end of the pipe closes, and so does the tunnel.
    @Test func theKeeperEndsItWhenAgentBarIsGone() async throws {
        let b = try Bench(), t = PageShareTunnel(folder: b.folder.appendingPathComponent("3000"))
        var heard = false
        t.onHeard = { heard = heard || $0.connected }
        #expect(t.start(tool: b.tool.path, port: 1, mails: []))
        #expect(await eventually { heard } && b.running)
        t.stop()
        #expect(await eventually(30) { !b.running })
    }

    @Test func onlyWhatIsProvenOursIsEnded() async throws {
        let b = try Bench(), f = b.folder.appendingPathComponent("3000"), t = PageShareTunnel(folder: f)
        var heard = false
        t.onHeard = { heard = heard || $0.connected }
        #expect(t.start(tool: b.tool.path, port: 1, mails: []))
        #expect(await eventually { heard })
        let note = f.appendingPathComponent("running.json"), text = try String(contentsOf: note, encoding: .utf8)
        #expect(text.contains("\"pid\":\(b.pid)"))
        // The same pid, born at another moment, is somebody else.
        let o = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        var wrong = o
        wrong["sec"] = (o["sec"] as? Int ?? 0) - 1
        try JSONSerialization.data(withJSONObject: wrong).write(to: note)
        #expect(!PageShareTunnel.cleanUp(f) && b.running)
        try Data(text.utf8).write(to: note)
        b.share.cleanUp()
        #expect(await eventually(30) { !b.running })
        #expect(!FileManager.default.fileExists(atPath: f.path) && b.facts.count == 1)
        t.stop()
    }

    // MARK: - On the Mac

    @Test func theMacShowsWhatIsSharedAndOffersItsEnd() async throws {
        #expect(AppMenuModel.shareSection([]).isEmpty)
        let list = AppMenuModel.shareSection([LinkShare(port: 3_000, url: "https://a-b.trycloudflare.com", until: 0)], clock: { _ in "14:20" })
        #expect(list.first?.title == "Stop Sharing localhost:3000" && list.first?.badge == "until 14:20" && list.first?.action == .unshare(3_000))
        let url = temporaryFolder("row").appendingPathComponent("s1.json")
        try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": "tool", "project": "p", "pid": 1, "ts": 1, "started": true]).write(to: url)
        let s = try #require(Session(fileURL: url)), b = try Bench()
        #expect(PageShareMenu.items(for: s, ports: [3_000], share: b.share).map(\.title) == ["Share localhost:3000…"])
        b.allowed = false
        #expect(PageShareMenu.items(for: s, ports: [3_000], share: b.share).isEmpty)
        b.allowed = true
        #expect(await start(b).0)
        #expect(PageShareMenu.items(for: s, ports: [3_000], share: b.share).map(\.title) == ["Copy Link to localhost:3000", "Stop Sharing localhost:3000"])
        b.share.endAll("done")
    }

    @Test func noLinkReachesIt() throws {
        for u in ["agentbar://share?port=3000", "agentbar://unshare?port=3000", "agentbar://show?port=3000"] {
            #expect(URLCommands.parse(try #require(URL(string: u))) == nil)
        }
        #expect(LinkAction.share(port: 1, minutes: 5, mails: []).needsProof && !LinkAction.unshare(port: 1).needsProof)
    }
}
