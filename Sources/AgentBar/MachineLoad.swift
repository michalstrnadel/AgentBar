import Foundation

/// Who used the processor between two looks at the process table, by agent session and by
/// app. Pure: the looks come in as values, so the tests can make up their own processes.
///
/// One scale: a share of the whole Mac, so that a program busy on two of ten cores says 20%
/// and not 200%, and all of them with `rest` add up to how busy the Mac was.
enum MachineLoad {
    /// Who a process belongs to when no session has it.
    enum Kind: Equatable {
        case app(String)
        /// A program on its own, by its name.
        case tool
        /// A part of macOS nobody opened. It is counted with the rest.
        case system
    }

    struct Proc: Equatable {
        let pid: Int32
        /// When it began. A pid is used again; the two together are not.
        let start: UInt64
        let name: String
        var kind = Kind.tool
        /// Processor time so far, its own and that of the children it has seen end.
        var used: UInt64
        var ended: UInt64 = 0
        var memory: UInt64 = 0
        /// Where it runs; only of what could be an agent's detached server.
        var cwd: String?
        var total: UInt64 { used + ended }
    }

    struct Look {
        /// Nanoseconds the Mac was awake, on the clock `Proc.start` is on.
        var at: UInt64
        var ticks: CPULoad.Ticks
        /// The person's own processes; nobody else's can be read.
        var procs: [Int32: Proc]
        /// The parent of every process.
        var parents: [Int32: Int32]
    }

    struct Owner {
        let id: String, pid: Int32, cwd: String, ts: TimeInterval
        let name: String, agent: String, agentName: String
        var port: AgentPorts.Owner { .init(id: id, pid: pid, cwd: cwd, ts: ts) }
    }

    struct Result: Equatable {
        var cpu: Double
        var agents: [LinkMachine.Taker], apps: [LinkMachine.Taker]
        var more: LinkMachine.Taker?
        var rest: Double
    }

    /// Processor time each process used between the looks. A compiler that began and ended
    /// in between was never seen, but its parent was told what it took when it ended, so a
    /// build's hundred short programs still count for whoever runs the build.
    static func spent(from a: Look, to b: Look) -> [Int32: UInt64] {
        func same(_ p: Proc) -> Bool { b.procs[p.pid]?.start == p.start }
        var own: [Int32: UInt64] = [:], ended: [Int32: UInt64] = [:]
        for p in b.procs.values {
            if let was = a.procs[p.pid], was.start == p.start {
                own[p.pid] = p.used - min(p.used, was.used)
                ended[p.pid] = p.ended - min(p.ended, was.ended)
            } else if p.start >= a.at {
                own[p.pid] = p.used
                ended[p.pid] = p.ended
            }
        }
        // What a child had used before the first look came to its parent with the rest of it.
        for p in a.procs.values where !same(p) {
            guard let heir = ProcessAncestry.chain(from: p.pid, parent: { a.parents[$0] }).dropFirst()
                .first(where: { a.procs[$0].map(same) ?? false }) else { continue }
            ended[heir]! -= min(ended[heir]!, p.total)
        }
        return own.merging(ended) { $0 + $1 }
    }

    /// - `most`: how many apps are named; the others are one line.
    static func shares(from a: Look, to b: Look, owners: [Owner], cores: Int, most: Int = 12) -> Result? {
        guard b.at > a.at, let cpu = CPULoad.percent(from: a.ticks, to: b.ticks) else { return nil }
        let whole = Double(b.at - a.at) * Double(max(1, cores)) / 100
        var time = spent(from: a, to: b).mapValues { Double($0) / whole }
        // The two clocks are read a moment apart: the parts are never more than the whole.
        let sum = time.values.reduce(0, +)
        if sum > cpu { time = time.mapValues { $0 * cpu / sum } }

        let ports = owners.map(\.port), byPid = Dictionary(ports.filter { $0.pid > 0 }.map { ($0.pid, $0) }, uniquingKeysWith: { x, y in x.ts >= y.ts ? x : y })
        var agents: [String: [Proc]] = [:], apps: [String: [Proc]] = [:], rest = cpu
        for p in b.procs.values {
            let line = ProcessAncestry.chain(from: p.pid) { b.parents[$0] }
            let detached = { !line.contains { if case .app = b.procs[$0]?.kind { true } else { false } } }
            if let o = line.lazy.compactMap({ byPid[$0] }).first
                ?? (p.kind == .tool && detached() ? AgentPorts.byDirectory(p.cwd, owners: ports) : nil) {
                agents[o.id, default: []].append(p)
            } else if case .app(let name) = p.kind { apps[name, default: []].append(p) }
            else if p.kind == .tool { apps[p.name, default: []].append(p) }
            else { continue }
            rest -= time[p.pid] ?? 0
        }
        func taker(_ id: String, _ name: String, _ l: [Proc]) -> LinkMachine.Taker {
            .init(id: id, name: name, cpu: l.reduce(0) { $0 + (time[$1.pid] ?? 0) }, memory: l.reduce(0) { $0 + Double($1.memory) })
        }
        let sessions = owners.compactMap { o -> LinkMachine.Taker? in
            guard let l = agents[o.id] else { return nil }
            var t = taker(o.id, o.name, l)
            t.session = o.id; t.agent = o.agent
            let parts = Dictionary(grouping: l) { $0.pid == o.pid ? o.agentName : $0.name }
                .map { n, l in LinkMachine.Part(name: n, cpu: l.reduce(0) { $0 + (time[$1.pid] ?? 0) }) }
            t.parts = Array(parts.sorted { ($0.cpu, $1.name) > ($1.cpu, $0.name) }.prefix(4))
            // One program that several sessions live in: which of them it works for is not known.
            let together = owners.filter { $0.pid > 0 && $0.pid == o.pid }.count
            if together > 1 { t.session = nil; t.name = o.agentName; t.count = together }
            return t
        }
        let others = apps.map { taker("app:" + $0, $0, $1) }.sorted(by: before)
        var more: LinkMachine.Taker?
        if others.count > most {
            let l = others.dropFirst(most)
            more = .init(id: "more", name: "", cpu: l.reduce(0) { $0 + $1.cpu }, memory: l.reduce(0) { $0 + ($1.memory ?? 0) }, count: l.count)
        }
        return Result(cpu: cpu, agents: sessions.sorted(by: before), apps: Array(others.prefix(most)), more: more, rest: max(0, rest))
    }

    /// The busiest first, as the phone writes it, to the tenth; among the same, the largest.
    static func before(_ a: LinkMachine.Taker, _ b: LinkMachine.Taker) -> Bool {
        let x = (a.cpu * 10).rounded(), y = (b.cpu * 10).rounded()
        return x != y ? x > y : (a.memory ?? 0) != (b.memory ?? 0) ? (a.memory ?? 0) > (b.memory ?? 0) : a.id < b.id
    }

    // MARK: - Names

    /// What a program is called and whose it is, from where it lies on the disk. The path
    /// itself goes no further than this.
    static func named(_ path: String) -> (name: String, kind: Kind) {
        let parts = path.split(separator: "/").map(String.init)
        // Some install each version under its number: `claude/versions/2.1.330`.
        let name = parts.last { $0 != "versions" && $0.contains(where: \.isLetter) } ?? "Unknown"
        if path.contains("/CoreSimulator") || path.contains(".simruntime/") { return (name, .app("Simulator")) }
        if name.hasPrefix("com.apple.WebKit") { return (name, .app("Safari and web views")) }
        if name.hasPrefix("com.apple.Virtualization") { return (name, .app("Virtual machines")) }
        // The compilers lie inside Xcode and are not it.
        let from = parts.firstIndex(of: "Developer").map { $0 + 1 } ?? 0
        if let app = parts[from...].first(where: { $0.hasSuffix(".app") }) { return (name, .app(String(app.dropLast(4)))) }
        if from == 0, ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"].contains(where: path.hasPrefix) { return (name, .system) }
        return (name, .tool)
    }
}
