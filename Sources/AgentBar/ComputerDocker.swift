import Foundation

/// The `docker` command line: OrbStack, Docker Desktop, Colima. Its computers share one
/// Linux kernel in the engine's own virtual machine.
struct ComputerDocker: ComputerEngine {
    var tool: String
    /// The engine's socket on this Mac. Always named: a `docker context` can point at a
    /// machine somewhere else, and a project must not be copied there.
    var socket: String
    var open: (String) -> Bool = ComputerDocker.answers
    var shell: (String, [String], [String: String], ComputerShell.Feed, FileHandle?, Int, TimeInterval, ((String) -> Void)?, () -> Bool)
        -> ComputerShell.Result = { ComputerShell.run($0, $1, environment: $2, feed: $3, into: $4, limit: $5, timeout: $6, line: $7, stop: $8) }
    var attach: (String, [String], [String: String]) throws -> ComputerLine = { try ComputerWire(tool: $0, args: $1, environment: $2) }
    var folder = AgentBarHome.url("computers", isDirectory: true)

    var id: String { "docker" }
    var name: String {
        socket.contains("/.orbstack/") ? "OrbStack" : socket.contains("/.colima/") ? "Colima"
            : socket.contains("/.docker/") ? "Docker Desktop" : "Docker"
    }

    static func find(home: String, exists: (String) -> Bool, open: @escaping (String) -> Bool) -> ComputerDocker? {
        guard let tool = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", home + "/.orbstack/bin/docker",
                          "/Applications/OrbStack.app/Contents/MacOS/xbin/docker",
                          "/Applications/Docker.app/Contents/Resources/bin/docker"].first(where: exists) else { return nil }
        var sockets: [String] = []
        if exists(orb) { sockets.append(home + "/.orbstack/run/docker.sock") }
        if exists("/Applications/Docker.app/Contents/MacOS/com.docker.backend") { sockets.append(home + "/.docker/run/docker.sock") }
        let colima = home + "/.colima/default/docker.sock"
        // The one that is up, or the first that could be.
        let installed = sockets + (["/opt/homebrew/bin/colima", "/usr/local/bin/colima"].contains(where: exists) ? [colima] : [])
        guard let s = (sockets + [colima]).first(where: open) ?? installed.first else { return nil }
        return ComputerDocker(tool: tool, socket: s, open: open)
    }

    static let orb = "/Applications/OrbStack.app/Contents/MacOS/bin/orb"

    static func answers(_ path: String) -> Bool {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: a.sun_path) else { return false }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path.utf8) }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
    }

    var standing: ComputerStanding {
        if open(socket) { return .ready }
        return name == "OrbStack" ? .asleep : .blocked("Start \(name) on the Mac first")
    }

    /// OrbStack starts from its command line with no window. Docker Desktop would open one.
    func wake() -> Bool {
        if open(socket) { return true }
        guard name == "OrbStack", shell(Self.orb, ["start"], ComputerShell.environment(), .nothing, nil, 4096, 60, nil, { false }).ok else { return false }
        for _ in 0..<40 where !open(socket) { usleep(250_000) }
        return open(socket)
    }

    // MARK: - Asking it

    /// A configuration of our own: the person's may hold a login, a helper that asks the
    /// Keychain, or proxies docker would write into every container it starts.
    private func environment() -> [String: String] {
        let dir = folder.appendingPathComponent(".docker", isDirectory: true)
        let config = dir.appendingPathComponent("config.json")
        if !FileManager.default.fileExists(atPath: config.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let plugins = [NSHomeDirectory() + "/.docker/cli-plugins", "/Applications/OrbStack.app/Contents/MacOS/xbin",
                           "/Applications/Docker.app/Contents/Resources/cli-plugins", "/opt/homebrew/lib/docker/cli-plugins"]
            try? JSONSerialization.data(withJSONObject: ["cliPluginsExtraDirs": plugins]).write(to: config, options: .atomic)
        }
        return ComputerShell.environment(["DOCKER_CONFIG": dir.path, "DOCKER_CLI_HINTS": "false", "BUILDX_NO_DEFAULT_ATTESTATIONS": "1"])
    }

    @discardableResult
    private func docker(_ args: [String], feed: ComputerShell.Feed = .nothing, into: FileHandle? = nil, limit: Int = 1 << 20,
                        timeout: TimeInterval = 60, line: ((String) -> Void)? = nil, stop: @escaping () -> Bool = { false }) -> ComputerShell.Result {
        shell(tool, ["--host", "unix://" + socket] + args, environment(), feed, into, limit, timeout, line, stop)
    }

    private func lines(_ args: [String]) -> [String] {
        String(decoding: docker(args).out, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    // MARK: - The image

    func has(image: String) -> Bool { docker(["image", "inspect", "--format", "{{.Id}}", image]).ok }

    func build(_ recipe: ComputerRecipe, line: @escaping (String) -> Void, stop: @escaping () -> Bool) throws {
        let r = docker(["build", "--progress", "plain", "--label", ComputerSpec.label + "=1",
                        "--label", ComputerSpec.recipeLabel + "=" + recipe.version, "--tag", recipe.tag, recipe.folder.path],
                       timeout: 45 * 60, line: line, stop: stop)
        guard r.ok else { throw ComputerTrouble(r.timedOut ? "It took too long to build" : "It could not be built: " + String(r.complaint.prefix(160))) }
    }

    func drop(imagesBut keep: String?) {
        let kept = keep.map { lines(["image", "inspect", "--format", "{{.Id}}", $0]) } ?? []
        for id in Set(lines(["image", "ls", "--quiet", "--no-trunc", "--filter", "label=" + ComputerSpec.label])) where !kept.contains(id) {
            docker(["image", "rm", id])
        }
    }

    // MARK: - A computer

    static func arguments(_ s: ComputerSpec) -> [String] {
        ["run", "--rm", "--interactive", "--init", "--name", s.name, "--hostname", "computer",
         "--label", ComputerSpec.label + "=1", "--label", ComputerSpec.ownerLabel + "=" + s.owner,
         "--cpus", "\(s.cpus)", "--memory", s.memory, "--memory-swap", s.memory, "--pids-limit", "\(s.processes)",
         "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--user", "1000:1000",
         "--read-only",
         // In memory and never on a disk: what is worked on goes with it.
         "--tmpfs", "/tmp:rw,exec,nosuid,nodev,size=512m,mode=1777",
         "--tmpfs", "/home/computer:rw,exec,nosuid,nodev,size=2g,mode=0700,uid=1000,gid=1000",
         "--shm-size", "512m",
         // Its output is pictures of the screen: docker would keep them all in a log.
         "--log-driver", "none", "--pull", "never", s.image]
    }

    /// Shares the computer's network and holds the one right that changes its rules.
    static func fence(_ s: ComputerSpec) -> [String] {
        ["run", "--rm", "--interactive", "--network", "container:" + s.name,
         "--label", ComputerSpec.label + "=1", "--label", ComputerSpec.ownerLabel + "=" + s.owner,
         "--cap-drop", "ALL", "--cap-add", "NET_ADMIN", "--security-opt", "no-new-privileges", "--user", "0:0",
         "--read-only", "--log-driver", "none", "--pull", "never", "--memory", "128m", "--pids-limit", "32",
         "--entrypoint", "/usr/local/bin/computer-fence", s.image]
    }

    func start(_ spec: ComputerSpec) throws -> ComputerLine {
        let line = try attach(tool, ["--host", "unix://" + socket] + Self.arguments(spec), environment())
        do {
            guard line.here(within: 90) else { throw ComputerTrouble("It did not start" + (line.complaint.isEmpty ? "" : ": " + line.complaint)) }
            let resolv = docker(["exec", spec.name, "cat", "/etc/resolv.conf"])
            let rules = ComputerFence.rules(resolvers: ComputerFence.resolvers(String(decoding: resolv.out, as: UTF8.self)), nets: spec.nets)
            let f = docker(Self.fence(spec), feed: .data(Data(rules.utf8)))
            guard f.ok, ComputerFence.holds(String(decoding: f.out, as: UTF8.self)) else {
                throw ComputerTrouble("Your home network could not be closed to it, so it was not opened")
            }
        } catch {
            line.close()
            _ = remove(spec.name)
            throw error
        }
        return line
    }

    func exec(_ name: String, _ argv: [String], feed: ComputerShell.Feed, into: FileHandle?, limit: Int, timeout: TimeInterval) -> ComputerShell.Result {
        docker(["exec", "--interactive", "--workdir", ComputerCopy.inside, name] + argv, feed: feed, into: into, limit: limit, timeout: timeout)
    }

    func remove(_ name: String) -> Bool {
        docker(["rm", "--force", "--volumes", name])
        return !lines(["ps", "--all", "--quiet", "--filter", "name=^/\(name)$"]).contains { !$0.isEmpty }
    }

    func letGo(_ name: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["--host", "unix://" + socket, "rm", "--force", "--volumes", name]
        p.environment = environment()
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    func leftovers(owner: String) -> [String] {
        lines(["ps", "--all", "--filter", "label=\(ComputerSpec.ownerLabel)=\(owner)", "--format", "{{.Names}}"])
    }
}
