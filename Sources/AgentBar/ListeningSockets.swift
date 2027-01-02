import Darwin
import Foundation

/// The TCP ports this user's processes are listening on, read from the kernel.
///
/// `libproc` rather than `lsof`: no process to spawn, no output to parse, and
/// nothing that can hang on a network filesystem. It sees only processes this user
/// owns, which is exactly the set an agent can have started. Slow enough (a few
/// milliseconds per hundred processes) that it never runs on the main thread —
/// `AgentPortsCache` calls it from a utility queue.
enum ListeningSockets {
    /// Every listening TCP socket (IPv4 and IPv6) with its process and that
    /// process's working directory. A port listened on twice (v4 and v6) by one
    /// process is one entry.
    static func scan() -> [AgentPorts.Listener] {
        var out: [AgentPorts.Listener] = []
        var seen = Set<String>()
        for pid in allPids() where pid > 0 {
            let ports = listeningPorts(of: pid)
            guard !ports.isEmpty else { continue }
            let dir = cwd(of: pid), name = name(of: pid)
            for port in ports where seen.insert("\(pid):\(port)").inserted {
                out.append(.init(pid: pid, port: port, cwd: dir, name: name))
            }
        }
        return out
    }

    /// Parent pids for every process, from one `sysctl` call — a scan matches
    /// several listeners against the same tree, so the table is read once.
    static func parentTable() -> [Int32: Int32] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        // The table can grow between the two calls; room for some more.
        size += size / 8
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else { return [:] }
        var table: [Int32: Int32] = [:]
        for p in procs.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            table[p.kp_proc.p_pid] = p.kp_eproc.e_ppid
        }
        return table
    }

    // MARK: - libproc

    private static func allPids() -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return got > 0 ? Array(pids.prefix(Int(got))) : []
    }

    private static func listeningPorts(of pid: Int32) -> [Int] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard got > 0 else { return [] }
        var ports: [Int] = []
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == SOCKINFO_TCP,
                  info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN
            else { continue }
            // The local port is stored in network byte order in an int.
            let raw = UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)
            let port = Int(UInt16(bigEndian: raw))
            if port > 0, !ports.contains(port) { ports.append(port) }
        }
        return ports
    }

    private static func name(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }

    static func cwd(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}
