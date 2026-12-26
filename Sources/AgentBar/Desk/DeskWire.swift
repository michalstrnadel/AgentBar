import Foundation

// A desk: an agent's session running in the background, in a pseudo-terminal held by a
// small process of its own (`DeskHost`), so that it outlives the app. This file is what
// the app, that process and `agentbar desk attach` say to each other: over a unix
// socket in `desks/`, frames as on the phone's link (`LinkFrames`).
//
// A desk keeps running through an update of the app, so an older one may be at the
// other end: only ever add, and let what is not understood pass.

/// What is written down about a desk, `desks/<id>.json` (0600). Never what is on its
/// screen, and never what was asked of it.
struct DeskRecord: Codable, Equatable {
    var v = 1
    var id: String
    var agent: String
    var agentName: String
    var project: String
    var cwd: String
    var lane: String?
    var startedAt: Double
    /// The process holding the terminal, and the agent in it.
    var host: Int32 = 0
    var pid: Int32 = 0
    /// When the agent's process began, so that a pid used again is not taken for it.
    var pidStart: Double = 0
    var exited: Int?
    var endedAt: Double?
    /// The lined-up task it was started for (`QueuedTask.token`).
    var task: String?
}

/// Everything a desk's process needs, handed to it on its standard input.
struct DeskSpec: Codable {
    var record: DeskRecord
    var argv: [String]
    var cols: Int
    var rows: Int
}

struct DeskStatus: Codable, Equatable {
    var glimpse = ""
    /// The `agentbar desk attach` that has it in a window now, and the terminal it is in.
    var shownBy: Int32?
    var shownIn: String?
}

enum DeskAsk: Codable {
    /// First, from everyone. `cols` and `rows` come from a terminal that wants the bytes.
    case hello(cols: Int?, rows: Int?, terminal: String?)
    case screens(Bool)
    /// Text, then a key. `sure`: the key only once the text is on the screen.
    /// Not after `until`: whoever asked has been told by then that it did not happen.
    case type(id: Int, text: String, key: LinkKey?, sure: Bool, until: Double? = nil)
    /// Drops what waits to be typed, and a Return still to come.
    case hush
    case resize(cols: Int, rows: Int)
    case end
}

enum DeskTell: Codable {
    case status(DeskStatus)
    case screen(LinkScreen)
    case typed(id: Int, ok: Bool)
    case ended(code: Int)
}

/// One frame: JSON, or bytes for or from a terminal.
enum DeskFrame {
    case json(Data)
    case bytes(Data)

    var data: Data {
        switch self {
        case .json(let d): return LinkFrames.frame(Data([0]) + d)
        case .bytes(let d): return LinkFrames.frame(Data([1]) + d)
        }
    }

    init?(_ frame: Data) {
        guard let kind = frame.first, kind < 2 else { return nil }
        self = kind == 0 ? .json(Data(frame.dropFirst())) : .bytes(Data(frame.dropFirst()))
    }

    static func ask(_ a: DeskAsk) -> Data { DeskFrame.json(LinkProtocol.encode(a)).data }
    static func tell(_ t: DeskTell) -> Data { DeskFrame.json(LinkProtocol.encode(t)).data }
}

/// Where desks live and what their files are called.
struct DeskFolder {
    static let tool = "agentbar-desk"
    let url: URL

    static var standard: DeskFolder { DeskFolder(url: AgentBarHome.url("desks", isDirectory: true)) }

    /// Eight lowercase letters and digits, and nothing else is ever used as one.
    static func safe(_ id: String) -> Bool {
        id.count == 8 && id.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) }
    }
    static func newID() -> String { String((0..<8).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! }) }

    func record(_ id: String) -> URL { url.appendingPathComponent(id + ".json") }
    func socket(_ id: String) -> String { url.appendingPathComponent(id + ".sock").path }
    /// The app's own binary under a name of its own. Hooks and the installer look for a
    /// process called AgentBar, and a desk that outlived the app must not pass for it.
    var link: URL { url.appendingPathComponent(Self.tool) }

    func prepare(binary: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
        guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) != binary else { return }
        let fresh = url.appendingPathComponent(".\(Self.tool).\(getpid())")
        try? fm.removeItem(at: fresh)
        try fm.createSymbolicLink(atPath: fresh.path, withDestinationPath: binary)
        guard rename(fresh.path, link.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func records() -> [DeskRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.filter { $0.hasSuffix(".json") && Self.safe(String($0.dropLast(5))) }.compactMap { load(String($0.dropLast(5))) }
    }

    func load(_ id: String) -> DeskRecord? {
        guard Self.safe(id), let d = try? Data(contentsOf: record(id)), let r = LinkProtocol.decode(DeskRecord.self, d), r.id == id
        else { return nil }
        return r
    }

    @discardableResult
    func save(_ r: DeskRecord) -> Bool {
        let tmp = url.appendingPathComponent("\(r.id).\(getpid()).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: LinkProtocol.encode(r), attributes: [.posixPermissions: 0o600])
        else { return false }
        return rename(tmp.path, record(r.id).path) == 0
    }

    func remove(_ id: String) {
        guard Self.safe(id) else { return }
        try? FileManager.default.removeItem(at: record(id))
        unlink(socket(id))
    }
}

/// Unix sockets, for this user only: the folder is 0700, the socket 0600, and whoever
/// is at the other end has to be running as the same user.
enum DeskSocket {
    private static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8), room = MemoryLayout.size(ofValue: a.sun_path)
        guard bytes.count < room else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return a
    }

    private static func with<T>(_ a: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var a = a
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func listen(_ path: String) -> Int32? {
        guard let a = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        unlink(path)
        let old = umask(0o177)
        defer { umask(old) }
        guard with(a, { bind(fd, $0, $1) }) == 0, Darwin.listen(fd, 8) == 0 else { close(fd); return nil }
        chmod(path, 0o600)
        ready(fd)
        return fd
    }

    static func connect(_ path: String) -> Int32? {
        guard let a = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard with(a, { Darwin.connect(fd, $0, $1) }) == 0, mine(fd) else { close(fd); return nil }
        ready(fd)
        return fd
    }

    static func accept(_ fd: Int32) -> Int32? {
        let c = Darwin.accept(fd, nil, nil)
        guard c >= 0 else { return nil }
        guard mine(c) else { close(c); return nil }
        ready(c)
        return c
    }

    static func mine(_ fd: Int32) -> Bool {
        var uid = uid_t.max, gid = gid_t.max
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    static func peer(_ fd: Int32) -> Int32 {
        var pid: pid_t = 0, size = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 ? pid : 0
    }

    private static func ready(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }
}

/// Frames both ways over a descriptor, on one queue. Never blocks: what the other end
/// does not take yet waits here, up to `room`, and past that it is let go.
final class DeskPipe {
    let fd: Int32
    private let queue: DispatchQueue
    private var frames = LinkFrames()
    private var out = Data()
    private var waiting = false
    private var source: DispatchSourceRead?
    private let room: Int
    var onFrame: ((DeskFrame) -> Void)?
    var onClose: (() -> Void)?
    private(set) var closed = false
    var backlog: Int { out.count }

    init(fd: Int32, queue: DispatchQueue, room: Int = 8 * 1_048_576) { self.fd = fd; self.queue = queue; self.room = room }

    func start() {
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in self?.read() }
        s.setCancelHandler { [fd] in Darwin.close(fd) }
        source = s
        s.resume()
    }

    private func read() {
        guard !closed else { return }
        switch DeskIO.read(fd) {
        case .some(let d) where d.isEmpty: return
        case .some(let d):
            frames.append(d)
            do {
                while !closed, let f = try frames.next() { if let frame = DeskFrame(f) { onFrame?(frame) } }
            } catch { close() }
        case .none: close()
        }
    }

    func send(_ d: Data) {
        guard !closed else { return }
        guard out.count + d.count <= room else { close(); return }
        out.append(d)
        if !waiting { flush() }
    }

    private func flush() {
        waiting = false
        guard !closed else { return }
        guard DeskIO.write(fd, &out) else { close(); return }
        guard !out.isEmpty else { return }
        waiting = true
        queue.asyncAfter(deadline: .now() + 0.01) { [weak self] in self?.flush() }
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let source { source.cancel() } else { Darwin.close(fd) }
        source = nil
        let gone = onClose
        onFrame = nil; onClose = nil
        gone?()
    }
}

enum DeskIO {
    /// What is there now: empty when nothing is, nil when nothing ever will be.
    static func read(_ fd: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 { return Data(buffer[0..<n]) }
            if n < 0, errno == EINTR { continue }
            return n < 0 && errno == EAGAIN ? Data() : nil
        }
    }

    /// Writes what fits and keeps the rest. False when the other end is gone.
    static func write(_ fd: Int32, _ out: inout Data) -> Bool {
        while !out.isEmpty {
            let n = out.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, min($0.count, 65_536)) }
            if n > 0 { out = n == out.count ? Data() : Data(out.dropFirst(n)) }
            else if n < 0, errno == EINTR { continue }
            else { return n < 0 && errno == EAGAIN }
        }
        return true
    }
}
