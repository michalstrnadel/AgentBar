import Foundation

/// What the app's binary does under its other name, `agentbar-desk` (`DeskFolder.tool`):
/// hold a desk, show one in this terminal, or end one. `agentbar desk` runs the last two.
enum DeskTool {
    /// The exit code, or nil when this is the app.
    static func run(_ args: [String]) -> Int32? {
        guard let me = args.first, (me as NSString).lastPathComponent == DeskFolder.tool else { return nil }
        // It sits in the folder it works on, so that one line says which that is.
        let folder = me.contains("/") ? DeskFolder(url: URL(fileURLWithPath: me).deletingLastPathComponent()) : .standard
        switch (args.dropFirst().first, args.dropFirst(2).first) {
        case ("host", nil): return DeskHost.run(folder: folder)
        case ("attach", let id?): return DeskAttach(folder: folder, id: id).run()
        case ("end", let id?): return end(id, in: folder)
        default:
            complain("usage: \(DeskFolder.tool) attach <id> | end <id>")
            return 2
        }
    }

    static func complain(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

    private static func end(_ id: String, in folder: DeskFolder) -> Int32 {
        guard DeskFolder.safe(id), let fd = DeskSocket.connect(folder.socket(id)) else {
            complain("agentbar desk: no desk \(id) is running"); return 1
        }
        let queue = DispatchQueue(label: "agentbar.desk.end"), over = DispatchSemaphore(value: 0)
        let pipe = DeskPipe(fd: fd, queue: queue)
        queue.sync {
            pipe.onClose = { over.signal() }
            pipe.start()
            pipe.send(DeskFrame.ask(.hello(cols: nil, rows: nil, terminal: nil)))
            pipe.send(DeskFrame.ask(.end))
        }
        guard over.wait(timeout: .now() + 12) == .success else { complain("agentbar desk: \(id) has not ended yet"); return 1 }
        return 0
    }
}

/// `agentbar desk attach <id>`: a desk in this terminal, as if it had been started here.
/// Ctrl-] or closing the window leaves it running.
final class DeskAttach {
    private let folder: DeskFolder
    private let id: String
    private let queue = DispatchQueue(label: "agentbar.desk.attach")
    private var before = termios()
    private var pipe: DeskPipe?
    private var sources: [DispatchSourceProtocol] = []

    init(folder: DeskFolder, id: String) { self.folder = folder; self.id = id }

    func run() -> Int32 {
        guard isatty(0) == 1, isatty(1) == 1 else { DeskTool.complain("agentbar desk attach needs a terminal"); return 2 }
        guard DeskFolder.safe(id), let fd = DeskSocket.connect(folder.socket(id)) else {
            let ended = folder.load(id)?.exited
            DeskTool.complain(ended.map { "This session ended with code \($0)." } ?? "No desk \(id) is running.")
            return 1
        }
        let name = folder.load(id).map { "\($0.agentName) in \($0.project)" } ?? id
        guard tcgetattr(0, &before) == 0 else { return 1 }
        var raw = before
        cfmakeraw(&raw)
        tcsetattr(0, TCSANOW, &raw)
        Self.show("\(name) runs in the background. Ctrl-] leaves it running.\r\n")
        let pipe = DeskPipe(fd: fd, queue: queue)
        self.pipe = pipe
        pipe.onFrame = { [weak self] f in
            switch f {
            case .bytes(let d): Self.show(d)
            case .json(let d):
                guard let t = LinkProtocol.decode(DeskTell.self, d), case .ended(let code) = t else { return }
                self?.leave("\(name) ended\(code == 0 ? "" : " with code \(code)").", code: Int32(code))
            }
        }
        pipe.onClose = { [weak self] in self?.leave("\(name) is not reachable any more.", code: 1) }
        queue.sync {
            pipe.start()
            let s = Self.size()
            pipe.send(DeskFrame.ask(.hello(cols: s.cols, rows: s.rows, terminal: ProcessInfo.processInfo.environment["TERM_PROGRAM"])))
        }
        signal(SIGWINCH, SIG_IGN)
        let resized = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: queue)
        resized.setEventHandler { [weak self] in
            let s = Self.size()
            self?.pipe?.send(DeskFrame.ask(.resize(cols: s.cols, rows: s.rows)))
        }
        let keys = DispatchSource.makeReadSource(fileDescriptor: 0, queue: queue)
        keys.setEventHandler { [weak self] in self?.typed() }
        for s in [SIGTERM, SIGHUP] {
            signal(s, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: s, queue: queue)
            source.setEventHandler { [weak self] in self?.leave(nil, code: 0) }
            source.resume()
            sources.append(source)
        }
        resized.resume(); keys.resume()
        sources += [resized, keys]
        return withExtendedLifetime(self) { dispatchMain() }
    }

    private func typed() {
        // Not made non-blocking: this terminal's settings are the shell's too.
        var buffer = [UInt8](repeating: 0, count: 4_096)
        let n = read(0, &buffer, buffer.count)
        guard n > 0 else { leave(nil, code: 0); return }
        let bytes = Data(buffer[0..<n])
        guard let at = Self.detach(in: bytes) else { pipe?.send(DeskFrame.bytes(bytes).data); return }
        if at > 0 { pipe?.send(DeskFrame.bytes(bytes.prefix(at)).data) }
        leave("It keeps running. Back to it: agentbar desk attach \(id)", code: 0)
    }

    /// Where Ctrl-] is in what was typed: as a byte, or spelled out where the program
    /// asked the terminal for its newer keyboard protocol.
    static func detach(in d: Data) -> Int? {
        if let i = d.firstIndex(of: 0x1D) { return i - d.startIndex }
        for spelled in ["\u{1B}[93;5u", "\u{1B}[93;5:1u"] {
            if let r = d.range(of: Data(spelled.utf8)) { return r.lowerBound - d.startIndex }
        }
        return nil
    }

    private func leave(_ word: String?, code: Int32) {
        pipe?.onClose = nil
        Self.show(TerminalEmulator.restore + (word.map { $0 + "\r\n" } ?? ""))
        tcsetattr(0, TCSAFLUSH, &before)
        exit(code)
    }

    private static func size() -> (cols: Int, rows: Int) {
        var w = winsize()
        guard ioctl(1, UInt(TIOCGWINSZ), &w) == 0, w.ws_col > 0, w.ws_row > 0 else { return (80, 24) }
        return (Int(w.ws_col), Int(w.ws_row))
    }

    private static func show(_ s: String) { show(Data(s.utf8)) }
    private static func show(_ d: Data) {
        var left = d
        while !left.isEmpty {
            let n = left.withUnsafeBytes { Darwin.write(1, $0.baseAddress, $0.count) }
            if n > 0 { left = Data(left.dropFirst(n)) } else if errno == EAGAIN { usleep(5_000) } else if errno != EINTR { return }
        }
    }
}
