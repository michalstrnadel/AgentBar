import Darwin
import Foundation

/// How this Mac is doing, for the paired iPhone while its owner looks: load, memory, disk,
/// battery, heat, uptime and the dev servers the agents run. Nothing here is kept.
enum PhoneMachine {
    private static let lock = NSLock()
    private static var last: CPULoad.Ticks?
    private static var net: (at: TimeInterval, sums: NetLoad.Sums)?

    /// Off the main thread: the first reading takes a fifth of a second.
    static func read(ports: [LinkMac.Port], previewAllowed: Bool, shareBlock: String?, mailBlock: String? = nil, computers: LinkComputers = LinkComputers()) -> LinkMac {
        var m = LinkMac()
        let load = cpu()
        m.cpu = load?.all; m.system = load?.system
        m.cores = ProcessInfo.processInfo.processorCount
        if let x = MachineReader.memory() {
            m.memory = min(100, x.used / max(1, x.size) * 100)
            m.memoryUsed = x.used; m.memorySize = x.size; m.pressure = x.pressure
        }
        if let n = network() { m.netIn = n.down; m.netOut = n.up }
        if let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            m.diskFree = v.volumeAvailableCapacityForImportantUsage.map(Double.init)
            m.diskSize = v.volumeTotalCapacity.map(Double.init)
        }
        if let b = PowerSource.reading() {
            m.battery = Double(b.percent)
            m.charging = !b.onBattery
            m.batterySeconds = MachineReader.power()?.seconds
        }
        m.hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        m.uptime = uptime()
        m.ports = ports.map { p in var p = p; p.title = PageTitles.shared.title(p.port); return p }
        m.previewAllowed = previewAllowed
        m.shareBlock = shareBlock
        m.mailBlock = mailBlock
        m.computers = computers
        m.details = true
        return m
    }

    /// The busy share since the last look, or over a fifth of a second for the first.
    private static func cpu() -> (all: Double, system: Double)? {
        lock.lock(); defer { lock.unlock() }
        guard let now = CPULoad.ticks() else { return nil }
        func parts(_ a: CPULoad.Ticks, _ b: CPULoad.Ticks) -> (all: Double, system: Double)? {
            CPULoad.percent(from: a, to: b).map { p in
                (p, b.system >= a.system ? min(p, Double(b.system - a.system) / Double(b.total - a.total) * 100) : 0)
            }
        }
        if let a = last, let p = parts(a, now) { last = now; return p }
        // Asked often, macOS repeats its last answer for about a second, and two that are the
        // same say nothing: wait for a fresh one.
        for _ in 0 ..< 10 {
            usleep(200_000)
            guard let then = CPULoad.ticks() else { return nil }
            last = then
            if let p = parts(now, then) { return p }
        }
        return nil
    }

    /// Forgotten when the phone looks away, so the next look is not an average of an hour.
    static func rest() { lock.lock(); last = nil; net = nil; lock.unlock() }

    /// The pace since the last look, or over half a second for the first.
    private static func network() -> (down: Double, up: Double)? {
        lock.lock(); defer { lock.unlock() }
        func now() -> (at: TimeInterval, sums: NetLoad.Sums)? { NetLoad.sums().map { (ProcessInfo.processInfo.systemUptime, $0) } }
        if net == nil { net = now(); usleep(500_000) }
        guard let a = net, let b = now() else { return nil }
        net = b
        return NetLoad.pace(from: a.sums, to: b.sums, seconds: b.at - a.at)
    }

    /// What Activity Monitor calls memory used, in bytes: apps, wired and compressed.
    static func pages() -> (used: Double, compressed: Double)? {
        var v = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &v) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        guard ok == KERN_SUCCESS else { return nil }
        let apps = max(0, Double(v.internal_page_count) - Double(v.purgeable_count)), packed = Double(v.compressor_page_count), page = Double(getpagesize())
        return ((apps + Double(v.wire_count) + packed) * page, packed * page)
    }

    /// Since the Mac started, sleep included.
    private static func uptime() -> Double? {
        var t = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &t, &size, nil, 0) == 0, t.tv_sec > 0 else { return nil }
        return Date().timeIntervalSince1970 - Double(t.tv_sec)
    }

    static func ports(_ sessions: [Session], of list: (Session) -> [Int]) -> [LinkMac.Port] {
        var seen = Set<Int>()
        return sessions.flatMap { s in
            list(s).filter { seen.insert($0).inserted }.map {
                LinkMac.Port(port: $0, session: s.id, project: s.project.isEmpty ? (s.cwd as NSString).lastPathComponent : s.project)
            }
        }.sorted { $0.port < $1.port }
    }
}

/// What the page on a port calls itself: one short GET to this Mac's own loopback, asked
/// again after a minute.
final class PageTitles {
    static let shared = PageTitles()
    private var known: [Int: (at: Date, title: String?)] = [:]
    private let lock = NSLock()
    private static let most = 64 * 1024

    /// The last answer; a stale or missing one is asked for meanwhile.
    func title(_ port: Int, now: Date = Date()) -> String? {
        lock.lock(); defer { lock.unlock() }
        let k = known[port]
        if k == nil || now.timeIntervalSince(k!.at) > (k!.title == nil ? 15 : 60) {
            known[port] = (now, k?.title)
            Task { await self.ask(port) }
        }
        return k?.title
    }

    private func ask(_ port: Int) async {
        let t = await Self.fetch(port)
        lock.withLock {
            known[port] = (Date(), t)
            known = known.filter { Date().timeIntervalSince($0.value.at) < 600 }
        }
    }

    static func fetch(_ port: Int) async -> String? {
        guard let url = PhonePreview.url(port: port, path: "/") else { return nil }
        let c = PhonePreview.configuration()
        c.timeoutIntervalForResource = 3
        let session = URLSession(configuration: c)
        defer { session.invalidateAndCancel() }
        var head = Data()
        do {
            let (bytes, r) = try await session.bytes(for: URLRequest(url: url), delegate: SamePort(port: port))
            guard (r as? HTTPURLResponse)?.mimeType == "text/html" else { return nil }
            for try await b in bytes {
                head.append(b)
                if head.count >= most || (b == UInt8(ascii: ">") && head.suffix(8).elementsEqual("</title>".utf8)) { break }
            }
        } catch { if head.isEmpty { return nil } }
        return title(in: String(decoding: head, as: UTF8.self))
    }

    static func title(in html: String) -> String? {
        guard let a = html.range(of: #"<title[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
              let b = html.range(of: "</title", options: .caseInsensitive, range: a.upperBound..<html.endIndex) else { return nil }
        var t = String(html[a.upperBound..<b.lowerBound])
        for (code, c) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: code, with: c)
        }
        t = PhoneSnapshot.cut(PhoneSnapshot.plain(ApprovalRequest.oneLine(t)), 80)
        return t.isEmpty ? nil : t
    }

    /// A start page that sends on to `/login` is followed, within its own port only.
    private final class SamePort: NSObject, URLSessionTaskDelegate {
        let port: Int
        init(port: Int) { self.port = port }
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let u = newRequest.url
            completionHandler(u?.scheme == "http" && u?.host == "localhost" && u?.port == port ? newRequest : nil)
        }
    }
}
