import Darwin
import Foundation

/// The installed `cloudflared`: where it is and how old. AgentBar looks and never installs
/// or updates it.
struct PageShareTool {
    var places = ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared", "/opt/local/bin/cloudflared"]

    var path: String? { places.first { FileManager.default.isExecutableFile(atPath: $0) } }

    /// Which one is installed: another file is another version.
    struct File: Equatable { var path: String; var changed: Date }
    var file: File? {
        path.map { p in
            let real = URL(fileURLWithPath: p).resolvingSymlinksInPath().path
            return File(path: real, changed: (try? FileManager.default.attributesOfItem(atPath: real)[.modificationDate] as? Date) ?? .distantPast)
        }
    }

    /// Off the main queue.
    func version() -> [Int]? {
        guard let path, let out = WorkDiff.run(path, ["--version"], in: NSTemporaryDirectory(), timeout: 5) else { return nil }
        return PageShareRules.version(out)
    }
}

/// One running `cloudflared`, which can not outlive AgentBar: it is held by a few lines of
/// shell that read from a pipe only AgentBar has the other end of. When that end closes,
/// because the share is over, AgentBar quit, or it crashed, they stop it.
/// Callbacks on the main queue.
final class PageShareTunnel {
    var onHeard: ((PageShareRules.Heard) -> Void)?
    /// It ended by itself.
    var onEnd: (() -> Void)?

    private let process = Process(), hold = Pipe(), out = Pipe()
    private let folder: URL
    private var buffer = Data()
    private var heard = PageShareRules.Heard()
    private var over = false

    private static let keeper = """
    "$@" & p=$!
    echo "agentbar-child $p"
    exec >/dev/null 2>&1
    while read -r _; do :; done
    kill -TERM $p
    n=0
    while kill -0 $p && [ $n -lt 15 ]; do sleep 0.1; n=$((n+1)); done
    [ $n -lt 15 ] || kill -KILL $p
    """

    /// `folder` is ours alone; the config and the note of what runs live there.
    init(folder: URL) { self.folder = folder }

    func start(tool: String, port: Int, mails: [String]) -> Bool {
        let config = folder.appendingPathComponent("cloudflared.yml")
        guard OwnFile.folder(folder), OwnFile.write(Data("no-autoupdate: true\n".utf8), to: config) else { return false }
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.keeper, "sh", tool] + PageShareRules.arguments(config: config.path, port: port, mails: mails)
        // Not the person's: a TUNNEL_… variable would change what is opened.
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.currentDirectoryURL = folder
        process.standardInput = hold
        process.standardOutput = out
        process.standardError = out
        _ = fcntl(hold.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async { self?.read(d) }
        }
        do { try process.run() } catch { out.fileHandleForReading.readabilityHandler = nil; return false }
        return true
    }

    func stop() {
        guard !over else { return }
        over = true
        out.fileHandleForReading.readabilityHandler = nil
        try? hold.fileHandleForWriting.close()
    }

    private func read(_ d: Data) {
        guard !over else { return }
        if d.isEmpty {
            // Its output is closed, so it has ended.
            stop()
            onEnd?()
            return
        }
        buffer.append(d)
        while let i = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self)
            buffer = Data(buffer[buffer.index(after: i)...])
            if line.hasPrefix("agentbar-child "), let pid = Int32(line.dropFirst(15)) { Self.note(pid, in: folder) }
            heard.line(line)
        }
        // A line without an end is not something it writes.
        if buffer.count > 65_536 { buffer = Data() }
        onHeard?(heard)
    }

    // MARK: - After a crash

    /// What runs, so that the next start can prove what is ours: a pid means nothing by
    /// itself, a pid and the microsecond it was born is one process.
    private struct Note: Codable { var pid: Int32; var sec: Int; var usec: Int32 }

    private static func born(_ pid: Int32) -> (Int, Int32)? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_ucred.cr_uid == getuid() else { return nil }
        return (info.kp_proc.p_starttime.tv_sec, info.kp_proc.p_starttime.tv_usec)
    }

    private static func note(_ pid: Int32, in folder: URL) {
        guard let b = born(pid) else { return }
        OwnFile.write(LinkProtocol.encode(Note(pid: pid, sec: b.0, usec: b.1)), to: folder.appendingPathComponent("running.json"))
    }

    /// Ends what a run that crashed left in `folder`, and only that. True when it did.
    @discardableResult
    static func cleanUp(_ folder: URL) -> Bool {
        guard let d = OwnFile.read(folder.appendingPathComponent("running.json"), limit: 4_096), let n = LinkProtocol.decode(Note.self, d),
              n.pid > 1, let b = born(n.pid), b == (n.sec, n.usec) else { return false }
        kill(n.pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if let b = born(n.pid), b == (n.sec, n.usec) { kill(n.pid, SIGKILL) }
        }
        return true
    }
}
