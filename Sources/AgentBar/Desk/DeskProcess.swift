import Foundation

/// Starting a desk's processes and finding all of them again to end them.
enum DeskProcess {
    struct Row: Equatable { var pid: Int32; var parent: Int32; var group: Int32; var tty: Int32; var start: Double }

    static func table() -> [Row] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
        // A few more may start between the two calls.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 3, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).map(row)
    }

    private static func row(_ k: kinfo_proc) -> Row {
        let t = k.kp_proc.p_un.__p_starttime
        return Row(pid: k.kp_proc.p_pid, parent: k.kp_eproc.e_ppid, group: k.kp_eproc.e_pgid, tty: k.kp_eproc.e_tdev,
                   start: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }

    static func row(of pid: Int32) -> Row? {
        var k = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 0, sysctl(&mib, 4, &k, &size, nil, 0) == 0, size > 0 else { return nil }
        return row(k)
    }

    /// The same process as then, not one that has its number now.
    static func isAlive(_ pid: Int32, start: Double) -> Bool {
        guard let r = row(of: pid) else { return false }
        return abs(r.start - start) < 0.01
    }

    /// Everything a desk runs: what descends from its agent, also in a session of its own,
    /// and what is on its terminal, also when its parent is gone.
    static func family(of pid: Int32, tty: Int32?, in table: [Row]) -> [Row] {
        var kin: Set<Int32> = [pid], grew = true
        while grew {
            grew = false
            for r in table where !kin.contains(r.pid) && kin.contains(r.parent) { kin.insert(r.pid); grew = true }
        }
        return table.filter { r in r.pid > 1 && r.pid != getpid() && (kin.contains(r.pid) || (tty != nil && r.tty == tty)) }
    }

    static func signal(_ rows: [Row], _ sig: Int32) {
        for r in rows where isAlive(r.pid, start: r.start) { kill(r.pid, sig) }
    }

    // MARK: - Starting

    /// The person's own shell, as a login one, so that PATH, keys and proxies are what
    /// they are in a terminal; then the agent in its place. The one line it gets is
    /// `Launcher`'s, through the same quoting.
    static func shell(argv: [String], cwd: String, shell: String? = nil) -> [String] {
        let mine = shell ?? getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_shell) } ?? "/bin/zsh"
        let takesBoth = ["zsh", "bash", "fish"].contains((mine as NSString).lastPathComponent)
        let line = "cd " + Launcher.quote(cwd) + " && exec " + argv.map(Launcher.quote).joined(separator: " ")
        return [takesBoth ? mine : "/bin/zsh", "-l", "-i", "-c", line]
    }

    /// What the app was started with, less what would tell an agent that it runs inside
    /// another one or another terminal.
    static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var e = base.filter { k, _ in
            !["CLAUDECODE", "TERM_SESSION_ID", "TERM_PROGRAM_VERSION", "TMUX", "TMUX_PANE", "STY", "COLUMNS", "LINES", "NO_COLOR",
              "PWD", "OLDPWD", "SHLVL", "_", "XPC_SERVICE_NAME", "XPC_FLAGS"].contains(k)
                && !["CLAUDE_CODE_", "DYLD_", "XCTest", "XCTEST", "ITERM_", "__CF", "SWIFT_"].contains { k.hasPrefix($0) }
        }
        e["TERM"] = "xterm-256color"
        e["COLORTERM"] = "truecolor"
        e["TERM_PROGRAM"] = "AgentBar"
        if (e["LC_ALL"] ?? e["LC_CTYPE"] ?? e["LANG"] ?? "").isEmpty { e["LANG"] = "en_US.UTF-8" }
        return e
    }

    /// `argv` on a new pseudo-terminal. Returns its process and the terminal's other end.
    static func onTerminal(_ argv: [String], cwd: String, env: [String: String], cols: Int, rows: Int) -> (pid: Int32, master: Int32)? {
        // All of it made before the fork: between fork and exec nothing may allocate.
        var args: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        var vars: [UnsafeMutablePointer<CChar>?] = env.map { strdup($0.key + "=" + $0.value) } + [nil]
        let dir = strdup(cwd)
        defer { args.forEach { free($0) }; vars.forEach { free($0) }; free(dir) }
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        var master: Int32 = -1
        let pid: Int32 = args.withUnsafeMutableBufferPointer { a in
            vars.withUnsafeMutableBufferPointer { v in
                let pid = forkpty(&master, nil, nil, &size)
                if pid == 0 {
                    var none = sigset_t()
                    sigemptyset(&none)
                    sigprocmask(SIG_SETMASK, &none, nil)
                    for s in [SIGPIPE, SIGHUP, SIGTERM, SIGINT] as [Int32] { Darwin.signal(s, SIG_DFL) }
                    if chdir(dir!) != 0 { _exit(126) }
                    execve(a[0]!, a.baseAddress!, v.baseAddress!)
                    _exit(127)
                }
                return pid
            }
        }
        guard pid > 0 else { return nil }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        // Backspace in a line being typed takes a whole character, not a byte.
        var t = termios()
        if tcgetattr(master, &t) == 0 { t.c_iflag |= tcflag_t(IUTF8); tcsetattr(master, TCSANOW, &t) }
        return (pid, master)
    }

    /// A desk's own process: in a session of its own, with nothing of this one's open but
    /// the two pipes. Gives it `input` and returns what it says before it settles in.
    static func spawnHost(_ tool: String, input: Data, env: [String: String], within: TimeInterval = 15) -> String? {
        var give: [Int32] = [0, 0], take: [Int32] = [0, 0]
        guard pipe(&give) == 0 else { return nil }
        guard pipe(&take) == 0 else { close(give[0]); close(give[1]); return nil }
        for fd in give + take { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        var on: posix_spawn_file_actions_t?, attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&on); posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&on); posix_spawnattr_destroy(&attr) }
        posix_spawn_file_actions_adddup2(&on, give[0], 0)
        posix_spawn_file_actions_adddup2(&on, take[1], 1)
        posix_spawn_file_actions_addopen(&on, 2, "/dev/null", O_WRONLY, 0)
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none); sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(tool), strdup("host"), nil]
        var envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let failed = posix_spawn(&pid, tool, &on, &attr, &argv, &envp)
        close(give[0]); close(take[1])
        guard failed == 0 else { close(give[1]); close(take[0]); return nil }
        // Somebody has to be told when it ends, or it stays in the process table.
        let reaper = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        reaper.setEventHandler { var s: Int32 = 0; waitpid(pid, &s, WNOHANG); reaper.cancel() }
        reaper.resume()
        _ = fcntl(give[1], F_SETNOSIGPIPE, 1)
        var out = input
        while !out.isEmpty, DeskIO.write(give[1], &out) {}
        close(give[1])
        var said = Data(), p = pollfd(fd: take[0], events: Int16(POLLIN), revents: 0)
        let until = Date().addingTimeInterval(within)
        while Date() < until {
            guard poll(&p, 1, Int32(max(1, until.timeIntervalSinceNow * 1000))) > 0 else { continue }
            guard let d = DeskIO.read(take[0]), !d.isEmpty else { break }
            said.append(d)
        }
        close(take[0])
        return String(decoding: said, as: UTF8.self)
    }
}
