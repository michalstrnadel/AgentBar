import Foundation

/// Apple's `container`: every computer is a small virtual machine with a kernel of its
/// own. Written from its documentation (1.8, `docs/command-reference.md`) and tested
/// against a stand-in; it has not been run (`docs/computer.md` says so).
///
/// Two things differ from docker. A second container cannot join the first one's
/// network, so the computer starts as root, builds its own fence and gives the rights
/// away before anything else runs (`computer-fence --then`). And its standard output is
/// kept in a log, so the line is an `exec`, beside a first process that only waits.
struct ComputerApple: ComputerEngine {
    var tool: String
    var shell: (String, [String], [String: String], ComputerShell.Feed, FileHandle?, Int, TimeInterval, ((String) -> Void)?, () -> Bool)
        -> ComputerShell.Result = { ComputerShell.run($0, $1, environment: $2, feed: $3, into: $4, limit: $5, timeout: $6, line: $7, stop: $8) }
    var attach: (String, [String], [String: String]) throws -> ComputerLine = { try ComputerWire(tool: $0, args: $1, environment: $2) }

    /// Between two looks at whether the fence stands.
    var pause: () -> Void = { usleep(100_000) }

    var id: String { "apple" }
    var name: String { "Apple container" }

    @discardableResult
    private func container(_ args: [String], feed: ComputerShell.Feed = .nothing, into: FileHandle? = nil, limit: Int = 1 << 20,
                           timeout: TimeInterval = 60, line: ((String) -> Void)? = nil, stop: @escaping () -> Bool = { false }) -> ComputerShell.Result {
        shell(tool, args, ComputerShell.environment(), feed, into, limit, timeout, line, stop)
    }

    /// `system status` only asks; it starts nothing.
    var standing: ComputerStanding { container(["system", "status"], timeout: 5).ok ? .ready : .asleep }

    /// Without a kernel it would ask for one and download it: that is the person's.
    func wake() -> Bool { container(["system", "start", "--disable-kernel-install"], timeout: 60).ok }

    func has(image: String) -> Bool { container(["image", "inspect", image]).ok }

    func build(_ recipe: ComputerRecipe, line: @escaping (String) -> Void, stop: @escaping () -> Bool) throws {
        let r = container(["build", "--progress", "plain", "--label", ComputerSpec.label + "=1",
                           "--label", ComputerSpec.recipeLabel + "=" + recipe.version, "--tag", recipe.tag, recipe.folder.path],
                          timeout: 45 * 60, line: line, stop: stop)
        guard r.ok else { throw ComputerTrouble(r.timedOut ? "It took too long to build" : "It could not be built: " + String(r.complaint.prefix(160))) }
    }

    /// By name: its list takes no label.
    func drop(imagesBut keep: String?) {
        let names = String(decoding: container(["image", "list", "--quiet"]).out, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        for n in names where n.split(separator: "/").last?.hasPrefix(ComputerRecipe.repository + ":") == true && !(keep.map(n.hasSuffix) ?? false) {
            container(["image", "delete", n])
        }
    }

    static func arguments(_ s: ComputerSpec, rules: String) -> [String] {
        ["run", "--rm", "--detach", "--init", "--name", s.name,
         "--label", ComputerSpec.label + "=1", "--label", ComputerSpec.ownerLabel + "=" + s.owner,
         "--cpus", "\(s.cpus)", "--memory", s.memory.uppercased(), "--read-only",
         "--tmpfs", "/tmp", "--tmpfs", "/home/computer", "--shm-size", "512M",
         "--ulimit", "nproc=\(s.processes):\(s.processes)",
         "--cap-drop", "ALL"] + ["NET_ADMIN", "SETPCAP", "SETUID", "SETGID", "CHOWN"].flatMap { ["--cap-add", $0] }
            + ["--dns", resolver, "--user", "0:0", "--env", "FENCE=" + rules,
               "--entrypoint", "/usr/local/bin/computer-fence", s.image, "--then", "/bin/sleep", "14700"]
    }

    /// Named, because the rules are written before the machine is there to be asked for
    /// the one it was given.
    static let resolver = "1.1.1.1"

    static func desk(_ s: ComputerSpec) -> [String] {
        ["exec", "--interactive", "--user", "1000:1000", "--workdir", "/home/computer", s.name, "/usr/local/bin/computer-desk"]
    }

    func start(_ spec: ComputerSpec) throws -> ComputerLine {
        let rules = ComputerFence.rules(resolvers: [Self.resolver], nets: spec.nets)
        let r = container(Self.arguments(spec, rules: rules), timeout: 120)
        guard r.ok else { _ = remove(spec.name); throw ComputerTrouble("It did not start: " + String(r.complaint.prefix(160))) }
        // Its first process is `sleep` only once the fence stands; without one it ended.
        var fenced = false
        for _ in 0..<100 where !fenced {
            fenced = container(["exec", spec.name, "pgrep", "-x", "sleep"], timeout: 10).ok
            if !fenced { pause() }
        }
        guard fenced else {
            _ = remove(spec.name)
            throw ComputerTrouble("Your home network could not be closed to it, so it was not opened")
        }
        do {
            let line = try attach(tool, Self.desk(spec), ComputerShell.environment())
            guard line.here(within: 60) else { line.close(); throw ComputerTrouble("It did not start" + (line.complaint.isEmpty ? "" : ": " + line.complaint)) }
            return line
        } catch { _ = remove(spec.name); throw error }
    }

    func exec(_ name: String, _ argv: [String], feed: ComputerShell.Feed, into: FileHandle?, limit: Int, timeout: TimeInterval) -> ComputerShell.Result {
        container(["exec", "--interactive", "--user", "1000:1000", "--workdir", ComputerCopy.inside, name] + argv,
                  feed: feed, into: into, limit: limit, timeout: timeout)
    }

    func remove(_ name: String) -> Bool {
        container(["delete", "--force", name])
        return !names(["list", "--all", "--quiet"]).contains(name)
    }

    func letGo(_ name: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["delete", "--force", name]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    func leftovers(owner: String) -> [String] {
        names(["list", "--all", "--quiet", "--label", "\(ComputerSpec.ownerLabel)=\(owner)"])
    }

    private func names(_ args: [String]) -> [String] { container(args).outText.split(whereSeparator: \.isNewline).map(String.init) }
}

extension ComputerShell.Result {
    var outText: String { String(decoding: out, as: UTF8.self) }
}
