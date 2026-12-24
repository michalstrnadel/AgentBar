import Foundation

/// Using one: the hand on its screen, pages, commands, and files in and out. The same
/// way for the phone and for an agent, and each of them moves its end on.
extension Computers {
    private func live(_ id: String) -> Result<(One, ComputerLine, ComputerEngine), ComputerTrouble> {
        guard let one = one(id) else { return .failure(ComputerTrouble("That computer is gone")) }
        guard one.link.state == .ready, let l = one.line, let e = one.engine else {
            return .failure(ComputerTrouble(one.link.state == .preparing ? "It is still starting: " + one.link.note : "That computer is gone"))
        }
        use(one)
        return .success((one, l, e))
    }

    private func onMain<T>(_ done: @escaping Done<T>) -> Done<T> { { r in DispatchQueue.main.async { done(r) } } }

    /// Something for the program inside to do, with nothing to show for it.
    func act(_ id: String, _ what: String, _ with: [String: Any] = [:], done: @escaping Done<[String: Any]>) {
        let done = onMain(done)
        switch live(id) {
        case .failure(let t): done(.failure(t))
        case .success(let (one, line, _)):
            // Text goes in a character at a time.
            let wait = 15 + Double((with["text"] as? String)?.count ?? 0) / 20
            line.ask(what, with, wait: wait) { [link = one.link] r in
                done(r.map { ["title": link.title].merging(Self.said($0.json)) { $1 } })
            }
        }
    }

    /// The parts of an answer from inside that we asked for, and nothing else it says.
    private static func said(_ m: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        if let u = m["url"] as? String { out["url"] = PhoneSnapshot.cut(PhoneSnapshot.plain(u), 2000) }
        if let t = m["title"] as? String { out["title"] = PhoneSnapshot.cut(PhoneSnapshot.plain(t), 200) }
        if let l = m["loaded"] as? Bool { out["loaded"] = l }
        return out
    }

    enum Whose { case person, agent }

    /// Written down in the trail once it was done.
    func noting(_ id: String, _ kind: LinkStep.Kind, _ what: String, _ whose: Whose, _ done: @escaping Done<[String: Any]>) -> Done<[String: Any]> {
        { [weak self] r in
            if case .success = r, let self, let one = self.one(id), one.link.state == .ready { self.did(one, kind, what, yours: whose == .person) }
            done(r)
        }
    }

    private static func step(_ h: LinkHand) -> (LinkStep.Kind, String)? {
        switch h {
        case .tap(_, _, let double): (.click, double ? "Double-clicked" : "Clicked")
        case .drag: (.click, "Dragged")
        case .scroll: (.scroll, "Scrolled")
        case .text: (.type, "Typed")
        case .key(let k): (.key, ComputerTrail.pressed(k.rawValue))
        case .page(let m): (.open, m == .back ? "Went back" : m == .forward ? "Went forward" : "Reloaded the page")
        case .open: nil   // `go` knows where to
        }
    }

    func hand(_ id: String, _ h: LinkHand, by whose: Whose = .person, done: @escaping Done<[String: Any]>) {
        let done = Self.step(h).map { noting(id, $0.0, $0.1, whose, done) } ?? done
        switch h {
        case .tap(let x, let y, let double): act(id, "tap", ["x": Self.near(x), "y": Self.near(y), "double": double], done: done)
        case .drag(let x, let y, let tx, let ty):
            act(id, "drag", ["x": Self.near(x), "y": Self.near(y), "toX": Self.near(tx), "toY": Self.near(ty)], done: done)
        case .scroll(let x, let y, let dy): act(id, "scroll", ["x": Self.near(x), "y": Self.near(y), "dy": max(-4000, min(4000, dy))], done: done)
        case .text(let t):
            guard let clean = Self.text(t) else { done(.failure(ComputerTrouble("That text cannot be typed"))); return }
            let one = one(id)
            one?.typing += 1
            act(id, "type", ["text": clean]) { r in one?.typing -= 1; done(r) }
        case .key(let k): act(id, "key", ["key": k == .interrupt ? "ctrl+c" : k.rawValue], done: done)
        case .open(let url): go(id, url, by: whose, done: done)
        case .page(let m): act(id, "key", ["key": m == .back ? "alt+left" : m == .forward ? "alt+right" : "ctrl+r"], done: done)
        }
    }

    /// An agent does `what` with it now: whoever looks at the screen sees whose hand moves.
    /// The answer ends it, a moment later, so that ten clicks are one stretch and not ten.
    func using(_ id: String, _ what: String, afterglow: TimeInterval? = nil) -> () -> Void {
        guard let one = one(id) else { return {} }
        one.hands += 1
        let mine = one.hands
        if one.link.doing != what { one.link.doing = what; onChange?() }
        return { [weak self, weak one] in
            DispatchQueue.main.asyncAfter(deadline: .now() + (afterglow ?? self?.afterglow ?? 0)) {
                guard let one, one.hands == mine, one.link.doing != nil else { return }
                one.link.doing = nil
                self?.onChange?()
            }
        }
    }

    /// Numbers from outside; the program inside keeps them on the screen.
    static func near(_ v: Int) -> Int { max(-1, min(10_000, v)) }

    static func text(_ t: String) -> String? {
        guard !t.isEmpty, t.count <= 8_000,
              t.unicodeScalars.allSatisfy({ $0 == "\n" || $0 == "\t" || $0 == "\r" || !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return t
    }

    // MARK: - Pages

    enum Address: Equatable {
        case web(String)
        /// A page on `localhost`: the Mac's, or a program's inside it.
        case local(port: Int, String)

        /// http and https only. A bare "example.com" gets https, a bare localhost http.
        init?(_ raw: String) {
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t.count <= 2_000, !t.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
            if !t.lowercased().hasPrefix("http://"), !t.lowercased().hasPrefix("https://") {
                // "localhost:3000" reads as a scheme to a URL parser, and "file:…" is one.
                guard t.range(of: #"^[^/:]+(:\d{1,5})?([/?#].*)?$|^\[::1\]"#, options: .regularExpression) != nil else { return nil }
                let host = t.prefix { !":/?#".contains($0) }.lowercased()
                t = (Self.loopback.contains(host) || t.hasPrefix("[::1]") ? "http://" : "https://") + t
            }
            guard var c = URLComponents(string: t), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = c.host?.lowercased(), !host.isEmpty, c.user == nil, c.password == nil else { return nil }
            guard Self.loopback.contains(host) || host.hasSuffix(".localhost") else {
                guard let u = c.url else { return nil }
                self = .web(u.absoluteString); return
            }
            guard let port = c.port, AgentPorts.plausible.contains(port) else { return nil }
            if !host.hasSuffix(".localhost") { c.host = "localhost" }
            guard let u = c.url else { return nil }
            self = .local(port: port, u.absoluteString)
        }

        static let loopback: Set<String> = ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"]
    }

    func go(_ id: String, _ raw: String, by whose: Whose = .agent, done: @escaping Done<[String: Any]>) {
        guard let a = Address(raw) else { done(.failure(ComputerTrouble("Only http and https pages, and localhost with its port"))); return }
        func open(_ url: String) {
            switch live(id) {
            case .failure(let t): done(.failure(t))
            case .success(let (_, line, _)):
                let done = noting(id, .open, ComputerTrail.opened(url), whose, done)
                line.ask("go", ["url": url], wait: 50, done: onMain { r in done(r.map { Self.said($0.json) }) })
            }
        }
        switch a {
        case .web(let url): open(url)
        case .local(let port, let url):
            let_(id, port) { r in
                switch r { case .success: open(url); case .failure(let t): done(.failure(t)) }
            }
        }
    }

    /// Lets the computer reach one page an agent serves on this Mac, by its port. A
    /// program inside that already has the port is what `localhost` means there.
    func let_(_ id: String, _ port: Int, done: @escaping Done<[String: Any]>) {
        switch live(id) {
        case .failure(let t): done(.failure(t))
        case .success(let (one, line, _)):
            line.ask("inside", ["port": port], wait: 10, done: onMain { [self] r in
                if case .success(let a) = r, a.json["inside"] as? Bool == true { done(.success(["page": "inside", "port": port])); return }
                guard AgentPorts.plausible.contains(port), serves(port) else {
                    done(.failure(ComputerTrouble("No agent on this Mac serves localhost:\(port)"))); return
                }
                one.ports.insert(port)
                line.ask("let", ["port": port], wait: 10, done: onMain { r in
                    done(r.map { ["page": $0.json["page"] as? String == "inside" ? "inside" : "mac", "port": port] })
                })
            })
        }
    }

    // MARK: - Pictures and files

    func place(_ id: String) -> URL { folder.appendingPathComponent(id, isDirectory: true) }

    func shot(_ id: String, done: @escaping Done<[String: Any]>) {
        let done = onMain(done)
        switch live(id) {
        case .failure(let t): done(.failure(t))
        case .success(let (one, line, _)):
            one.shots += 1
            let to = ComputerCopy.landing("screen-\(one.shots).png", in: place(id)), link = one.link
            line.ask("shot", [:], wait: 20) { r in
                done(r.flatMap { a in
                    guard let p = a.picture, p.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return .failure(ComputerTrouble("There was no picture")) }
                    do {
                        let f = try ComputerCopy.create(to)
                        try f.write(contentsOf: p)
                        return .success(["path": to.path, "width": link.width, "height": link.height, "title": link.title])
                    } catch { return .failure(error as? ComputerTrouble ?? ComputerTrouble("It could not be written on the Mac")) }
                })
            }
        }
    }

    func get(_ id: String, _ path: String, done: @escaping Done<[String: Any]>) {
        let done = onMain(done)
        switch live(id) {
        case .failure(let t): done(.failure(t))
        case .success(let (one, _, engine)):
            guard !path.isEmpty, !path.contains("\0"), path.count < 1_000 else { done(.failure(ComputerTrouble("Which file?"))); return }
            let to = ComputerCopy.landing(path, in: place(id)), name = one.name
            background {
                do {
                    let f = try ComputerCopy.create(to)
                    let r = engine.exec(name, ["computer-desk", "give", path], feed: .nothing, into: f, limit: 200 << 20, timeout: 300)
                    try? f.close()
                    guard r.ok, !r.cut else {
                        try? FileManager.default.removeItem(at: to)
                        throw ComputerTrouble(r.cut ? "That file is larger than 200 MB" : "It did not come out: " + PhoneSnapshot.cut(r.complaint, 120))
                    }
                    let size = (try? FileManager.default.attributesOfItem(atPath: to.path)[.size] as? Int) ?? 0
                    DispatchQueue.main.async { [weak self, weak one] in if let self, let one { self.handedOut(one, to, bytes: size) } }
                    done(.success(["path": to.path, "bytes": size]))
                } catch { done(.failure(error as? ComputerTrouble ?? ComputerTrouble("It could not be written on the Mac"))) }
            }
        }
    }

    func put(_ id: String, _ path: String, cwd: String, into dest: String?, done: @escaping Done<[String: Any]>) {
        let done = onMain(noting(id, .put, "Put in " + PhoneSnapshot.cut((path as NSString).lastPathComponent, 60), .agent, done))
        switch live(id) {
        case .failure(let t): done(.failure(t))
        case .success(let (one, _, engine)):
            let name = one.name, folder = dest.map { $0.hasPrefix("/") ? $0 : ComputerCopy.inside + "/" + $0 } ?? ComputerCopy.inside
            background {
                do {
                    let top = try? ComputerCopy.plan(cwd)?.top
                    let what = try ComputerCopy.offered(path, cwd: cwd, top: top)
                    guard !what.files.isEmpty else { throw ComputerTrouble("There is nothing in it to copy") }
                    _ = engine.exec(name, ["mkdir", "-p", folder], feed: .nothing, into: nil, limit: 4096, timeout: 20)
                    let r = engine.exec(name, ComputerCopy.unpack(at: folder), feed: ComputerCopy.feed(what.files, from: what.folder),
                                        into: nil, limit: 4096, timeout: 300)
                    guard r.ok else { throw ComputerTrouble("It did not go in: " + PhoneSnapshot.cut(r.complaint, 120)) }
                    done(.success(["path": folder + "/" + (path as NSString).lastPathComponent, "files": what.files.count]))
                } catch { done(.failure(error as? ComputerTrouble ?? ComputerTrouble("It did not go in"))) }
            }
        }
    }

    /// A command inside, in the project. A shell reads it there, never one on this Mac.
    func run(_ id: String, _ argv: [String], seconds: Int, done: @escaping Done<[String: Any]>) {
        let done = onMain(noting(id, .run, "Ran a command", .agent, done))
        switch live(id) {
        case .failure(let t): done(.failure(t))
        case .success(let (one, _, engine)):
            guard !argv.isEmpty else { done(.failure(ComputerTrouble("Which command?"))); return }
            let name = one.name, s = max(1, min(900, seconds))
            let command = argv.count == 1 ? ["bash", "-lc", argv[0]] : argv
            background { [weak self, weak one] in
                let keep = DispatchSource.makeTimerSource(queue: .main)
                keep.schedule(deadline: .now() + 60, repeating: 60)
                keep.setEventHandler { if let self, let one { self.use(one) } }
                keep.resume()
                // Ended inside too: the engine's command going away would not do that.
                let r = engine.exec(name, ["timeout", "--kill-after=3", "\(s)"] + command, feed: .nothing, into: nil,
                                    limit: 256 * 1024, timeout: TimeInterval(s) + 15)
                keep.cancel()
                done(.success(["exit": Int(r.status), "out": r.outText, "err": String(r.err.suffix(32 * 1024)), "cut": r.cut,
                               "timedOut": r.timedOut || r.status == 124]))
            }
        }
    }

    private func background(_ body: @escaping () -> Void) { DispatchQueue.global(qos: .userInitiated).async(execute: body) }
}
