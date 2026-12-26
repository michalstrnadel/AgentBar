import Foundation
import Testing
@testable import AgentBar

/// Who used the processor, worked out from two made-up looks at the process table.
@Suite struct MachineLoadTests {
    typealias P = MachineLoad.Proc
    static let ms: UInt64 = 1_000_000, second: UInt64 = 1_000_000_000

    /// Two looks a second apart on a Mac with ten cores: 100 ms of processor time is 1%.
    private func look(_ at: Double, busy: Double, _ procs: [P], parents: [Int32: Int32]) -> MachineLoad.Look {
        .init(at: UInt64(at * 1e9), ticks: .init(busy: UInt64(busy * 10), total: UInt64(at * 1000)),
              procs: Dictionary(uniqueKeysWithValues: procs.map { ($0.pid, $0) }), parents: parents)
    }
    private func p(_ pid: Int32, _ name: String, _ used: UInt64, ended: UInt64 = 0, start: UInt64 = 1, kind: MachineLoad.Kind = .tool, memory: UInt64 = 0, cwd: String? = nil) -> P {
        P(pid: pid, start: start, name: name, kind: kind, used: used * Self.ms, ended: ended * Self.ms, memory: memory, cwd: cwd)
    }
    private func owner(_ id: String, _ pid: Int32, _ cwd: String = "", ts: Double = 1) -> MachineLoad.Owner {
        .init(id: id, pid: pid, cwd: cwd, ts: ts, name: "shop", agent: "claude", agentName: "Claude")
    }
    private func sum(_ r: MachineLoad.Result) -> Double {
        (r.agents + r.apps + [r.more].compactMap { $0 }).reduce(0) { $0 + $1.cpu } + r.rest
    }

    @Test func thePartsAddUpToTheWhole() throws {
        let parents: [Int32: Int32] = [10: 1, 11: 10, 12: 11, 20: 1, 21: 20, 30: 1, 40: 1]
        let a = look(10, busy: 0, [p(10, "claude", 0), p(11, "zsh", 0), p(12, "swift-build", 500), p(20, "Chrome", 0, kind: .app("Chrome")), p(21, "Helper", 0, kind: .app("Chrome")), p(30, "photoanalysisd", 0, kind: .system)], parents: parents)
        let b = look(11, busy: 60, [p(10, "claude", 100), p(11, "zsh", 0), p(12, "swift-build", 3_500), p(20, "Chrome", 200, kind: .app("Chrome"), memory: 5), p(21, "Helper", 300, kind: .app("Chrome"), memory: 7), p(30, "photoanalysisd", 400, kind: .system)], parents: parents)
        let r = try #require(MachineLoad.shares(from: a, to: b, owners: [owner("s", 10)], cores: 10))
        #expect(r.cpu == 60 && abs(sum(r) - 60) < 0.001)
        #expect(abs(r.agents[0].cpu - 31) < 0.001 && r.agents[0].session == "s")
        #expect(r.agents[0].parts?.map(\.name) == ["swift-build", "Claude", "zsh"])
        #expect(r.apps.map(\.name) == ["Chrome"] && abs(r.apps[0].cpu - 5) < 0.001 && r.apps[0].memory == 12)
        // What macOS did by itself is not an app, and neither is what nobody can see.
        #expect(abs(r.rest - 24) < 0.001)
    }

    @Test func thePartsAreNeverMoreThanTheWhole() throws {
        let a = look(10, busy: 0, [p(10, "claude", 0), p(20, "node", 0)], parents: [10: 1, 20: 1])
        let b = look(11, busy: 50, [p(10, "claude", 4_500), p(20, "node", 1_500)], parents: [10: 1, 20: 1])
        let r = try #require(MachineLoad.shares(from: a, to: b, owners: [owner("s", 10)], cores: 10))
        #expect(abs(sum(r) - 50) < 0.001 && r.rest < 0.001 && abs(r.agents[0].cpu - 37.5) < 0.001)
    }

    @Test func aProgramThatEndedCountsForWhoeverRanIt() throws {
        // The compiler (12) had used 700 ms, used 300 more and ended; another began and
        // ended unseen with 500. Their parent was told of both: 1,500 ms, 800 of them new.
        let parents: [Int32: Int32] = [10: 1, 11: 10, 12: 11]
        let a = look(10, busy: 0, [p(10, "claude", 0), p(11, "make", 100), p(12, "clang", 700)], parents: parents)
        let b = look(11, busy: 20, [p(10, "claude", 0), p(11, "make", 100, ended: 1_500)], parents: [10: 1, 11: 10])
        #expect(MachineLoad.spent(from: a, to: b)[11] == 800 * Self.ms)
        // Its parent went too: the one above was told of everything both had used.
        let c = look(11, busy: 20, [p(10, "claude", 0, ended: 1_600)], parents: [10: 1])
        #expect(MachineLoad.spent(from: a, to: c)[10] == 800 * Self.ms)
        // Nobody was told: nothing is made up, and nothing goes below nought.
        let d = look(11, busy: 20, [p(10, "claude", 50), p(11, "make", 100)], parents: [10: 1, 11: 10])
        #expect(MachineLoad.spent(from: a, to: d) == [10: 50 * Self.ms, 11: 0])
    }

    @Test func aPidUsedAgainIsAnotherProgram() {
        let a = look(10, busy: 0, [p(50, "clang", 9_000)], parents: [50: 1])
        // Begun after the first look: all it used is of now.
        let b = look(11, busy: 20, [p(50, "node", 200, start: 10 * Self.second + 5)], parents: [50: 1])
        #expect(MachineLoad.spent(from: a, to: b) == [50: 200 * Self.ms])
        // Running before, and not seen then: when it used what it used is not known.
        let c = look(11, busy: 20, [p(51, "node", 90_000, start: 7)], parents: [51: 1])
        #expect(MachineLoad.spent(from: a, to: c) == [:])
    }

    @Test func aServerLeftBehindBelongsToItsProject() throws {
        let parents: [Int32: Int32] = [10: 1, 60: 1, 61: 1, 70: 1, 71: 70]
        let l = [p(10, "claude", 0), p(60, "node", 0, cwd: "/w/shop/web"), p(61, "node", 0, cwd: "/elsewhere"),
                 p(70, "Terminal", 0, kind: .app("Terminal")), p(71, "vim", 0, cwd: "/w/shop")]
        let r = try #require(MachineLoad.shares(from: look(10, busy: 0, l, parents: parents), to: look(11, busy: 5, l, parents: parents), owners: [owner("s", 10, "/w/shop")], cores: 10))
        #expect(Set(r.agents[0].parts!.map(\.name)) == ["Claude", "node"])
        // What the person runs in their own terminal is theirs.
        #expect(Set(r.apps.map(\.name)) == ["node", "Terminal", "vim"])
    }

    @Test func oneProgramWithSeveralSessionsLeadsToNone() throws {
        let l = [p(10, "Codex", 0)]
        let r = try #require(MachineLoad.shares(from: look(10, busy: 0, l, parents: [10: 1]), to: look(11, busy: 5, l, parents: [10: 1]), owners: [owner("a", 10, ts: 1), owner("b", 10, ts: 2)], cores: 10))
        #expect(r.agents.count == 1 && r.agents[0].session == nil && r.agents[0].count == 2 && r.agents[0].name == "Claude")
    }

    @Test func theLongTailIsOneLine() throws {
        let l = (1 ... 20).map { p(Int32(100 + $0), "tool\($0)", 0) }, m = (1 ... 20).map { p(Int32(100 + $0), "tool\($0)", UInt64($0 * 10), memory: 1) }
        let r = try #require(MachineLoad.shares(from: look(10, busy: 0, l, parents: [:]), to: look(11, busy: 30, m, parents: [:]), owners: [], cores: 10))
        #expect(r.apps.count == 12 && r.apps[0].name == "tool20" && r.more?.count == 8 && r.more?.memory == 8 && abs(sum(r) - 30) < 0.001)
    }

    @Test func noTimeBetweenTwoLooksIsNoAnswer() {
        let a = look(10, busy: 0, [], parents: [:])
        #expect(MachineLoad.shares(from: a, to: a, owners: [], cores: 10) == nil)
    }

    @Test func programsAreCalledWhatPeopleCallThem() {
        func n(_ s: String) -> String { let x = MachineLoad.named(s); if case .app(let a) = x.kind { return a }; return x.kind == .system ? "macOS" : x.name }
        #expect(n("/Applications/Google Chrome.app/Contents/Frameworks/G.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper") == "Google Chrome")
        #expect(n("/Applications/Xcode.app/Contents/Developer/Toolchains/X.xctoolchain/usr/bin/swift-frontend") == "swift-frontend")
        #expect(n("/Applications/Xcode.app/Contents/MacOS/Xcode") == "Xcode")
        #expect(n("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator") == "Simulator")
        #expect(n("/Library/Developer/CoreSimulator/Volumes/iOS_23/x.simruntime/Contents/Resources/RuntimeRoot/usr/libexec/backboardd") == "Simulator")
        #expect(n("/Users/x/.local/share/claude/versions/2.1.330") == "claude" && n("/opt/homebrew/bin/node") == "node" && n("") == "Unknown")
        #expect(n("/usr/libexec/rapportd") == "macOS" && n("/usr/bin/python3") == "python3")
    }

    // MARK: - The wire

    @Test func anOlderMacAndAnOlderPhoneStillUnderstand() throws {
        var m = try #require(JSONSerialization.jsonObject(with: LinkProtocol.encode(LinkMac(cpu: 3, details: true))) as? [String: Any])
        #expect(m.removeValue(forKey: "details") != nil)
        let old = LinkProtocol.decode(LinkMac.self, try JSONSerialization.data(withJSONObject: m))
        #expect(old?.cpu == 3 && old?.details == nil)
        // A word one side does not know is no message to it, and nothing breaks.
        #expect(LinkProtocol.decode(PhoneMessage.self, Data(#"{"wantTomorrow":{"since":1}}"#.utf8)) == nil)
        let all = LinkMachine(ts: 1, cores: 10, cpu: 60, agents: [.init(id: "s", session: "s", name: "shop", agent: "claude", cpu: 40, memory: 1e9, parts: [.init(name: "node", cpu: 39)])],
                              more: .init(id: "more", name: "", cpu: 1, count: 4), rest: 19, course: [.init(t: 1, cpu: 2)], memory: .init(size: 2, used: 1, pressure: .high), power: .init(seconds: 60), heat: .warm)
        #expect(LinkProtocol.decode(MacMessage.self, LinkProtocol.encode(MacMessage.machine(all))) == .machine(all))
        #expect(LinkProtocol.decode(PhoneMessage.self, LinkProtocol.encode(PhoneMessage.wantMachine(since: nil))) == .wantMachine(since: nil))
    }

    @Test func onlyTheMinutesThePhoneLacksAreSent() {
        let c = MacCourse()
        // The first reading only begins a minute.
        for i in 0 ... 200 { c.add(.init(busy: UInt64(i * 30), total: UInt64(i * 100)), at: Double(i * 60)) }
        #expect(c.moments.count == 180 && c.moments.allSatisfy { $0.cpu == 30 } && c.moments.last?.t == 12_000)
        #expect(c.after(nil).count == 180 && c.after(11_940).map(\.t) == [12_000] && c.after(12_000).isEmpty)
        c.stop()
        #expect(c.moments.isEmpty)
    }

    @Test func powerAsMacOSTellsIt() {
        let empty = MachineReader.power(from: ["Power Source State": "Battery Power", "Is Charging": false, "Time to Empty": 95, "Time to Full Charge": 0])
        #expect(empty.onBattery && empty.seconds == 5_700)
        let fills = MachineReader.power(from: ["Power Source State": "AC Power", "Is Charging": true, "Time to Empty": 0, "Time to Full Charge": -1])
        #expect(!fills.onBattery && fills.charging && fills.seconds == nil)
        // Held at 80%: on the cable, and waiting for nothing.
        #expect(MachineReader.power(from: ["Power Source State": "AC Power", "Is Charging": false, "Time to Full Charge": 40]).seconds == nil)
        #expect(MachineReader.pressure(2) == .high && MachineReader.pressure(3) == nil)
    }

    // MARK: - On this Mac

    @Test func whatAProgramWasStartedWithStaysHere() throws {
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "sleep 20; : token-12345"]
        try sh.run()
        defer { sh.terminate(); sh.waitUntilExit() }
        let m = try #require(MachineReader().read(owners: [owner("s", sh.processIdentifier)]))
        let said = String(decoding: LinkProtocol.encode(MacMessage.machine(m)), as: UTF8.self)
        #expect(m.agents.first?.parts?.contains { $0.name == "sleep" } == true && !said.contains("token-12345") && !said.contains(NSHomeDirectory()))
    }

    /// A shell that runs short programs one after another: they are gone by the second look,
    /// and what they used is still found.
    @Test func whatEndedUnseenIsFoundOnARealMac() throws {
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "while :; do /usr/bin/awk 'BEGIN{for(i=0;i<300000;i++)x+=i}'; done"]
        try sh.run()
        defer { sh.terminate(); sh.waitUntilExit() }
        let r = MachineReader(), a = try #require(r.look())
        usleep(1_500_000)
        let b = try #require(r.look()), t = Double(MachineLoad.spent(from: a, to: b)[sh.processIdentifier] ?? 0) / 1e9
        #expect(b.procs[sh.processIdentifier]?.name == "sh" || b.procs[sh.processIdentifier]?.name == "bash")
        // Close to the whole second and a half on a quiet Mac; a loaded one gives it less.
        #expect(t > 0.05 && t < 2, "\(t)")
    }

    /// A shell becomes another program under the same pid: it is called what it is now.
    @Test func aShellThatTurnedIntoSomethingElseHasItsName() throws {
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "read x; exec sleep 20"]
        let go = Pipe()
        sh.standardInput = go
        try sh.run()
        defer { sh.terminate(); sh.waitUntilExit() }
        usleep(300_000)
        let r = MachineReader()
        #expect(["sh", "bash", "zsh", "dash"].contains(r.look()?.procs[sh.processIdentifier]?.name))
        try go.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        usleep(500_000)
        #expect(r.look()?.procs[sh.processIdentifier]?.name == "sleep")
    }

    /// With `MACHINE_COST=1`: what is said of this Mac, and what the measuring takes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACHINE_COST"] != nil)) func cost() throws {
        let r = MachineReader(), store = ProcessInfo.processInfo.environment["MACHINE_PIDS"]?.split(separator: ",").compactMap { Int32($0) } ?? []
        let owners = store.map { owner("p\($0)", $0) }
        func used() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1000 + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1000 }
        let first = used(); _ = r.look(); print("first look: \(used() - first) ms")
        _ = r.read(owners: owners)
        var all: [Double] = []
        for _ in 0 ..< 20 { usleep(200_000); let u = used(); _ = r.read(owners: owners); all.append(used() - u) }
        print("a reading: \(all.sorted()[10]) ms in the middle, \(all.max()!) at most")
        usleep(5_000_000)
        let m = try #require(r.read(owners: owners)), d = LinkProtocol.encode(MacMessage.machine(m))
        print("bytes: \(d.count)")
        print("cpu \(m.cpu ?? -1) rest \(m.rest ?? -1) memory \(m.memory as Any) power \(m.power as Any) heat \(m.heat as Any) backups \(m.backups as Any)")
        for t in m.agents + m.apps + [m.more].compactMap({ $0 }) { print(String(format: "%6.2f%% %8.0f MB  %@ %@", t.cpu, (t.memory ?? 0) / 1e6, t.name, (t.parts ?? []).map { "\($0.name) \(($0.cpu * 10).rounded() / 10)" }.joined(separator: ", "))) }
    }
}
