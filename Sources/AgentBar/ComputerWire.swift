import Foundation

/// What the program inside a computer (`Scripts/computer/computer-desk`) answered.
struct ComputerReply { var json: [String: Any] = [:]; var picture: Data? }

/// The one way into a running computer: its own program's standard input and output.
/// Callbacks come on a thread of the line's own.
protocol ComputerLine: AnyObject {
    var onEvent: (([String: Any]) -> Void)? { get set }
    /// Bytes of a connection to one of the Mac's pages (`ComputerTunnel`).
    var onBytes: ((UInt32, Data) -> Void)? { get set }
    var onEnd: (() -> Void)? { get set }
    /// What the engine said when it did not work.
    var complaint: String { get }
    /// Whether its program is up; waits for it.
    func here(within: TimeInterval) -> Bool
    func ask(_ what: String, _ with: [String: Any], wait: TimeInterval, done: @escaping (Result<ComputerReply, ComputerTrouble>) -> Void)
    func tell(_ what: String, _ with: [String: Any])
    func pass(_ stream: UInt32, _ bytes: Data)
    /// Ends it. The program inside sees the end of its input and takes the computer with
    /// it, which also happens when AgentBar dies without a word.
    func close()
}

extension ComputerLine {
    /// For the queue that prepares one, never the main one.
    func askNow(_ what: String, _ with: [String: Any] = [:], wait: TimeInterval) throws -> ComputerReply {
        var got: Result<ComputerReply, ComputerTrouble> = .failure(ComputerTrouble("It does not answer"))
        let s = DispatchSemaphore(value: 0)
        ask(what, with, wait: wait) { got = $0; s.signal() }
        s.wait()
        return try got.get()
    }
}

/// Frames over a child process's pipes. What comes out of a computer is a stranger's:
/// a frame that is too long or makes no sense ends the line.
final class ComputerWire: ComputerLine {
    static let limit = 4 * 1_048_576
    /// Every connection's window at once, and some. More is an inside that does not read.
    static let backlog = 48 * 1_048_576

    var onEvent: (([String: Any]) -> Void)?
    var onBytes: ((UInt32, Data) -> Void)?
    var onEnd: (() -> Void)?

    private let process: Process
    private let into: FileHandle
    private let lock = NSLock()
    private let up = DispatchSemaphore(value: 0)
    private let writer = DispatchQueue(label: "agentbar.computer.write", qos: .userInitiated)
    private var waiting: [Int: (Result<ComputerReply, ComputerTrouble>) -> Void] = [:]
    private var n = 0
    private var unwritten = 0
    private var ended = false
    private var isUp = false
    private var said = Data()

    init(tool: String, args: [String], environment: [String: String]) throws {
        process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let i = Pipe(), o = Pipe(), e = Pipe()
        process.standardInput = i
        process.standardOutput = o
        process.standardError = e
        into = i.fileHandleForWriting
        do { try process.run() } catch { throw ComputerTrouble(error.localizedDescription) }
        ComputerShell.thread { [weak self] in
            ComputerShell.drain(e.fileHandleForReading) { d in
                guard let self else { return }
                self.lock.lock(); defer { self.lock.unlock() }
                self.said = Data((self.said + d).suffix(4_096))
            }
        }
        ComputerShell.thread { [weak self] in
            var buffer = Data()
            ComputerShell.drain(o.fileHandleForReading) { d in
                guard let self, !self.isEnded else { return }
                buffer.append(d)
                while let f = Self.next(&buffer) {
                    switch f {
                    case .success(let frame): self.take(frame)
                    case .failure: buffer = Data(); self.close(); return
                    }
                }
            }
            self?.finish()
        }
    }

    /// The next whole frame, nil when more bytes are needed.
    static func next(_ b: inout Data) -> Result<Data, ComputerTrouble>? {
        guard b.count >= 4 else { return nil }
        let n = b.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard n > 0, n <= limit else { return .failure(ComputerTrouble("frame")) }
        guard b.count >= 4 + n else { return nil }
        let f = Data(b.dropFirst(4).prefix(n))
        b = Data(b.dropFirst(4 + n))
        return .success(f)
    }

    static func frame(_ letter: Character, _ body: Data) -> Data {
        var n = UInt32(body.count + 1).bigEndian
        return Data(bytes: &n, count: 4) + Data([letter.asciiValue!]) + body
    }

    static func word(_ d: Data) -> UInt32 { d.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }
    static func bytes(_ v: UInt32) -> Data { var b = v.bigEndian; return Data(bytes: &b, count: 4) }

    private func take(_ f: Data) {
        let body = Data(f.dropFirst())
        switch f.first {
        case UInt8(ascii: "J"):
            guard let m = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return }
            guard let n = m["n"] as? Int else {
                if m["event"] as? String == "here" { lock.lock(); isUp = true; lock.unlock(); up.signal() } else { onEvent?(m) }
                return
            }
            if let e = m["error"] as? String { settle(n, .failure(ComputerTrouble(PhoneSnapshot.cut(PhoneSnapshot.plain(e), 200)))) } else { settle(n, .success(ComputerReply(json: m))) }
        case UInt8(ascii: "P") where body.count > 4:
            settle(Int(Self.word(body)), .success(ComputerReply(picture: Data(body.dropFirst(4)))))
        case UInt8(ascii: "T") where body.count > 4:
            onBytes?(Self.word(body), Data(body.dropFirst(4)))
        default: break
        }
    }

    private func settle(_ n: Int, _ r: Result<ComputerReply, ComputerTrouble>) {
        lock.lock()
        let done = waiting.removeValue(forKey: n)
        lock.unlock()
        done?(r)
    }

    var complaint: String {
        lock.lock(); defer { lock.unlock() }
        return ComputerShell.Result(status: 1, err: String(decoding: said, as: UTF8.self)).complaint
    }

    private var isEnded: Bool { lock.lock(); defer { lock.unlock() }; return ended }

    func here(within s: TimeInterval) -> Bool {
        _ = up.wait(timeout: .now() + s)
        lock.lock(); defer { lock.unlock() }
        return isUp && !ended
    }

    func ask(_ what: String, _ with: [String: Any], wait: TimeInterval, done: @escaping (Result<ComputerReply, ComputerTrouble>) -> Void) {
        lock.lock()
        guard !ended else { lock.unlock(); done(.failure(ComputerTrouble("It is gone"))); return }
        n += 1
        let id = n
        waiting[id] = done
        lock.unlock()
        send(["n": id, "do": what].merging(with) { a, _ in a })
        // A look waits for the screen to change, however long that is.
        guard wait.isFinite else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + wait) { [weak self] in
            self?.settle(id, .failure(ComputerTrouble("It does not answer")))
        }
    }

    func tell(_ what: String, _ with: [String: Any]) { send(["do": what].merging(with) { a, _ in a }) }
    private func send(_ m: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: m) else { return }
        write(Self.frame("J", d))
    }
    func pass(_ stream: UInt32, _ bytes: Data) { write(Self.frame("T", Self.bytes(stream) + bytes)) }

    private func write(_ d: Data) {
        lock.lock()
        unwritten += d.count
        let tooMuch = unwritten > Self.backlog
        lock.unlock()
        guard !tooMuch else { close(); return }
        writer.async { [weak self] in
            guard let self, !self.isEnded else { return }
            defer { self.lock.lock(); self.unwritten -= d.count; self.lock.unlock() }
            if !ComputerShell.put(d, self.into.fileDescriptor) { self.close() }
        }
    }

    func close() {
        finish()
        let p = process
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
    }

    private func finish() {
        lock.lock()
        guard !ended else { lock.unlock(); return }
        ended = true
        let left = waiting
        waiting = [:]
        lock.unlock()
        // Not from under a write in progress. Should one hang, ending the process frees it.
        writer.async { [into] in try? into.close() }
        up.signal()
        left.values.forEach { $0(.failure(ComputerTrouble("It is gone"))) }
        onEnd?()
    }
}
