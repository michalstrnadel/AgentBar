import Foundation

/// How an agent uses a one-use computer: `agentbar computer …` leaves a question in
/// `computers/asks/` and reads the answer from `computers/answers/` (`docs/protocol.md`).
/// Any agent with a shell can, whoever makes it. Closed until the person switched it on;
/// then only looking at what is open and closing it work without that.
/// The folders are the person's alone (0700). Main queue only.
final class ComputerDoor {
    static let shared = ComputerDoor()
    /// A question nobody was there to answer is not acted on later.
    static let stale: TimeInterval = 30

    var computers = Computers.shared
    var folder = AgentBarHome.url("computers", isDirectory: true)
    var agents: () -> Bool = { ComputerPrefs.agents }
    var now: () -> Date = Date.init
    /// The session a process runs under, by its ancestors.
    var asker: (Int32) -> Session? = { pid in
        let above = ProcessAncestry.liveChain(from: pid)
        return above.lazy.compactMap { p in AgentActions.currentSessions().first { $0.pid == p } }.first
    }

    /// Where the asker really is, from the system and not from what it wrote.
    var place: (Int32) -> String? = { ListeningSockets.cwd(of: $0) }

    private var asks: URL { folder.appendingPathComponent("asks", isDirectory: true) }
    private var answers: URL { folder.appendingPathComponent("answers", isDirectory: true) }
    private var watch: FolderWatch?

    func start() {
        let fm = FileManager.default
        for d in [folder, asks, answers] { _ = Self.make(d) }
        for u in (try? fm.contentsOfDirectory(at: answers, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: u) }
        watch = FolderWatch(asks, make: { [answers] in Self.make(answers) && Self.make($0) }) { [weak self] in self?.sweep() }
        sweep()
    }

    /// Nobody listens and nothing looks any more: the switch went off. Without the folder an
    /// asker is told so at once. `start` opens it again.
    func stop() {
        watch = nil
        try? FileManager.default.removeItem(at: asks)
    }

    private static func make(_ d: URL) -> Bool {
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return chmod(d.path, 0o700) == 0
    }

    func sweep() {
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: asks.path)) ?? []).sorted() where name.hasSuffix(".json") {
            let u = asks.appendingPathComponent(name), id = String(name.dropLast(5))
            var s = stat()
            let whole = lstat(u.path, &s) == 0 && s.st_mode & S_IFMT == S_IFREG && s.st_size < 256 * 1024 && s.st_uid == getuid()
            let data = whole ? try? Data(contentsOf: u) : nil
            // Taken away first: that is how the asker knows somebody is here.
            try? FileManager.default.removeItem(at: u)
            guard id.count == 32, id.allSatisfy(\.isHexDigit), let data,
                  now().timeIntervalSince1970 - TimeInterval(s.st_mtimespec.tv_sec) < Self.stale,
                  let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            answer(m) { [weak self] r in self?.write(r, id) }
        }
    }

    private func write(_ r: Result<[String: Any], ComputerTrouble>, _ id: String) {
        var o: [String: Any]
        switch r { case .success(let v): o = v; o["ok"] = true; case .failure(let t): o = ["ok": false, "error": t.text]; if t.person { o["person"] = true } }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        let to = answers.appendingPathComponent(id + ".json"), tmp = answers.appendingPathComponent(id + ".tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return }
        rename(tmp.path, to.path)
    }

    /// One question. Internal for the tests.
    func answer(_ m: [String: Any], done: @escaping Computers.Done<[String: Any]>) {
        func no(_ s: String) { done(.failure(ComputerTrouble(s))) }
        let verb = m["do"] as? String ?? "", cwd = m["cwd"] as? String ?? "", with = m["with"] as? [String: Any] ?? [:]
        let session = (m["pid"] as? Int).flatMap(Int32.init(exactly:)).flatMap(asker)
        if verb == "status" { done(.success(status())); return }
        guard verb == "close" || agents() else {
            no("Agents may not use one-use computers on this Mac. The person switches it on in Settings ▸ Sharing & Computers"); return
        }
        if ["open", "put"].contains(verb), with["empty"] as? Bool != true {
            guard let p = (m["pid"] as? Int).flatMap(Int32.init(exactly:)), let real = place(p), Self.same(real, cwd) else {
                no("AgentBar could not see which folder this comes from"); return
            }
        }
        if verb == "open" {
            guard cwd.hasPrefix("/") else { no("Where from?"); return }
            let folder = with["empty"] as? Bool == true ? nil : cwd
            let order = Computers.Order(folder: folder, project: folder.map { session?.project.isEmpty == false ? session!.project : ($0 as NSString).lastPathComponent },
                                        agent: session?.agentID, session: session?.id, via: "agent")
            // Answered at once; the asker watches `status` for as long as it wants to.
            var id: String?, why = ""
            id = computers.open(order) { if case .failure(let t) = $0 { why = t.text } }
            id == nil ? no(why) : done(.success(["id": id!, "state": "preparing"]))
            return
        }
        let id: String
        switch which(m["id"] as? String, session) { case .success(let i): id = i; case .failure(let t): done(.failure(t)); return }
        let go = { [self] in
            let over = Self.acts[verb].map { computers.using(id, $0) }
            act(verb, on: id, with, cwd: cwd) { over?(); done($0) }
        }
        guard Computers.screenActs.contains(verb) else { go(); return }
        computers.turn(id) { why in if let why { done(.failure(why)) } else { go() } }
    }

    private func act(_ verb: String, on id: String, _ with: [String: Any], cwd: String, done: @escaping Computers.Done<[String: Any]>) {
        func no(_ s: String) { done(.failure(ComputerTrouble(s))) }
        func int(_ k: String) -> Int? { with[k] as? Int }
        switch verb {
        case "close": computers.close(id, "it was closed by an agent", via: "agent") { gone in
            gone ? done(.success(["id": id, "gone": true])) : no("The engine did not confirm that it is gone; AgentBar tries again")
        }
        case "shot": computers.looks(id); computers.shot(id, done: done)
        case "click":
            guard let x = int("x"), let y = int("y") else { no("Where? click X Y"); return }
            let double = with["double"] as? Bool ?? false, right = with["right"] as? Bool ?? false
            computers.act(id, "tap", ["x": Computers.near(x), "y": Computers.near(y), "double": double, "right": right],
                          done: computers.noting(id, .click, right ? "Right-clicked" : double ? "Double-clicked" : "Clicked", .agent, done))
        case "drag":
            guard let x = int("x"), let y = int("y"), let tx = int("toX"), let ty = int("toY") else { no("From where to where?"); return }
            computers.hand(id, .drag(x: x, y: y, toX: tx, toY: ty), by: .agent, done: done)
        case "type":
            guard let t = with["text"] as? String else { no("Which text?"); return }
            computers.typeForAgent(id, t, done: done)
        case "key":
            guard let k = with["key"] as? String, k.count <= 40 else { no("Which key?"); return }
            computers.act(id, "key", ["key": k], done: computers.noting(id, .key, ComputerTrail.pressed(k), .agent, done))
        case "scroll":
            guard let dy = int("dy") else { no("How far? scroll PIXELS"); return }
            computers.hand(id, .scroll(x: int("x") ?? 640, y: int("y") ?? 400, dy: dy), by: .agent, done: done)
        case "go":
            guard let u = with["url"] as? String else { no("Where to?"); return }
            computers.go(id, u, done: done)
        case "port":
            guard let p = int("port") else { no("Which port?"); return }
            computers.let_(id, p, done: done)
        case "run":
            guard let argv = with["argv"] as? [String] else { no("Which command?"); return }
            computers.run(id, argv, seconds: int("seconds") ?? 120, done: done)
        case "put":
            guard let p = with["path"] as? String else { no("Which file?"); return }
            computers.put(id, p, cwd: cwd, into: with["into"] as? String, done: done)
        case "get":
            guard let p = with["path"] as? String else { no("Which file?"); return }
            computers.get(id, p, done: done)
        default: no("There is no such command. See `agentbar computer help`")
        }
    }

    /// What the person is told an agent does. Never with what: a command or a text is the
    /// agent's business until somebody asks.
    static let acts = ["click": "Clicking", "drag": "Dragging", "type": "Typing", "key": "Typing", "scroll": "Scrolling", "go": "Opening a page",
                       "run": "Running a command", "put": "Copying a file in", "get": "Taking a file out", "shot": "Looking"]

    private static func same(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).resolvingSymlinksInPath().path == URL(fileURLWithPath: b).resolvingSymlinksInPath().path
    }

    /// The one named; otherwise the asker's own, then the only one a person opened.
    /// Another session's is never picked for it.
    private func which(_ id: String?, _ s: Session?) -> Result<String, ComputerTrouble> {
        let live = computers.all.filter { $0.link.state != .failed && $0.link.state != .closing }
        if let id { return computers.one(id) != nil ? .success(id) : .failure(ComputerTrouble("That computer is gone")) }
        if let s, let own = live.last(where: { $0.order.session == s.id }) { return .success(own.link.id) }
        let free = live.filter { $0.order.session == nil }
        if free.count == 1 { return .success(free[0].link.id) }
        return .failure(ComputerTrouble(live.isEmpty ? "None is open. Open one with `agentbar computer open`" : "Say which one with --id; `agentbar computer status` lists them"))
    }

    func status() -> [String: Any] {
        let o = computers.offer
        var r: [String: Any] = ["agentsAllowed": agents(), "computers": computers.all.map { one -> [String: Any] in
            var c: [String: Any] = ["id": one.link.id, "state": one.link.state.rawValue, "note": one.link.note, "title": one.link.title,
                                    "endsAt": Int(one.link.endsAt), "width": one.link.width, "height": one.link.height]
            c["project"] = one.link.project
            c["session"] = one.link.session
            if let p = one.plan { c["copied"] = p.files.count; c["leftOut"] = Array((p.secrets + p.large).prefix(50)) }
            return c
        }]
        r["engine"] = o.engine
        r["block"] = o.block
        return r
    }
}
