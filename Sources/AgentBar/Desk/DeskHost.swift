import Foundation

/// The process that holds one desk: a pseudo-terminal with an agent in it, the screen it
/// draws, and a socket for the app and for `agentbar desk attach`. It is started in a
/// session of its own, so quitting, updating or crashing AgentBar leaves it be, and it
/// ends when its agent does.
///
/// It types only what the socket brings, and only into the terminal it opened itself.
/// What is on the screen stays in its memory: it writes down that the agent ended and
/// with what code, and nothing else (`DeskRecord`).
final class DeskHost {
    private final class Client {
        let pipe: DeskPipe
        /// Bytes as they come, for a real terminal; otherwise pictures and words.
        var isTerminal = false
        var greeted = false
        var wantsScreen = false
        var terminal: String?
        init(_ p: DeskPipe) { pipe = p }
    }

    private let folder: DeskFolder
    private var record: DeskRecord
    private let home: (cols: Int, rows: Int)
    private let master: Int32
    private let tty: Int32?
    private let listener: Int32
    private let queue = DispatchQueue(label: "agentbar.desk")
    private let screen: TerminalEmulator
    private var clients: [Client] = []
    private var sources: [DispatchSourceProtocol] = []
    private var toChild = Data()
    private var writing = false
    private var jobs: [Job] = []
    private var typing = false
    private struct Job { var id: Int; var text: String; var key: LinkKey?; var sure: Bool; var until: Double; var to: Client }
    /// How often everything still to be typed was called off.
    private var hushes = 0

    private var status = DeskStatus()
    private var statusDue = false
    private var screenDue = false
    private var lastScreen: LinkScreen?
    private var restUntil = Date.distantPast
    private var ending: [DeskProcess.Row]?
    private var finished = false

    static let clientLimit = 12

    // MARK: - Starting

    /// `agentbar-desk host`: never returns when it worked.
    static func run(folder: DeskFolder) -> Int32 {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let spec = LinkProtocol.decode(DeskSpec.self, input), DeskFolder.safe(spec.record.id), !spec.argv.isEmpty else { return say("not a desk") }
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        guard let listener = DeskSocket.listen(folder.socket(spec.record.id)) else { return say("its socket could not be opened") }
        guard let host = DeskHost(spec, folder: folder, listener: listener) else {
            unlink(folder.socket(spec.record.id))
            return say("no terminal could be opened for it")
        }
        guard folder.save(host.record) else { host.hangUp(); unlink(folder.socket(spec.record.id)); return say("its record could not be written") }
        host.queue.async { host.start() }
        _ = say("ok")
        // Whoever started it reads to the end of this; from here on it has no voice.
        let null = open("/dev/null", O_RDWR)
        dup2(null, 0); dup2(null, 1); close(null)
        return withExtendedLifetime(host) { dispatchMain() }
    }

    private static func say(_ s: String) -> Int32 {
        FileHandle.standardOutput.write(Data(s.utf8))
        return s == "ok" ? 0 : 1
    }

    private init?(_ spec: DeskSpec, folder: DeskFolder, listener: Int32) {
        self.folder = folder
        self.listener = listener
        screen = TerminalEmulator(cols: spec.cols, rows: spec.rows)
        home = (screen.cols, screen.rows)
        let argv = DeskProcess.shell(argv: spec.argv, cwd: spec.record.cwd)
        guard let child = DeskProcess.onTerminal(argv, cwd: spec.record.cwd, env: DeskProcess.environment(),
                                                 cols: screen.cols, rows: screen.rows) else { return nil }
        master = child.master
        record = spec.record
        record.host = getpid()
        record.pid = child.pid
        let row = DeskProcess.row(of: child.pid)
        record.pidStart = row?.start ?? 0
        var st = stat()
        tty = ptsname(master).flatMap { stat($0, &st) == 0 ? st.st_rdev : nil }
    }

    private func start() {
        let read = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        read.setEventHandler { [weak self] in self?.output() }
        let gone = DispatchSource.makeProcessSource(identifier: record.pid, eventMask: .exit, queue: queue)
        gone.setEventHandler { [weak self] in self?.childEnded() }
        let door = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        door.setEventHandler { [weak self] in self?.knock() }
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        term.setEventHandler { [weak self] in self?.end() }
        // Without its socket nobody can reach it or end it, so it does not stay.
        let check = DispatchSource.makeTimerSource(queue: queue)
        check.schedule(deadline: .now() + 20, repeating: 20, leeway: .seconds(5))
        check.setEventHandler { [weak self] in
            guard let self, access(self.folder.socket(self.record.id), F_OK) != 0 else { return }
            self.end()
        }
        sources = [read, gone, door, term, check]
        sources.forEach { $0.resume() }
    }

    // MARK: - The agent's side

    private func output() {
        // A few reads at a time, so that a flood of output does not keep a key waiting.
        for _ in 0..<4 {
            guard let d = DeskIO.read(master) else {
                // The last program let go of the terminal; its exit is on its way.
                sources.first?.cancel()
                return
            }
            guard !d.isEmpty else { break }
            take(d)
        }
        screenChanged()
    }

    private func take(_ d: Data) {
        screen.feed(d)
        let answers = screen.takeReplies()
        let terminals = clients.filter(\.isTerminal)
        // A real terminal answers for itself, and two answers would read as typing.
        if terminals.isEmpty { write(answers) }
        for t in terminals { t.pipe.send(DeskFrame.bytes(d).data) }
    }

    private func write<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        guard toChild.count < 1_048_576 else { return }
        toChild.append(contentsOf: bytes)
        if !writing { pour() }
    }

    private func pour() {
        writing = false
        guard DeskIO.write(master, &toChild) else { toChild = Data(); return }
        guard !toChild.isEmpty else { return }
        writing = true
        queue.asyncAfter(deadline: .now() + 0.01) { [weak self] in self?.pour() }
    }

    private func resize(_ cols: Int, _ rows: Int) {
        screen.resize(cols: cols, rows: rows)
        var size = winsize(ws_row: UInt16(screen.rows), ws_col: UInt16(screen.cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, UInt(TIOCSWINSZ), &size)
        screenChanged()
    }

    // MARK: - The others

    private func knock() {
        guard let fd = DeskSocket.accept(listener) else { return }
        guard clients.count < Self.clientLimit else { close(fd); return }
        let c = Client(DeskPipe(fd: fd, queue: queue))
        clients.append(c)
        c.pipe.onFrame = { [weak self, weak c] f in if let c { self?.heard(f, from: c) } }
        c.pipe.onClose = { [weak self, weak c] in
            guard let self else { return }
            self.clients.removeAll { $0 === c }
            self.shownChanged()
        }
        c.pipe.start()
    }

    private func heard(_ f: DeskFrame, from c: Client) {
        switch f {
        case .bytes(let d): if c.isTerminal { write(d) }
        case .json(let d):
            guard let ask = LinkProtocol.decode(DeskAsk.self, d) else { return }
            if case .hello = ask {} else if !c.greeted { return }
            switch ask {
            case .hello(let cols, let rows, let terminal):
                guard !c.greeted else { return }
                c.greeted = true
                if let cols, let rows {
                    c.terminal = terminal
                    resize(cols, rows)
                    c.pipe.send(DeskFrame.bytes(screen.redraw()).data)
                    c.isTerminal = true
                    shownChanged()
                } else {
                    c.pipe.send(DeskFrame.tell(.status(status)))
                }
            case .screens(let on):
                c.wantsScreen = on
                if on { c.pipe.send(DeskFrame.tell(.screen(screen.screen(desk: record.id)))) }
            case .hush:
                hushes += 1
                jobs.forEach { $0.to.pipe.send(DeskFrame.tell(.typed(id: $0.id, ok: false))) }
                jobs = []
            case .type(let id, let text, let key, let sure, let until):
                guard jobs.count < 32 else { c.pipe.send(DeskFrame.tell(.typed(id: id, ok: false))); return }
                jobs.append(Job(id: id, text: text, key: key, sure: sure, until: until ?? .infinity, to: c))
                nextJob()
            case .resize(let cols, let rows): if c.isTerminal { resize(cols, rows) }
            case .end: end()
            }
        }
    }

    /// A terminal window came or went: the last one still there sets the size, and with
    /// none it is a phone's again.
    private func shownChanged() {
        let t = clients.last(where: \.isTerminal), was = status
        status.shownBy = t.map { DeskSocket.peer($0.pipe.fd) }
        status.shownIn = t?.terminal
        if t == nil { resize(home.cols, home.rows) }
        if status != was { tellStatus() }
    }

    // MARK: - Typing

    /// One at a time: the text, a moment for the program to take it in, then the key.
    /// Codex reads a Return right behind fast text as part of the text.
    private func nextJob() {
        guard !typing, !jobs.isEmpty else { return }
        typing = true
        let job = jobs.removeFirst()
        func done(_ ok: Bool) {
            job.to.pipe.send(DeskFrame.tell(.typed(id: job.id, ok: ok)))
            typing = false
            nextJob()
        }
        guard Date().timeIntervalSince1970 < job.until else { done(false); return }
        let calm = hushes
        func press() {
            guard hushes == calm else { done(false); return }
            if let k = job.key { write(DeskKeys.bytes(k, application: screen.applicationCursor)) }
            done(true)
        }
        guard !job.text.isEmpty else { press(); return }
        let before = DeskKeys.seen(job.text, on: words)
        write(DeskKeys.bytes(job.text, paste: screen.bracketedPaste && (job.sure || job.text.contains("\n"))))
        guard job.key != nil else { done(true); return }
        guard job.sure else { queue.asyncAfter(deadline: .now() + 0.25) { press() }; return }
        // A prompt's Return waits until the prompt can be seen: with a question in front
        // instead of a composer, it would answer the question.
        let until = Date().addingTimeInterval(3)
        func look() {
            if DeskKeys.seen(job.text, on: words) > before { queue.asyncAfter(deadline: .now() + 0.15) { press() }; return }
            guard Date() < until, hushes == calm else { done(false); return }
            queue.asyncAfter(deadline: .now() + 0.1) { look() }
        }
        queue.asyncAfter(deadline: .now() + 0.15) { look() }
    }

    private var words: String { screen.grid.lines.map(\.text).joined(separator: "\n") }

    // MARK: - Telling

    /// At most ten pictures a second, fewer when they are heavy, and none while the
    /// program says it is still drawing or while the last one has not been taken.
    private func screenChanged() {
        tellStatusSoon()
        guard !screenDue, clients.contains(where: \.wantsScreen) else { return }
        screenDue = true
        queue.asyncAfter(deadline: .now() + max(0.1, restUntil.timeIntervalSinceNow)) { [weak self] in self?.tellScreen() }
    }

    private func tellScreen() {
        screenDue = false
        if let since = screen.syncSince, Date().timeIntervalSince(since) < 1 { screenChanged(); return }
        let takers = clients.filter(\.wantsScreen)
        guard !takers.isEmpty else { lastScreen = nil; return }
        guard !takers.contains(where: { $0.pipe.backlog > 0 }) else { screenChanged(); return }
        let now = screen.screen(desk: record.id)
        guard now != lastScreen else { return }
        lastScreen = now
        let frame = DeskFrame.tell(.screen(now))
        restUntil = Date().addingTimeInterval(Double(frame.count) / 250_000)
        takers.forEach { $0.pipe.send(frame) }
    }

    /// Every two seconds at most, and not for a clock or a spinner ticking on.
    private func tellStatusSoon() {
        guard !statusDue else { return }
        statusDue = true
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.statusDue = false
            let line = self.screen.glimpse
            guard line.filter(\.isLetter) != self.status.glimpse.filter(\.isLetter) else { return }
            self.status.glimpse = line
            self.tellStatus()
        }
    }

    private func tellStatus() {
        for c in clients where c.greeted && !c.isTerminal { c.pipe.send(DeskFrame.tell(.status(status))) }
    }

    // MARK: - Ending

    /// Closed like a terminal window: a hang-up first, for whoever wants to save, then
    /// less politely. Everything the agent started goes too, and only what it started.
    private func end() {
        guard ending == nil, !finished else { return }
        let all = DeskProcess.family(of: record.pid, tty: tty, in: DeskProcess.table())
        ending = all
        DeskProcess.signal(all, SIGHUP)
        // Frozen by Stop all, it could not hear any of this.
        DeskProcess.signal(all, SIGCONT)
        for (after, sig) in [(3.0, SIGTERM), (5.0, SIGKILL)] {
            queue.asyncAfter(deadline: .now() + after) { [weak self] in
                guard let self, !self.finished else { return }
                let now = DeskProcess.family(of: self.record.pid, tty: self.tty, in: DeskProcess.table())
                self.ending = (self.ending ?? []) + now.filter { r in !(self.ending ?? []).contains { $0.pid == r.pid } }
                DeskProcess.signal(self.ending ?? [], sig)
            }
        }
    }

    private func hangUp() { kill(record.pid, SIGKILL) }

    private func childEnded() {
        guard !finished else { return }
        var s: Int32 = 0
        guard waitpid(record.pid, &s, WNOHANG) == record.pid else {
            queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.childEnded() }
            return
        }
        finished = true
        record.exited = Int(s & 0x7F == 0 ? s >> 8 & 0xFF : 128 + s & 0x7F)
        // Its last words may still be in the terminal.
        var left = 256
        while left > 0, let d = DeskIO.read(master), !d.isEmpty { take(d); left -= 1 }
        record.endedAt = Date().timeIntervalSince1970
        folder.save(record)
        let last = DeskFrame.tell(.screen(screen.screen(desk: record.id)))
        let word = DeskFrame.tell(.ended(code: record.exited ?? 0))
        for c in clients where c.greeted {
            if !c.isTerminal { c.pipe.send(last) }
            c.pipe.send(word)
        }
        unlink(folder.socket(record.id))
        // Whatever of the family outlived the agent, when this was asked to end; and a
        // moment for the last picture to be taken.
        if let ending { DeskProcess.signal(ending, SIGTERM) }
        queue.asyncAfter(deadline: .now() + (ending == nil ? 0.3 : 1.5)) { [self] in
            if let ending { DeskProcess.signal(ending, SIGKILL) }
            exit(0)
        }
    }
}
