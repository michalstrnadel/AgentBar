import AppKit

/// Takes what `agentbar show` left in `shows/in/`, one at a time, and answers it there, so
/// the agent hears in its own terminal what became of it. It shows nothing on this Mac:
/// the picture is kept (`ShowStore`), the phone lists it, and the session's row offers it.
///
/// In the folder: `<id>.json` asks, `<id>.img` is a picture's bytes, `<id>.now` is a
/// request taken, `<id>.out` the answer. Main queue only.
final class ShowInbox {
    static let shared = ShowInbox()
    /// More than this in a minute is a loop, not something to show.
    static let perMinute = 20
    static let waiting = 8

    let dir: URL
    let store: ShowStore
    var sessions: () -> [Session] = { AgentActions.currentSessions() }
    /// Which session serves which port right now, read fresh: an agent starts its server
    /// and shows it in the same breath, before `AgentPortsCache` has looked.
    var ports: (_ sessions: [Session], _ done: @escaping ([String: [Int]]) -> Void) -> Void = ShowInbox.scan
    var parents: () -> [Int32: Int32] = ListeningSockets.parentTable

    /// How long a page may take to load; drawing it has 20 seconds more.
    var patience: TimeInterval = 15

    private var watch: FolderWatch?
    private var prunedMarks = Date.distantPast
    private var queue: [ShowRequest] = []
    private var busy = false
    private var page: ShowPage?
    private var taken: [Date] = []

    init(store: ShowStore = .shared) { self.store = store; dir = store.dir.appendingPathComponent("in", isDirectory: true) }

    func start() {
        store.load()
        guard OwnFile.folder(dir) else { return }
        // What an earlier run left behind; whoever asked has long gone.
        sweepLeftovers(olderThan: ShowRequest.maxAge)
        watch = FolderWatch(dir, make: { OwnFile.folder($0) }) { [weak self] in self?.sweep() }
        sweep()
    }

    func stop() { watch = nil }

    private func url(_ id: String, _ ext: String) -> URL { dir.appendingPathComponent(id + "." + ext) }

    func sweep(now: Date = Date()) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { OwnFile.folder(dir); return }
        for n in names.sorted() where n.hasSuffix(".json") {
            let id = String(n.dropLast(5))
            guard ShowRequest.validID(id) else { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)); continue }
            // Taken by name first: the CLI sees at once that somebody is here.
            guard rename(url(id, "json").path, url(id, "now").path) == 0 else { continue }
            taken = taken.filter { now.timeIntervalSince($0) < 60 }
            guard let d = OwnFile.read(url(id, "now"), limit: 16_384) else { answer(id, false, "The request could not be read"); continue }
            guard queue.count < Self.waiting, taken.count < Self.perMinute else { answer(id, false, "Too many pictures at once. Wait a minute"); continue }
            taken.append(now)
            switch ShowRequest.parse(d, id: id, now: now) {
            case .failure(let r): answer(id, false, r.text)
            case .success(let r): queue.append(r)
            }
        }
        // Marks have no list of their own to look after them, and stay a week at most.
        if store === ShowStore.shared, now.timeIntervalSince(prunedMarks) > 3600 {
            prunedMarks = now
            DispatchQueue.global(qos: .utility).async { ShowMarks.prune(ShowMarks.folder, now: now) }
        }
        if names.contains(where: { !$0.hasSuffix(".json") }) { sweepLeftovers(olderThan: 600) }
        next()
    }

    private func sweepLeftovers(olderThan age: TimeInterval) {
        for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            var s = stat()
            let u = dir.appendingPathComponent(n)
            guard lstat(u.path, &s) == 0, Date().timeIntervalSince1970 - Double(s.st_mtimespec.tv_sec) >= age else { continue }
            try? FileManager.default.removeItem(at: u)
        }
    }

    private func answer(_ id: String, _ ok: Bool, _ text: String, _ more: [String: Any] = [:]) {
        var o: [String: Any] = ["ok": ok, "text": text]
        o.merge(more) { a, _ in a }
        try? FileManager.default.removeItem(at: url(id, "img"))
        if let d = try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys) { OwnFile.write(d, to: url(id, "out")) }
        try? FileManager.default.removeItem(at: url(id, "now"))
    }

    private func next() {
        guard !busy, !queue.isEmpty else { return }
        let r = queue.removeFirst()
        // Whoever asked has stopped waiting and taken it back.
        guard FileManager.default.fileExists(atPath: url(r.id, "now").path) else { next(); return }
        busy = true
        let table = parents()
        let who = ShowRequest.owner(r, sessions: sessions(), parent: { table[$0] })
        switch r.what {
        case .picture:
            let file = url(r.id, "img")
            DispatchQueue.global(qos: .userInitiated).async {
                let made = OwnFile.read(file, limit: ShowPicture.fileLimit).map(ShowPicture.make)
                    ?? .failure(.init("The picture could not be read"))
                DispatchQueue.main.async { self.keep(made, r, who, title: r.title.isEmpty ? "Picture" : r.title, port: nil) }
            }
        case .page(let port, let path, let w, let h, let full):
            ports(sessions()) { [weak self] match in
                guard let self else { return }
                guard match.values.contains(where: { $0.contains(port) }) else {
                    self.finish(r, false, "No agent on this Mac serves localhost:\(port)"); return
                }
                let p = ShowPage(port: port, path: path, width: w, height: h, full: full)
                p.loadLimit = self.patience; p.limit = self.patience + 20
                self.page = p
                p.take { [weak self] shot in
                    guard let self else { return }
                    self.page = nil
                    switch shot {
                    case .failure(let e): self.finish(r, false, e.text)
                    case .success(let s):
                        let own = ShowRequest.text(s.title, ShowRequest.titleLimit)
                        let title = !r.title.isEmpty ? r.title : own.isEmpty ? "localhost:\(port)" : own
                        DispatchQueue.global(qos: .userInitiated).async {
                            let made = ShowPicture.make(from: s.image)
                            DispatchQueue.main.async {
                                self.keep(made, r, who, title: title, port: port,
                                          tail: s.cut ? " The page is longer than \(ShowPage.tallest) points and was cut there." : "")
                            }
                        }
                    }
                }
            }
        }
    }

    private func keep(_ made: Result<ShowPicture.Made, ShowRequest.Refusal>, _ r: ShowRequest, _ who: Session?,
                      title: String, port: Int?, tail: String = "") {
        guard case .success(let m) = made else {
            if case .failure(let e) = made { finish(r, false, e.text) }
            return
        }
        let project = who.map { $0.project.isEmpty ? ($0.cwd as NSString).lastPathComponent : $0.project } ?? (r.cwd as NSString).lastPathComponent
        let show = LinkShow(id: ShowStore.newID(), ts: Date().timeIntervalSince1970, title: title, note: r.note, agent: who?.agentID,
                            session: who?.id, project: project.isEmpty ? nil : PhoneSnapshot.cut(PhoneSnapshot.plain(project), 80),
                            width: m.width, height: m.height, port: port)
        store.add(show, m) { [weak self] ok in
            let hub = PhoneHub.shared
            let reach = !PhoneHub.Prefs.enabled || hub.pairings.all.isEmpty ? "No iPhone is paired, so it waits in AgentBar on the Mac."
                : hub.connected.isEmpty ? "The iPhone gets it when it next connects." : "It is on the iPhone."
            self?.finish(r, ok, ok ? "Shown (\(m.width) x \(m.height)). \(reach)\(tail)" : "The picture could not be kept",
                         ok ? ["id": show.id, "width": m.width, "height": m.height] : [:])
        }
    }

    private func finish(_ r: ShowRequest, _ ok: Bool, _ text: String, _ more: [String: Any] = [:]) {
        answer(r.id, ok, text, more)
        busy = false
        next()
    }

    static func scan(_ sessions: [Session], _ done: @escaping ([String: [Int]]) -> Void) {
        let owners = sessions.compactMap(AgentPorts.Owner.init), me = getpid()
        DispatchQueue.global(qos: .userInitiated).async {
            let parents = ListeningSockets.parentTable()
            let match = AgentPorts.match(listeners: ListeningSockets.scan(), owners: owners, parent: { parents[$0] }, exclude: [me])
            DispatchQueue.main.async { done(match) }
        }
    }
}
