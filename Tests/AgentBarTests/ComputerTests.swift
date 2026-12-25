import Cocoa
import Network
import Testing
@testable import AgentBar

/// One-use computers with an engine that is made up. The real one is
/// `Scripts/computer-test.sh`.
private final class FakeLine: ComputerLine {
    var onEvent: (([String: Any]) -> Void)?, onBytes: ((UInt32, Data) -> Void)?, onEnd: (() -> Void)?
    var complaint = ""
    private let lock = NSLock()
    private var _asked: [(String, [String: Any])] = [], _told: [(String, [String: Any])] = []
    var asked: [(String, [String: Any])] { lock.lock(); defer { lock.unlock() }; return _asked }
    var told: [(String, [String: Any])] { lock.lock(); defer { lock.unlock() }; return _told }
    var passed = Data()
    var closed = false
    var held: [(Result<ComputerReply, ComputerTrouble>) -> Void] = []
    var replies: [String: Result<ComputerReply, ComputerTrouble>] = [:]
    func here(within: TimeInterval) -> Bool { true }
    func ask(_ what: String, _ with: [String: Any], wait: TimeInterval, done: @escaping (Result<ComputerReply, ComputerTrouble>) -> Void) {
        lock.lock(); _asked.append((what, with)); lock.unlock()
        if what == "look" { held.append(done); return }
        done(replies[what] ?? .success(ComputerReply()))
    }
    func tell(_ what: String, _ with: [String: Any]) { lock.lock(); _told.append((what, with)); lock.unlock() }
    func pass(_ stream: UInt32, _ bytes: Data) { lock.lock(); passed += bytes; lock.unlock() }
    func close() { guard !closed else { return }; closed = true; onEnd?() }
}

private final class FakeEngine: ComputerEngine {
    let id = "fake", name = "Fake"
    var standing = ComputerStanding.ready
    var image = true, built = 0, woken = 0
    var line = FakeLine()
    var running: Set<String> = [], removed: [String] = []
    var sticks = 0          // removals that do not work
    var trouble: ComputerTrouble?
    var specs: [ComputerSpec] = [], ran: [[String]] = []
    var result = ComputerShell.Result(status: 0)
    var others: [String] = []
    func wake() -> Bool { woken += 1; standing = .ready; return true }
    func has(image: String) -> Bool { image.hasPrefix("agentbar-computer:") && self.image }
    func build(_ recipe: ComputerRecipe, line: @escaping (String) -> Void, stop: @escaping () -> Bool) throws { built += 1; image = true }
    func drop(imagesBut keep: String?) {}
    func start(_ spec: ComputerSpec) throws -> ComputerLine {
        if let trouble { throw trouble }
        specs.append(spec); running.insert(spec.name); line = FakeLine(); return line
    }
    func exec(_ name: String, _ argv: [String], feed: ComputerShell.Feed, into: FileHandle?, limit: Int, timeout: TimeInterval) -> ComputerShell.Result {
        ran.append(argv); into?.write(result.out); return result
    }
    func remove(_ name: String) -> Bool {
        if sticks > 0 { sticks -= 1; return false }
        removed.append(name); running.remove(name); return true
    }
    func leftovers(owner: String) -> [String] { others }
}

private func recipeFolder() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Scripts/computer", isDirectory: true)
}

private func scratch() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("computer-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u.resolvingSymlinksInPath()
}

private func git(_ args: [String], _ dir: URL) { _ = WorkDiff.git(args, in: dir.path) }

@MainActor @Suite(.serialized) struct ComputerTests {
    private func until(_ what: @autoclosure () -> Bool) async throws {
        for _ in 0..<6000 where !what() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(what())
    }

    private func make(_ e: FakeEngine = FakeEngine(), folder: URL? = nil) throws -> (Computers, FakeEngine, Box) {
        let c = Computers(), box = Box()
        c.engines = { [e] }
        c.recipe = { ComputerRecipe(folder: recipeFolder()) }
        c.allowed = { box.allowed }
        c.chosen = { nil }
        c.paused = { box.paused }
        c.sessions = { box.sessions }
        c.serves = { box.ports.contains($0) }
        c.now = { box.now }
        c.record = { box.records.append($0) }
        c.owner = "test"
        c.folder = try folder ?? scratch()
        c.look()
        return (c, e, box)
    }

    final class Box {
        var allowed = true, paused = false, ports: Set<Int> = [], now = Date(timeIntervalSince1970: 1_800_000_000)
        var sessions: [Session] = [], records: [[String: Any]] = []
    }

    private func opened(_ c: Computers, _ order: Computers.Order = .init(via: "phone")) async throws -> String {
        try await until(c.block == nil)
        let id = try #require(c.open(order) { _ in })
        try await until(c.one(id)?.link.state != .preparing)
        return id
    }

    @Test func opensAndIsGoneWhenClosed() async throws {
        let (c, e, box) = try make()
        let id = try await opened(c)
        #expect(c.one(id)?.link.state == .ready)
        #expect(e.running == ["agentbar-computer-" + id])
        #expect(e.specs[0].owner == "test")
        #expect(e.line.asked.first?.0 == "begin")
        var gone = false
        c.close(id, "it was closed on the phone", via: "phone") { gone = $0 }
        #expect(c.one(id)?.link.state == .closing)
        try await until(gone)
        #expect(c.all.isEmpty && e.running.isEmpty && e.line.closed)
        #expect(box.records.map { $0["change"] as? String } == ["opened", "closed"])
        #expect(box.records.allSatisfy { $0["via"] as? String == "phone" })
    }

    @Test func saysWhyNot() async throws {
        let (c, _, box) = try make()
        try await until(c.block == nil)
        box.allowed = false
        #expect(c.open(.init(via: "phone")) { _ in } == nil)
        #expect(c.block?.contains("Settings") == true)
        box.allowed = true; box.paused = true
        #expect(c.block?.contains("stopped") == true)
        box.paused = false
        _ = try await opened(c); _ = try await opened(c)
        #expect(c.block?.contains("Two") == true)
        c.engines = { [] }
        c.look()
        try await until(c.offer.engine == nil)
        #expect(c.block?.contains("Install OrbStack") == true)
        // Nothing to run it in comes first: the switch cannot be turned on without that.
        box.allowed = false
        #expect(c.block?.contains("Install OrbStack") == true)
    }

    @Test func buildsOnceAndWakesTheEngine() async throws {
        let e = FakeEngine()
        e.image = false; e.standing = .asleep
        let (c, _, _) = try make(e)
        _ = try await opened(c)
        #expect(e.built == 1 && e.woken == 1)
        _ = try await opened(c)
        #expect(e.built == 1 && e.woken == 1)
    }

    @Test func aFailureStaysToBeReadAndLeavesNothing() async throws {
        let e = FakeEngine()
        e.trouble = ComputerTrouble("Your home network could not be closed to it, so it was not opened")
        let (c, _, box) = try make(e)
        let id = try await opened(c)
        #expect(c.one(id)?.link.state == .failed)
        #expect(c.one(id)?.link.note.contains("home network") == true)
        #expect(e.running.isEmpty && e.removed.contains("agentbar-computer-" + id))
        box.now += Computers.failedStays + 1
        c.tick()
        #expect(c.all.isEmpty)
    }

    @Test func goesWhenNobodyUsesIt() async throws {
        let (c, _, box) = try make()
        let id = try await opened(c)
        box.now += Computers.idle - 100
        c.tick()
        #expect(c.one(id)?.link.note == "Closes in 2 minutes unless it is used")
        c.hand(id, .key(.enter)) { _ in }
        #expect(c.one(id)?.link.note == "")
        #expect(c.one(id)?.link.endsAt == box.now.addingTimeInterval(Computers.idle).timeIntervalSince1970)
        box.now += Computers.idle + 1
        c.tick()
        try await until(c.all.isEmpty)
        #expect(box.records.last?["why"] as? String == "nobody used it")
    }

    @Test func neverOlderThanFourHours() async throws {
        let (c, _, box) = try make()
        let id = try await opened(c)
        for _ in 0..<16 { box.now += 15 * 60 - 1; c.hand(id, .key(.enter)) { _ in }; c.tick() }
        #expect(c.one(id)?.link.note == "Closes in a minute")
        box.now += 20
        c.tick()
        try await until(c.all.isEmpty)
    }

    private func session(_ id: String, _ cwd: String = "/x", pid: Int = 0) throws -> Session {
        let u = try scratch().appendingPathComponent(id + ".json")
        try JSONSerialization.data(withJSONObject: ["agent": "codex", "sessionId": id, "state": "tool", "started": true, "cwd": cwd,
                                                    "project": "p", "pid": pid, "ts": Int(Date().timeIntervalSince1970),
                                                    "startedAt": Int(Date().timeIntervalSince1970)] as [String: Any]).write(to: u)
        return try #require(Session(fileURL: u))
    }

    @Test func goesWithItsSessionAndWithAStop() async throws {
        let (c, _, box) = try make()
        box.sessions = [try session("s1")]
        let id = try await opened(c, .init(agent: "codex", session: "s1", via: "agent"))
        c.tick()
        box.sessions = []
        c.tick()
        #expect(c.one(id)?.link.state == .ready)   // a row can be gone for a moment
        box.now += Computers.grace
        c.tick()
        try await until(c.all.isEmpty)
        #expect(box.records.last?["why"] as? String == "its session ended")
        _ = try await opened(c)
        c.closeAll("everything was stopped")
        try await until(c.all.isEmpty)
    }

    @Test func aRemovalThatHangsIsAskedAgain() async throws {
        let (c, e, _) = try make()
        let id = try await opened(c)
        e.sticks = 2
        var gone: Bool?
        c.close(id, "x") { gone = $0 }
        try await until(gone != nil)
        #expect(gone == true && e.running.isEmpty)
    }

    @Test func oneThatStopsByItselfSaysSo() async throws {
        let (c, e, _) = try make()
        let id = try await opened(c)
        e.line.close()
        try await until(c.one(id)?.link.state == .failed)
        try await until(e.running.isEmpty)
    }

    @Test func leftoversOfACrashGo() async throws {
        let (c, e, _) = try make()
        e.others = ["agentbar-computer-old"]
        _ = try await opened(c)
        #expect(e.removed.contains("agentbar-computer-old"))
    }

    // MARK: Pages

    @Test func addresses() {
        typealias A = Computers.Address
        #expect(A("example.com") == .web("https://example.com"))
        #expect(A("http://example.com/a?b=c") == .web("http://example.com/a?b=c"))
        #expect(A("localhost:3000/x") == .local(port: 3000, "http://localhost:3000/x"))
        #expect(A("http://127.0.0.1:3000") == .local(port: 3000, "http://localhost:3000"))
        #expect(A("http://0.0.0.0:3000/") == .local(port: 3000, "http://localhost:3000/"))
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "chrome://settings", "ftp://a.b", "about:blank", "", "a b.com",
                    "http://u:p@example.com", "localhost", "http://localhost:22", "data:text/html,x", "view-source:http://a.b", "-x"] {
            #expect(A(bad) == nil || bad == "-x", "\(bad)")
        }
    }

    @Test func theMacsPagesOnlyWhenAnAgentServesThem() async throws {
        let (c, e, box) = try make()
        let id = try await opened(c)
        var r: Result<[String: Any], ComputerTrouble>?
        c.go(id, "localhost:3000") { r = $0 }
        try await until(r != nil)
        guard case .failure(let t) = r else { Issue.record("let in"); return }
        #expect(t.text.contains("localhost:3000"))
        #expect(!e.line.asked.contains { $0.0 == "go" || $0.0 == "let" })
        box.ports = [3000]
        r = nil
        c.go(id, "localhost:3000") { r = $0 }
        try await until(r != nil)
        #expect(e.line.asked.suffix(2).map(\.0) == ["let", "go"])
        #expect(c.one(id)?.ports == [3000])
        // Asked for again at each connection: one that is not served any more is refused.
        box.ports = []
        e.line.onEvent?(["event": "open", "stream": 1, "port": 3000])
        try await until(e.line.told.contains { $0.0 == "shut" })
    }

    @Test func theTunnelCarriesBothWays() async throws {
        // On a port such as dev servers have; a few tries, because one may be taken.
        var found: NWListener?
        for _ in 0..<20 where found == nil {
            let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: .random(in: 20_000..<40_000))!)
            l.newConnectionHandler = { c in
                c.start(queue: .main)
                c.receive(minimumIncompleteLength: 1, maximumLength: 100) { d, _, _, _ in
                    c.send(content: Data("hello ".utf8) + (d ?? Data()), contentContext: .finalMessage, isComplete: true, completion: .idempotent)
                }
            }
            var up: Bool?
            l.stateUpdateHandler = { if case .ready = $0 { up = true } else if case .failed = $0 { up = false } }
            l.start(queue: .main)
            try await until(up != nil)
            if up == true { found = l } else { l.cancel() }
        }
        let l = try #require(found), port = Int(try #require(l.port).rawValue)
        // The answer to "may it" takes a while, and the program inside does not wait for it.
        let line = FakeLine(), t = ComputerTunnel(line: line) { _, ok in DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { ok(true) } }
        #expect(t.event(["event": "open", "stream": 7, "port": port]))
        #expect(!t.event(["event": "title", "title": "x"]))
        t.bytes(7, Data("you".utf8))
        try await until(line.passed == Data("hello you".utf8))
        try await until(line.told.contains { $0.0 == "shut" })
        #expect(line.told.contains { $0.0 == "room" && $0.1["bytes"] as? Int == 3 })
        // Not a port a dev server has: not even tried.
        #expect(t.event(["event": "open", "stream": 8, "port": 22]))
        try await until(line.told.contains { $0.0 == "shut" && $0.1["stream"] as? Int == 8 })
        t.close(); l.cancel()
    }

    // MARK: The hand

    @Test func theHandIsDataNotACommand() async throws {
        let (c, e, _) = try make()
        let id = try await opened(c)
        c.hand(id, .text("$(rm x); `y` \"z\"\n")) { _ in }
        c.hand(id, .tap(x: 5, y: Int.max, double: true)) { _ in }
        c.hand(id, .key(.interrupt)) { _ in }
        let a = Array(e.line.asked.suffix(3))
        #expect(a[0].1["text"] as? String == "$(rm x); `y` \"z\"\n")
        #expect(a[1].1["y"] as? Int == 10_000)
        #expect(a[2].1["key"] as? String == "ctrl+c")
        for m in [LinkPageMove.back, .forward, .reload] { c.hand(id, .page(m)) { _ in } }
        #expect(e.line.asked.suffix(3).map { $0.1["key"] as? String } == ["alt+left", "alt+right", "ctrl+r"])
        #expect(e.ran.isEmpty)
        var r: Result<[String: Any], ComputerTrouble>?
        c.hand(id, .text("a\u{1b}[201~")) { r = $0 }
        guard case .failure = r else { Issue.record("typed an escape"); return }
        c.hand("nope", .key(.enter)) { r = $0 }
        try await until({ if case .failure(let t) = r { return t.text.contains("gone") }; return false }())
    }

    // MARK: Looking back, and whose turn it is

    private let jpeg = Data([0xFF, 0xD8, 0xFF, 1])

    @Test func whatWasDoneCanBeLookedBackAt() async throws {
        let (c, e, box) = try make()
        c.settles = (0.05, 0.15)
        let id = try await opened(c), one = try #require(c.one(id))
        try await until(e.line.asked.contains { $0.0 == "glance" })
        #expect(one.trail.steps.map(\.what) == ["Opened it"] && one.trail.steps[0].yours && one.trail.steps[0].picture == nil)
        e.line.replies["glance"] = .success(ComputerReply(json: [:], picture: jpeg))
        c.go(id, "https://example.com/reset?token=secret", by: .agent) { _ in }
        try await until(one.trail.steps.last?.picture != nil)
        let looks = e.line.asked.filter { $0.0 == "glance" }.count
        for t in ["hunter2", "hunter3"] { c.hand(id, .text(t), by: .person) { _ in } }
        try await until(one.trail.steps.count == 3)
        try await Task.sleep(for: .milliseconds(300))
        // Typing is one step, says nothing of what, and is not photographed.
        #expect(e.line.asked.filter { $0.0 == "glance" }.count <= looks + 1 && one.trail.steps.last?.picture == nil)
        c.act(id, "key", ["key": "h"], done: c.noting(id, .key, ComputerTrail.pressed("h"), .agent) { _ in })
        try await until(one.trail.steps.count == 4)
        #expect(one.trail.steps.map(\.what) == ["Opened it", "Opened example.com", "Typed", "Pressed a key"])
        #expect(one.trail.steps.map(\.yours) == [true, false, true, false])
        let said = String(decoding: LinkProtocol.encode(one.trail.link), as: UTF8.self)
        #expect(!said.contains("hunter") && !said.contains("token"))
        // Never kept without end.
        for i in 0..<200 { box.now += 1; c.did(one, .click, "Clicked \(i)", yours: false); one.trail.show(jpeg) }
        #expect(one.trail.steps.count == ComputerTrail.most && one.trail.pictures.count == ComputerTrail.most)
        let picture = LinkTrail.pictureID(id, try #require(one.trail.steps.last?.picture))
        var got: [LinkPicture] = []
        c.pieces(of: picture) { got = $0 }
        #expect(got.last?.done == true && got.compactMap(\.chunk).reduce(Data(), +) == jpeg)
        c.close(id, "done")
        try await until(c.all.isEmpty)
        c.pieces(of: picture) { got = $0 }
        #expect(got.first?.error != nil && got.first?.chunk == nil)
    }

    @Test func aFileHandedOutIsThereAfterwardsAndNothingElseIs() async throws {
        let f = try scratch(), (c, e, _) = try make(folder: f)
        let id = try await opened(c), one = try #require(c.one(id))
        e.result.out = Data("result".utf8)
        c.get(id, "out/report.txt") { _ in }
        try await until(one.trail.files.count == 1)
        let file = one.trail.files[0]
        #expect(file.name == "report.txt" && file.bytes == 6 && one.trail.steps.last?.what == "Took out report.txt")
        c.close(id, "done")
        try await until(c.all.isEmpty)
        var got: [LinkPicture] = []
        c.pieces(of: file.id) { got = $0 }
        try await until(!got.isEmpty)
        #expect(got.compactMap(\.chunk).reduce(Data(), +) == Data("result".utf8))
        for no in [LinkTrail.prefix + id + "/file/99", LinkTrail.prefix + id + "/../../decisions.jsonl", LinkTrail.prefix + "../report.txt"] {
            got = []
            PhonePictures.found(no) { got = $0 }
            #expect(got.first?.error != nil && got.first?.chunk == nil)
        }
    }

    @Test func aTrailGoesToWhoLooksAndStops() async throws {
        let t = ComputerTrails(), p = Phone()
        var trail = LinkTrail(computer: "c")
        t.trail = { $0 == "c" ? trail : nil }
        t.moved("c")
        t.want("c", by: p)
        #expect(p.trails.count == 1)
        trail.steps = [LinkStep(id: 1, ts: 1, yours: true, kind: "click", what: "Clicked")]
        for _ in 0..<5 { t.moved("c") }
        try await until(p.trails.count == 2)
        try await Task.sleep(for: .milliseconds(400))
        #expect(p.trails.count == 2 && p.trails.last == trail)
        t.want(nil, by: p); t.moved("c")
        try await Task.sleep(for: .milliseconds(400))
        #expect(p.trails.count == 2)
    }

    /// Both hands on one screen: the person's goes first, and the agent looks again.
    @Test func thePersonGoesFirst() async throws {
        let (c, e, box) = try make()
        let d = ComputerDoor(), s = try session("s1", "/x")
        box.sessions = [s]
        c.afterglow = 0; c.quiet = 0.5; c.longestTurn = 20
        d.computers = c; d.agents = { true }; d.asker = { _ in s }
        let id = try await opened(c, .init(agent: "codex", session: "s1", via: "agent")), one = try #require(c.one(id))
        func agent(_ verb: String, _ with: [String: Any] = [:]) async throws -> ComputerTrouble? {
            var r: Result<[String: Any], ComputerTrouble>?
            d.answer(["do": verb, "pid": 1, "with": with]) { r = $0 }
            try await until(r != nil)
            if case .failure(let t) = r! { return t }
            return nil
        }
        let click: [String: Any] = ["x": 1, "y": 2]
        func taps() -> Int { e.line.asked.filter { $0.0 == "tap" }.count }
        #expect(try await agent("click", click) == nil && one.link.yours == nil)
        c.byPerson(id, .tap(x: 9, y: 9, double: false)) { _ in }
        try await until(taps() == 2)
        #expect(one.link.yours == true)
        // What is not the screen goes on meanwhile.
        #expect(try await agent("run", ["argv": ["true"]]) == nil)
        #expect(one.link.yours == true)
        let began = Date()
        let why = try await agent("click", click)
        #expect(why?.person == true && why?.text.contains("shot") == true && taps() == 2)
        #expect(Date().timeIntervalSince(began) > 0.1 && one.link.yours == nil)
        // Quiet now, but the screen is another one than the agent knows.
        #expect(try await agent("key", ["key": "enter"])?.person == true)
        e.line.replies["shot"] = .success(ComputerReply(json: [:], picture: Data([0x89, 0x50, 0x4E, 0x47])))
        #expect(try await agent("shot") == nil)
        #expect(try await agent("click", click) == nil && taps() == 3)
    }

    @Test func aKeyboardThatIsUpHoldsItAndNobodyWaitsForEver() async throws {
        let (c, e, box) = try make()
        let d = ComputerDoor(), s = try session("s1", "/x")
        box.sessions = [s]
        c.quiet = 0.4; c.longestTurn = 0.3; c.afterglow = 0
        d.computers = c; d.agents = { true }; d.asker = { _ in s }
        let id = try await opened(c, .init(agent: "codex", session: "s1", via: "agent")), one = try #require(c.one(id))
        c.touched(id)
        var r: Result<[String: Any], ComputerTrouble>?
        d.answer(["do": "type", "pid": 1, "with": ["text": "x"]]) { r = $0 }
        // The phone says so: whoever holds it sees that somebody waits.
        #expect(one.link.doing == "Waiting" && one.link.yours == true)
        try await until(r != nil)
        guard case .failure(let t) = r else { Issue.record("typed"); return }
        #expect(t.person && t.text.contains("moment") && !e.line.asked.contains { $0.0 == "type" })
        // One that nobody else uses says nothing of whose it is.
        let mine = try await opened(c)
        c.byPerson(mine, .key(.tab)) { _ in }
        #expect(c.one(mine)?.link.yours == nil)
    }

    /// Nothing signed says that a keyboard is up, so that alone cannot keep an agent off for good.
    @Test func anOpenKeyboardHoldsOnlySoLong() async throws {
        let (c, _, _) = try make()
        c.quiet = 0.05; c.longestHold = 0.3
        let id = try await opened(c), one = try #require(c.one(id))
        c.holds(id)
        #expect(c.held(one))
        for _ in 0..<30 { c.holds(id); try await Task.sleep(for: .milliseconds(20)) }
        #expect(!c.held(one))
        // Their own hand is another matter, and starts the count again.
        c.byPerson(id, .key(.tab)) { _ in }
        try await until(!c.held(one))
        c.holds(id)
        #expect(c.held(one))
    }

    /// A tap into a field is followed by the text: no picture of it on the way in.
    @Test func nothingIsPhotographedWhileTextGoesIn() async throws {
        let (c, e, _) = try make()
        let id = try await opened(c), one = try #require(c.one(id))
        try await until(e.line.asked.contains { $0.0 == "glance" })
        c.settles = (0.05, 0.1)
        e.line.replies["glance"] = .success(ComputerReply(json: [:], picture: jpeg))
        one.typing = 1
        c.did(one, .click, "Clicked", yours: true)
        let looks = e.line.asked.filter { $0.0 == "glance" }.count
        try await Task.sleep(for: .milliseconds(400))
        #expect(e.line.asked.filter { $0.0 == "glance" }.count == looks && one.trail.steps.last?.picture == nil)
        one.typing = 0
        // Letters one by one are text as well.
        c.did(one, .key, ComputerTrail.pressed("h"), yours: false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(e.line.asked.filter { $0.0 == "glance" }.count == looks)
        c.did(one, .key, ComputerTrail.pressed("enter"), yours: false)
        try await until(one.trail.steps.last?.picture != nil)
    }

    @Test func aLongTextStopsWhenThePersonTakesOver() async throws {
        let (c, e, _) = try make()
        let id = try await opened(c), one = try #require(c.one(id))
        var r: Result<[String: Any], ComputerTrouble>?
        c.typeForAgent(id, String(repeating: "a", count: 90)) { r = $0 }
        try await until(r != nil)
        let typed: [Int] = e.line.asked.filter { $0.0 == "type" }.compactMap { ($0.1["text"] as? String)?.count }
        #expect(typed == [40, 40, 10])
        #expect(one.trail.steps.filter { $0.kind == "type" }.count == 1)
        r = nil
        c.typeForAgent(id, String(repeating: "b", count: 90)) { r = $0 }
        c.touched(id)
        try await until(r != nil)
        guard case .failure(let t) = r else { Issue.record("went on"); return }
        #expect(t.person && t.text.contains("40 of 90"))
    }

    @Test func theDoorShutsAndOpensAgain() async throws {
        let f = try scratch(), d = ComputerDoor(), asks = f.appendingPathComponent("asks")
        d.folder = f; d.agents = { false }; d.asker = { _ in nil }
        let ask = { try Data(#"{"do":"status","cwd":"/x","pid":1}"#.utf8).write(to: asks.appendingPathComponent(String(repeating: "a", count: 32) + ".json"), options: .atomic) }
        let answer = f.appendingPathComponent("answers/" + String(repeating: "a", count: 32) + ".json")
        d.start()
        try ask()
        try await until(FileManager.default.fileExists(atPath: answer.path))
        d.stop()
        #expect(!FileManager.default.fileExists(atPath: asks.path))
        d.stop()
        d.start()
        #expect(!FileManager.default.fileExists(atPath: answer.path))
        try ask()
        try await until(FileManager.default.fileExists(atPath: answer.path))
        d.stop()
    }

    @Test func theMenuSaysWhoHasIt() {
        var c = LinkComputer(id: "a", state: .ready, note: "", agent: "codex", session: nil, project: nil, startedAt: 0, endsAt: 1, width: 1280, height: 800, title: "", doing: "Clicking")
        #expect(ComputerMenu.lines(c).contains("The agent is clicking"))
        c.yours = true
        #expect(ComputerMenu.lines(c).contains("You have it on the iPhone") && !ComputerMenu.lines(c).contains { $0.contains("clicking") })
    }

    /// A phone or a Mac from before this says less and still understands the rest.
    @Test func anOlderEndKeepsWorking() throws {
        let old = #"{"id":"a","state":"ready","note":"","startedAt":1,"endsAt":2,"width":1280,"height":800,"title":""}"#
        let c = try #require(LinkProtocol.decode(LinkComputer.self, Data(old.utf8)))
        #expect(c.yours == nil && c.doing == nil)
        var m = try #require(JSONSerialization.jsonObject(with: LinkProtocol.encode(LinkMac(mailBlock: "x"))) as? [String: Any])
        m["mailBlock"] = nil
        #expect(LinkProtocol.decode(LinkMac.self, try JSONSerialization.data(withJSONObject: m))?.mailBlock == nil)
        // Taking turns only holds something back, and needs no face; the hand itself does.
        #expect(LinkAction.hand(computer: "a", .key(.enter)).needsProof)
    }

    // MARK: Files

    @Test func theCopyLeavesSecretsAndIgnoredFilesOut() throws {
        let d = try scratch()
        git(["init", "-q"], d)
        for (n, t) in ["a.txt": "a", "sub/b č.txt": "b", ".env": "S", ".env.local": "S", "sub/.env": "S", "server.pem": "S", "id_rsa": "S",
                       "Key.P8": "S", "ignored.txt": "i", ".gitignore": "ignored.txt\n", ".npmrc": "S"] {
            let u = d.appendingPathComponent(n)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(t.utf8).write(to: u)
        }
        git(["add", "-f", "a.txt", ".env"], d)       // tracked, and a secret all the same
        try FileManager.default.createSymbolicLink(atPath: d.path + "/link", withDestinationPath: "/etc/hosts")
        let p = try #require(try ComputerCopy.plan(d.appendingPathComponent("sub").path))
        #expect(p.files == [".gitignore", "a.txt", "link", "sub/b č.txt"])
        #expect(p.secrets.count == 7)
        #expect(try ComputerCopy.plan(d.path, home: d.path) == nil)    // a home folder that is a checkout
        #expect(try ComputerCopy.plan(try scratch().path) == nil)
        // A repository that says its files are somewhere else.
        let liar = try scratch()
        git(["init", "-q"], liar)
        git(["config", "core.worktree", d.path], liar)
        #expect(try ComputerCopy.plan(liar.path) == nil)
        // The tar has exactly these, and the link as a link.
        let out = try scratch()
        let r = ComputerShell.run("/usr/bin/tar", ["-x", "-f", "-", "-C", out.path], environment: ComputerShell.environment(),
                                  feed: ComputerCopy.feed(p.files, from: p.top))
        #expect(r.ok, "\(r.err)")
        #expect(try String(contentsOf: out.appendingPathComponent("sub/b č.txt"), encoding: .utf8) == "b")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: out.path + "/link") == "/etc/hosts")
        #expect(!FileManager.default.fileExists(atPath: out.path + "/.env"))
    }

    @Test func onlyTheProjectsFilesGoIn() throws {
        let d = try scratch()
        try Data("x".utf8).write(to: d.appendingPathComponent("a.txt"))
        try Data("x".utf8).write(to: d.appendingPathComponent(".env"))
        #expect(try ComputerCopy.offered("a.txt", cwd: d.path, top: d.path).files == ["a.txt"])
        #expect(try ComputerCopy.offered(d.path, cwd: "/", top: d.path).files == [d.lastPathComponent + "/a.txt"])
        #expect(throws: ComputerTrouble.self) { try ComputerCopy.offered(".env", cwd: d.path, top: d.path) }
        #expect(throws: ComputerTrouble.self) { try ComputerCopy.offered("/etc/hosts", cwd: d.path, top: d.path) }
        #expect(throws: ComputerTrouble.self) { try ComputerCopy.offered(NSHomeDirectory() + "/.zshrc", cwd: d.path, top: NSHomeDirectory()) }
        try FileManager.default.createSymbolicLink(atPath: d.path + "/out", withDestinationPath: "/etc/hosts")
        #expect(throws: ComputerTrouble.self) { try ComputerCopy.offered("out", cwd: d.path, top: d.path) }
    }

    @Test func whatComesOutLandsInItsOwnFolder() async throws {
        let f = try scratch()
        for (p, n) in ["../../x.png": "x.png", "/etc/passwd": "passwd", "..": "file", "a/.zshrc": "zshrc", "a\u{202e}gnp.exe": "agnp.exe", "b/": "b"] {
            let u = ComputerCopy.landing(p, in: f)
            #expect(u.lastPathComponent == n)
            #expect(u.deletingLastPathComponent().path == f.path)
        }
        let (c, e, _) = try make(folder: f)
        let id = try await opened(c)
        e.result.out = Data("result".utf8)
        var r: Result<[String: Any], ComputerTrouble>?
        c.get(id, "out/../../r.txt") { r = $0 }
        try await until(r != nil)
        let path = try #require(try r?.get()["path"] as? String)
        #expect(path == f.path + "/" + id + "/r.txt")
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "result")
        #expect(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        #expect(e.ran.last == ["computer-desk", "give", "out/../../r.txt"])
        e.result = ComputerShell.Result(status: 3, err: "Not a regular file\n")
        r = nil
        c.get(id, "dir") { r = $0 }
        try await until(r != nil)
        guard case .failure(let t) = r else { Issue.record("came out"); return }
        #expect(t.text.contains("Not a regular file"))
        #expect(!FileManager.default.fileExists(atPath: f.path + "/" + id + "/dir"))
    }

    // MARK: Looking

    private final class Phone: ComputerViewer {
        var frames: [LinkFrame] = []
        var trails: [LinkTrail] = []
        func send(_ m: MacMessage) {
            if case .trail(let t) = m { trails.append(t) }
            if case .frame(let f) = m { frames.append(f) } }
    }

    @Test func onePictureAtATimeAndOnlyWhileLookedAt() async throws {
        let l = ComputerLooks(), line = FakeLine(), a = Phone()
        l.line = { $0 == "c" ? line : nil }
        l.opened = { _ in }
        l.want("c", by: a)
        try await until(line.held.count == 1)
        #expect(line.asked[0].1["now"] as? Bool == true)
        let jpeg = Data([0xFF, 0xD8, 0xFF]) + Data(repeating: 7, count: 100_000)
        line.held.removeFirst()(.success(ComputerReply(picture: jpeg)))
        try await until(a.frames.last?.last == true)
        #expect(a.frames.map(\.chunk).reduce(Data(), +) == jpeg)
        #expect(a.frames.filter(\.last).count == 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(line.held.isEmpty)                    // not seen yet, so nothing is asked
        l.seen("c", 99, by: a)
        #expect(line.held.isEmpty)
        l.seen("c", a.frames[0].seq, by: a)
        try await until(line.held.count == 1)
        l.want(nil, by: a)
        #expect(line.told.last?.0 == "hush")
        a.frames = []
        line.held.removeFirst()(.success(ComputerReply(picture: jpeg)))
        try await Task.sleep(for: .milliseconds(50))
        #expect(a.frames.isEmpty)
        // What is not a JPEG is not passed on.
        l.want("c", by: a)
        try await until(line.held.count == 1)
        line.held.removeFirst()(.success(ComputerReply(picture: Data("<html>".utf8))))
        try await Task.sleep(for: .milliseconds(50))
        #expect(a.frames.isEmpty)
    }

    @Test func aSlowRoadGetsSmallerPictures() {
        var p = ComputerLooks.Pace()
        p.took(0.05); #expect(p.step == 0)
        p.took(0.5); #expect(p.step == 1)
        p.took(2); #expect(p.step == 2)
        for _ in 0..<4 { p.took(0.05) }
        #expect(p.step == 1)
    }

    // MARK: The door

    @Test func agentsUseItOnlyOnceSwitchedOn() async throws {
        let (c, e, box) = try make()
        try await until(c.block == nil)
        let d = ComputerDoor()
        var on = false
        let s = try session("s1", "/x")
        box.sessions = [s]
        c.afterglow = 0.5
        d.computers = c; d.agents = { on }; d.asker = { _ in s }; d.place = { $0 == 1 ? "/x" : nil }
        func ask(_ m: [String: Any]) async throws -> [String: Any] {
            var r: Result<[String: Any], ComputerTrouble>?
            d.answer(m) { r = $0 }
            try await until(r != nil)
            switch r! { case .success(let o): return o; case .failure(let t): return ["error": t.text] }
        }
        #expect((try await ask(["do": "open", "cwd": "/x"])["error"] as? String)?.contains("Settings") == true)
        #expect(c.all.isEmpty)
        #expect(try await ask(["do": "status"])["agentsAllowed"] as? Bool == false)
        on = true
        // A folder is taken from where the asker is, whatever it writes.
        for m in [["do": "open", "cwd": "/y", "pid": 1], ["do": "open", "cwd": "/x"], ["do": "put", "cwd": "/y", "pid": 1, "with": ["path": "a"]]] as [[String: Any]] {
            #expect((try await ask(m)["error"] as? String)?.contains("which folder") == true)
        }
        #expect(c.all.isEmpty)
        let id = try #require(try await ask(["do": "open", "cwd": "/x", "with": ["empty": true], "pid": 1])["id"] as? String)
        #expect(c.one(id)?.order.session == "s1" && c.one(id)?.link.agent == "codex")
        try await until(c.one(id)?.link.state == .ready)
        #expect(try await ask(["do": "click", "pid": 1, "with": ["x": 3, "y": 4]])["error"] as? String == nil)
        #expect(e.line.asked.last?.0 == "tap")
        // Whoever looks on sees whose hand that was, until a moment after.
        #expect(c.one(id)?.link.doing == "Clicking")
        try await until(c.one(id)?.link.doing == nil)
        e.result = ComputerShell.Result(status: 2, out: Data("o".utf8), err: "e")
        let r = try await ask(["do": "run", "pid": 1, "with": ["argv": ["npm test"], "seconds": 5]])
        #expect(r["exit"] as? Int == 2 && r["out"] as? String == "o")
        #expect(e.ran.last == ["timeout", "--kill-after=3", "5", "bash", "-lc", "npm test"])
        #expect((try await ask(["do": "nonsense", "pid": 1])["error"] as? String) != nil)
        // Another session does not get this one by not saying which.
        d.asker = { _ in nil }
        #expect((try await ask(["do": "shot", "pid": 1])["error"] as? String)?.contains("--id") == true)
        on = false
        #expect(try await ask(["do": "close", "id": id])["gone"] as? Bool == true)
    }

    @Test func aQuestionNobodyWasThereForIsNotActedOnLater() throws {
        let f = try scratch(), d = ComputerDoor()
        d.folder = f
        d.start()
        let id = String(repeating: "ab", count: 16), ask = f.appendingPathComponent("asks/\(id).json")
        try Data(#"{"do":"status"}"#.utf8).write(to: ask)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: ask.path)
        d.sweep()
        #expect(!FileManager.default.fileExists(atPath: ask.path))
        #expect(!FileManager.default.fileExists(atPath: f.path + "/answers/\(id).json"))
        try Data(#"{"do":"status"}"#.utf8).write(to: ask)
        d.sweep()
        #expect(FileManager.default.fileExists(atPath: f.path + "/answers/\(id).json"))
        #expect((try FileManager.default.attributesOfItem(atPath: f.path + "/asks")[.posixPermissions] as? Int) == 0o700)
    }

    // MARK: Engines

    @Test func dockerGetsNoWayOut() {
        let a = ComputerDocker.arguments(ComputerSpec(name: "n", image: "i", owner: "o", nets: []))
        for (k, v) in [("--cap-drop", "ALL"), ("--security-opt", "no-new-privileges"), ("--user", "1000:1000"), ("--log-driver", "none"),
                       ("--memory", "3g"), ("--pids-limit", "512"), ("--cpus", "2"), ("--pull", "never")] {
            #expect(a.firstIndex(of: k).map { a[$0 + 1] } == v, "\(k)")
        }
        #expect(a.contains("--rm") && a.contains("--read-only"))
        for never in ["--volume", "-v", "--mount", "--privileged", "--env", "-e", "--publish", "-p", "--cap-add", "--network"] { #expect(!a.contains(never)) }
        let f = ComputerDocker.fence(ComputerSpec(name: "n", image: "i", owner: "o", nets: []))
        #expect(f.contains("container:n") && f.contains("NET_ADMIN"))
    }

    private final class Script {
        var calls: [[String]] = [], answers: [(String, ComputerShell.Result)] = []
        func run(_ args: [String]) -> ComputerShell.Result {
            calls.append(args)
            return answers.first { args.joined(separator: " ").contains($0.0) }?.1 ?? ComputerShell.Result(status: 0)
        }
        static func out(_ s: String, _ status: Int32 = 0) -> ComputerShell.Result { ComputerShell.Result(status: status, out: Data(s.utf8)) }
    }

    @Test func dockerFencesOrDoesNotOpen() throws {
        let s = Script(), line = FakeLine(), dir = try scratch()
        var d = ComputerDocker(tool: "/d", socket: "/h/.orbstack/run/docker.sock")
        d.folder = dir
        d.shell = { _, a, _, _, _, _, _, _, _ in s.run(a) }
        d.attach = { _, a, env in
            #expect(a.prefix(2) == ["--host", "unix:///h/.orbstack/run/docker.sock"])
            #expect(env["DOCKER_CONFIG"] == dir.path + "/.docker" && env["DOCKER_HOST"] == nil)
            return line
        }
        #expect(d.name == "OrbStack")
        let spec = ComputerSpec(name: "n", image: "i", owner: "o", nets: [])
        s.answers = [("computer-fence", Script.out("nothing"))]
        #expect(throws: ComputerTrouble.self) { try d.start(spec) }
        #expect(line.closed && s.calls.contains { $0.contains("rm") && $0.contains("n") })
        s.answers = [("computer-fence", Script.out(ComputerFence.rules(resolvers: [], nets: [])))]
        d.attach = { _, _, _ in FakeLine() }
        _ = try d.start(spec)
        s.answers = [("ps --all --quiet", Script.out("abc\n"))]
        #expect(!d.remove("n"))
        s.answers = []
        #expect(d.remove("n"))
    }

    @Test func appleFencesItselfBeforeAnythingElse() throws {
        let s = Script()
        var a = ComputerApple(tool: "/c")
        a.shell = { _, args, _, _, _, _, _, _, _ in s.run(args) }
        // A hundred real waits held the main queue for 17 s on CI, and pages other tests load ran out of time.
        a.pause = {}
        a.attach = { _, args, _ in #expect(args == ComputerApple.desk(ComputerSpec(name: "n", image: "i", owner: "o", nets: []))); return FakeLine() }
        let spec = ComputerSpec(name: "n", image: "i", owner: "o", nets: ["203.0.113.0/24"])
        _ = try a.start(spec)
        let run = try #require(s.calls.first)
        #expect(run.contains { $0.hasPrefix("FENCE=table inet") && $0.contains("203.0.113.0/24") })
        #expect(Array(run.suffix(4)) == ["i", "--then", "/bin/sleep", "14700"])
        #expect(run.contains("--read-only") && !run.contains("--ssh") && !run.contains("--volume"))
        s.answers = [("pgrep", Script.out("", 1))]
        #expect(throws: ComputerTrouble.self) { try a.start(spec) }
        s.answers = [("list", Script.out("n\n"))]
        #expect(!a.remove("n"))
        s.answers = [("system status", Script.out("", 1))]
        #expect(a.standing == .asleep)
    }

    @Test func enginesAreFoundWithoutStartingOne() {
        let orb: (String) -> Bool = { $0 == "/usr/local/bin/docker" || $0 == ComputerDocker.orb }
        let asleep = ComputerDocker.find(home: "/h", exists: orb) { _ in false }
        #expect(asleep?.name == "OrbStack" && asleep?.standing == .asleep)
        let desktop = ComputerDocker.find(home: "/h", exists: { $0.hasSuffix("/docker") || $0.hasSuffix("com.docker.backend") }) { _ in false }
        #expect(desktop?.standing == .blocked("Start Docker Desktop on the Mac first"))
        #expect(ComputerDocker.find(home: "/h", exists: { $0 == "/usr/local/bin/docker" }, open: { _ in false }) == nil)
        #expect(ComputerDocker.find(home: "/h", exists: { _ in false }, open: { _ in true }) == nil)
        // Installed and not running: it says to start it, not to install another.
        let colima = ComputerDocker.find(home: "/h", exists: { ["/opt/homebrew/bin/docker", "/opt/homebrew/bin/colima"].contains($0) }) { _ in false }
        #expect(colima?.standing == .blocked("Start Colima on the Mac first"))
        let a = FakeEngine(), b = ComputerDocker(tool: "/d", socket: "/h/.docker/run/docker.sock") { _ in false }
        #expect(ComputerEngines.pick([b, a], chosen: nil)?.id == "fake")
        #expect(ComputerEngines.pick([a, b], chosen: "docker")?.id == "docker")
    }

    @Test func theFence() {
        let r = ComputerFence.rules(resolvers: ["0.250.250.200", "nonsense; accept"], nets: ["203.0.113.0/24", "x"])
        #expect(ComputerFence.holds(r))
        #expect(r.contains("ip daddr 0.250.250.200 udp dport 53 accept") && !r.contains("nonsense"))
        #expect(r.contains("203.0.113.0/24") && !r.contains(", x"))
        #expect(!ComputerFence.holds(r.replacingOccurrences(of: "policy drop", with: "policy accept")))
        #expect(ComputerFence.net(0xC0A8_0142, mask: 0xFFFF_FF00) == "192.168.1.0/24")
        #expect(ComputerFence.net(0x0A00_0001, mask: 0xFFFF_FFFF) == "10.0.0.1/32")
        #expect(ComputerFence.net(1, mask: 0) == nil && ComputerFence.net(1, mask: 0xFF00_FF00) == nil)
        #expect(ComputerFence.resolvers("# x\nnameserver 192.168.65.7\nnameserver ::1\nnameserver 127.0.0.11\n") == ["192.168.65.7"])
        #expect(ComputerFence.nets().allSatisfy(ComputerFence.cidr))
    }

    @Test func theRecipeAndItsProgress() throws {
        let r = try #require(ComputerRecipe(folder: recipeFolder()))
        #expect(r.tag.hasPrefix("agentbar-computer:") && r.version.count == 12)
        let docker = try String(contentsOf: recipeFolder().appendingPathComponent("Dockerfile"), encoding: .utf8)
        #expect(docker.contains("@sha256:") && docker.contains("USER 1000"))
        var p = ComputerProgress()
        do { let moved = p.read("#6 7.387 264 upgraded"); #expect(!moved) }
        _ = p.read("#6 7.387 0 upgraded, 4 newly installed, 0 to remove and 0 not upgraded.")
        _ = p.read("#6 7.387 Need to get 288 MB of archives.")
        do { let moved = p.read("#6 9.1 Get:1 http://deb.debian.org/debian trixie/main arm64 chromium arm64 143.0 [71.2 MB]"); #expect(moved) }
        #expect(p.note == "Downloading, 70 of 288 MB")
        do { let moved = p.read("#6 9.1 Get:2 http://deb.debian.org/debian trixie/main arm64 a arm64 1 [512 B]"); #expect(!moved) }
        do { let moved = p.read("#6 20.1 Setting up a (1) ..."); #expect(moved) }
        #expect(p.note == "Installing, 20 %")
    }

    // MARK: The line

    @Test func aFrameThatMakesNoSenseEndsIt() {
        var b = ComputerWire.frame("J", Data("{}".utf8)) + Data([0, 0])
        let first = ComputerWire.next(&b), more = ComputerWire.next(&b)
        #expect((try? first?.get()) == Data("J{}".utf8))
        #expect(more == nil && b.count == 2)
        var long = Data([0x7F, 0, 0, 0, 1])
        if case .failure = ComputerWire.next(&long) {} else { Issue.record("took it") }
        var none = Data([0, 0, 0, 0])
        if case .failure = ComputerWire.next(&none) {} else { Issue.record("took it") }
    }

    @Test func theLineOverRealPipes() async throws {
        // A stand-in for the program inside: says it is here, then answers one question.
        let py = """
        import sys,struct,json
        o=sys.stdout.buffer
        def s(l,b): o.write(struct.pack('>I',len(b)+1)+l+b); o.flush()
        s(b'J',b'{"event":"here"}')
        while True:
            h=sys.stdin.buffer.read(4)
            if len(h)<4: break
            m=json.loads(sys.stdin.buffer.read(struct.unpack('>I',h)[0])[1:])
            if m['do']=='shot': s(b'P',struct.pack('>I',m['n'])+b'pic')
            elif m['do']=='bad': s(b'J',json.dumps({'n':m['n'],'error':'no\\x1b!'}).encode())
            elif m['do']=='die': sys.exit(1)
        """
        let w = try ComputerWire(tool: "/usr/bin/python3", args: ["-I", "-c", py], environment: ComputerShell.environment())
        var ended = false
        w.onEnd = { DispatchQueue.main.async { ended = true } }
        #expect(await Task.detached { w.here(within: 60) }.value)
        #expect(try await Task.detached { try w.askNow("shot", wait: 30).picture }.value == Data("pic".utf8))
        await #expect(throws: ComputerTrouble("no!")) { try await Task.detached { _ = try w.askNow("bad", wait: 30) }.value }
        await #expect(throws: ComputerTrouble("It is gone")) { try await Task.detached { _ = try w.askNow("die", wait: 30) }.value }
        try await until(ended)
        w.tell("after", [:])           // writes to nobody, and nothing falls over
        await #expect(throws: ComputerTrouble.self) { try await Task.detached { _ = try w.askNow("shot", wait: 5) }.value }
    }

    @Test func theShellHasLimits() {
        let env = ComputerShell.environment()
        #expect(env["SSH_AUTH_SOCK"] == nil && env["DOCKER_HOST"] == nil)
        let big = ComputerShell.run("/usr/bin/yes", [], environment: env, limit: 1000, timeout: 1)
        #expect(big.timedOut && big.out.count <= 1000)
        let r = ComputerShell.run("/bin/cat", [], environment: env, feed: .data(Data("x".utf8)))
        #expect(r.ok && r.outText == "x")
        #expect(!ComputerShell.run("/nowhere", [], environment: env).ok)
        let e = ComputerShell.run("/bin/sh", ["-c", "echo one >&2; echo two >&2; exit 4"], environment: env)
        #expect(e.status == 4 && e.complaint == "two")
    }

    @Test func menuRows() {
        var l = LinkComputer(id: "a", state: .ready, note: "", agent: "codex", session: nil, project: "site", startedAt: 0, endsAt: 0, width: 1, height: 1, title: "T")
        let i = ComputerMenu.shared.items([l])
        #expect(i.count == 1 && i[0].title == "One-Use Computer · site")
        #expect(i[0].submenu?.items.last?.title == "Close")
        let m = NSMenu()
        #expect(!ComputerMenu.shared.refresh(m, delegate: nil, [l]))
        i.forEach(m.addItem)
        l.state = .failed
        #expect(ComputerMenu.shared.refresh(m, delegate: nil, [l]))
        #expect(m.items[0].submenu?.items.last?.title == "Dismiss")
        #expect(ComputerMenu.shared.refresh(m, delegate: nil, []))
        #expect(m.items[0].submenu == nil)
    }
}
