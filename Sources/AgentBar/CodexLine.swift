import Foundation

/// One short conversation with the server Codex runs its sessions in: JSON-RPC over a
/// WebSocket on a Unix socket in `~/.codex`, which is how Codex's own windows talk to it
/// (`codex app-server`, developers.openai.com/codex/app-server). Blocking, so never on the
/// main queue but for a glance with a short `patience`.
final class CodexLine {
    private let fd: Int32
    private var buffer = Data()
    private var ids = 0

    /// Nil when no server is there, or when the socket is somebody else's.
    init?(home: URL, patience: TimeInterval) {
        // The name in ~/.codex is a link to the socket itself.
        let path = home.appendingPathComponent("app-server-control/app-server-control.sock").resolvingSymlinksInPath().path
        var st = stat(), addr = sockaddr_un()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == getuid(),
              path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var t = timeval(tv_sec: Int(patience), tv_usec: Int32(patience.truncatingRemainder(dividingBy: 1) * 1e6))
        for o in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(fd, SOL_SOCKET, o, &t, socklen_t(MemoryLayout<timeval>.size)) }
        let up = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        guard up == 0,
              write(Data("GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n".utf8)),
              let head = readHead(), head.hasPrefix("HTTP/1.1 101"),
              call("initialize", ["clientInfo": ["name": "agentbar", "version": "1"], "capabilities": ["experimentalApi": true]]) != nil,
              say(["method": "initialized"])
        else { return nil }
    }

    deinit { close(fd) }

    /// The answer's `result`, or nil when it refused or did not answer.
    func call(_ method: String, _ params: [String: Any]) -> [String: Any]? {
        ids += 1
        guard say(["id": ids, "method": method, "params": params]) else { return nil }
        // Whatever it tells every window meanwhile is passed over.
        for _ in 0..<200 {
            guard let d = message() else { return nil }
            guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o["method"] == nil,
                  (o["id"] as? NSNumber)?.intValue == ids else { continue }
            return o["result"] as? [String: Any]
        }
        return nil
    }

    private func say(_ o: [String: Any]) -> Bool {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return false }
        return write(Self.frame(d, mask: (0..<4).map { _ in UInt8.random(in: 0...255) }))
    }

    /// One whole text frame, masked as a client's must be.
    static func frame(_ d: Data, mask: [UInt8]) -> Data {
        var out = Data([0x81])
        // 0x80 says masked, 126 and 127 that the length follows in 2 or 8 bytes. In plain steps:
        // an older Swift reads the sums as Int.
        let bytes: Int
        if d.count < 126 { out.append(UInt8(0x80 + d.count)); bytes = 0 }
        else if d.count <= 0xFFFF { out.append(0xFE); bytes = 2 }
        else { out.append(0xFF); bytes = 8 }
        for i in (0..<bytes).reversed() { out.append(UInt8(truncatingIfNeeded: d.count >> (i * 8))) }
        out.append(contentsOf: mask)
        out.append(contentsOf: d.enumerated().map { $1 ^ mask[$0 % 4] })
        return out
    }

    private func message() -> Data? {
        var whole = Data()
        while true {
            guard let h = take(2) else { return nil }
            let (first, second) = (h[0], h[1])
            var n = Int(second & 0x7F)
            if n > 125 {
                guard let l = take(n == 126 ? 2 : 8) else { return nil }
                n = l.reduce(0) { $0 << 8 | Int($1) }
            }
            guard n >= 0, n <= 8 << 20, let body = take(n) else { return nil }
            switch first & 0x0F {
            case 8: return nil
            case 9, 10: continue
            default: whole.append(contentsOf: body)
            }
            if first & 0x80 != 0 { return whole }
        }
    }

    private func readHead() -> String? {
        let end = Data("\r\n\r\n".utf8)
        while buffer.count < 16_384 {
            if let r = buffer.range(of: end) {
                let head = String(decoding: buffer[..<r.lowerBound], as: UTF8.self)
                buffer = Data(buffer[r.upperBound...])
                return head
            }
            guard fill() else { return nil }
        }
        return nil
    }

    private func take(_ n: Int) -> [UInt8]? {
        while buffer.count < n { guard fill() else { return nil } }
        let out = [UInt8](buffer.prefix(n))
        buffer = Data(buffer.dropFirst(n))
        return out
    }

    private func fill() -> Bool {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let n = read(fd, &chunk, chunk.count)
        guard n > 0 else { return false }
        buffer.append(contentsOf: chunk[..<n])
        return true
    }

    private func write(_ d: Data) -> Bool {
        var left = d
        while !left.isEmpty {
            let n = left.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            guard n > 0 else { return false }
            left = Data(left.dropFirst(n))
        }
        return true
    }
}
