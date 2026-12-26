import Foundation

/// Runs an engine's command line for one-use computers: arguments as a list, never a
/// shell, an environment of our own making, a deadline, and a ceiling on what it may
/// say. Blocking, so never on the main queue.
enum ComputerShell {
    enum Feed {
        case nothing, data(Data)
        /// Another program's output, straight into this one: the project's copy as a tar.
        case program(String, [String], list: Data)
    }

    struct Result {
        var status: Int32
        var out = Data()
        var err = ""
        /// More came than was kept.
        var cut = false
        var timedOut = false
        var ok: Bool { status == 0 && !timedOut }
        /// The last line it complained with, for a person.
        var complaint: String {
            err.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? ""
        }
    }

    /// Nothing of the person's environment goes to an engine, which would hand some of
    /// it on (proxies with a password in them, a DOCKER_HOST that is another machine).
    static func environment(_ more: [String: String] = [:]) -> [String: String] {
        var e = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "COPYFILE_DISABLE": "1"]
        if let t = ProcessInfo.processInfo.environment["TMPDIR"] { e["TMPDIR"] = t }
        return e.merging(more) { $1 }
    }

    /// `into`: standard output goes to this open file instead of memory.
    /// `line`: each line of its complaints as it comes (a build reports there).
    /// `stop`: asked twice a second; true ends it.
    static func run(_ tool: String, _ args: [String], environment: [String: String], feed: Feed = .nothing,
                    into file: FileHandle? = nil, limit: Int = 1 << 20, timeout: TimeInterval = 30,
                    line: ((String) -> Void)? = nil, stop: () -> Bool = { false }) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        var feeder: Process?, feedPipe: Pipe?
        let listPipe = Pipe()
        switch feed {
        case .nothing: p.standardInput = FileHandle.nullDevice
        case .data: feedPipe = Pipe(); p.standardInput = feedPipe
        case .program(let t, let a, _):
            feedPipe = Pipe()
            p.standardInput = feedPipe
            let f = Process()
            f.executableURL = URL(fileURLWithPath: t)
            f.arguments = a
            f.environment = environment
            f.standardInput = listPipe
            f.standardOutput = feedPipe
            f.standardError = FileHandle.nullDevice
            feeder = f
        }
        let end = ProcessEnd(p), fed = feeder.map(ProcessEnd.init)
        do { try p.run() } catch { return Result(status: -1, err: error.localizedDescription) }
        switch feed {
        case .nothing: break
        case .data(let d): thread { write(d, to: feedPipe!.fileHandleForWriting) }
        case .program(_, _, let list):
            do { try feeder?.run() } catch { feeder = nil; p.terminate() }
            try? feedPipe?.fileHandleForWriting.close()   // the feeder holds its own end
            try? listPipe.fileHandleForReading.close()
            thread { write(list, to: listPipe.fileHandleForWriting) }
        }

        let lock = NSLock()
        var r = Result(status: 0), size = 0, tail = Data()
        let done = DispatchGroup()
        done.enter()
        thread {
            drain(out.fileHandleForReading) { d in
                lock.lock(); defer { lock.unlock() }
                let room = max(0, limit - size)
                if d.count > room { r.cut = true }
                size += min(room, d.count)
                guard room > 0 else { return }
                if let file { file.write(d.prefix(room)) } else { r.out.append(d.prefix(room)) }
            }
            done.leave()
        }
        done.enter()
        thread {
            var rest = Data()
            drain(err.fileHandleForReading) { d in
                lock.lock()
                tail.append(d)
                if tail.count > 64 * 1024 { tail = Data(tail.suffix(32 * 1024)) }
                lock.unlock()
                guard let line else { return }
                rest.append(d)
                while let i = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    line(String(decoding: rest[rest.startIndex..<i], as: UTF8.self))
                    rest = Data(rest[(i + 1)...])
                }
            }
            done.leave()
        }
        let latest = Date().addingTimeInterval(timeout)
        while done.wait(timeout: .now() + 0.5) == .timedOut {
            guard Date() > latest || stop() else { continue }
            p.terminate(); feeder?.terminate()
            if done.wait(timeout: .now() + 3) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            _ = done.wait(timeout: .now() + 2)
            lock.lock(); defer { lock.unlock() }
            r.timedOut = true
            r.err = String(decoding: tail, as: UTF8.self)
            return r
        }
        end.wait()
        if feeder != nil { fed?.wait() }
        r.status = p.terminationStatus
        if r.status == 0, let f = feeder, f.terminationStatus != 0 { r.status = f.terminationStatus }
        r.err = String(decoding: tail, as: UTF8.self)
        return r
    }

    /// A thread of its own: a reader that waits for a free queue worker can wait
    /// forever (`WorkDiff.run` tells the story).
    static func thread(_ body: @escaping () -> Void) {
        let t = Thread(block: body)
        t.qualityOfService = .userInitiated
        t.start()
    }

    static func drain(_ h: FileHandle, _ each: (Data) -> Void) {
        let fd = h.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            each(Data(buffer[0..<n]))
        }
        withExtendedLifetime(h) {}
    }

    /// All of it, then the end of the file. A reader that went away is an answer, not a
    /// signal that ends AgentBar.
    static func write(_ d: Data, to h: FileHandle) {
        _ = put(d, h.fileDescriptor)
        try? h.close()
    }

    @discardableResult
    static func put(_ d: Data, _ fd: Int32) -> Bool {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        return d.withUnsafeBytes { raw in
            var at = 0
            while at < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + at, raw.count - at)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                at += n
            }
            return true
        }
    }
}
