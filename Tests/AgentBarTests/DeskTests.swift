import Foundation
import Testing
@testable import AgentBar

/// Desks, with the real helper process and harmless programs in it. Everything lives in
/// a folder of its own, and no window opens: `Desks.terminal` is replaced.
@Suite(.serialized) @MainActor
struct DeskTests {
    /// Short, because a unix socket's path has to be.
    final class Place {
        let url = URL(fileURLWithPath: "/tmp/ab-desk-\(UUID().uuidString.prefix(6))")
        let desks: Desks
        init() {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            desks = Place.app(url)
        }
        static let binary = Bundle(for: Place.self).bundleURL.deletingLastPathComponent().appendingPathComponent("AgentBar").path
        static func app(_ url: URL) -> Desks {
            let d = Desks(folder: DeskFolder(url: url.appendingPathComponent("desks")), binary: binary)
            d.terminal = { _, _ in .failure(.init(why: "not in a test")) }
            d.sessions = { [] }
            return d
        }
        deinit {
            for r in DeskFolder(url: url.appendingPathComponent("desks")).records() where r.exited == nil {
                if DeskProcess.isAlive(r.pid, start: r.pidStart) { kill(r.pid, SIGKILL) }
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Generous: the machine that runs this may be doing much else.
    private func until(_ s: Double = 60, _ what: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if what() { return true }; try? await Task.sleep(nanoseconds: 50_000_000) }
        return what()
    }

    private func open(_ p: Place, _ argv: [String], cwd: String? = nil, lane: Bool = false, desks: Desks? = nil) async throws -> Desks.Desk {
        let cwd = cwd ?? p.url.path
        let r: Result<Desks.Desk, Desks.Refusal> = await withCheckedContinuation { c in
            (desks ?? p.desks).open({ .success(.init(agent: .byID("claude"), cwd: cwd, project: "shop", argv: argv, lane: lane)) },
                                    done: { c.resume(returning: $0) })
        }
        return try r.get()
    }

    private final class Watcher { var last: LinkScreen? }
    private func watch(_ d: Desks.Desk, _ desks: Desks) -> Watcher {
        let w = Watcher()
        desks.follow(d.id, for: w) { [weak w] s in w?.last = s }
        return w
    }
    private func lines(_ s: LinkScreen?) -> [String] { s?.lines.map { $0.map(\.t).joined() } ?? [] }
    private func typed(_ desks: Desks, _ d: Desks.Desk, _ t: String, _ k: LinkKey?, sure: Bool = false) async -> Bool {
        await withCheckedContinuation { c in desks.type(d, text: t, key: k, sure: sure) { c.resume(returning: $0) } }
    }

    @Test func aProgramRunsIsTypedAtAndEnds() async throws {
        let p = Place()
        let d = try await open(p, ["/bin/sh", "-c", "tty; stty size; echo $TERM $TERM_PROGRAM; read a; echo got $a; exit 7"])
        #expect(d.record.host != getpid() && d.record.pid > 0)
        let w = watch(d, p.desks)
        #expect(await until { lines(w.last).contains("xterm-256color AgentBar") })
        #expect(lines(w.last).contains { $0.hasPrefix("/dev/ttys") })
        #expect(lines(w.last).contains("40 60"))
        #expect(await typed(p.desks, d, "hello", .enter))
        #expect(await until { d.record.exited != nil })
        #expect(d.record.exited == 7)
        #expect(lines(d.screen).contains("got hello"))
        let host = d.record.host
        #expect(await until { DeskProcess.row(of: host) == nil })
        // What was on the screen is in no file of its.
        let kept = try FileManager.default.contentsOfDirectory(atPath: p.desks.folder.url.path)
        #expect(kept.sorted() == [DeskFolder.tool, d.id + ".json"].sorted())
        let text = try String(contentsOf: p.desks.folder.record(d.id), encoding: .utf8)
        #expect(!text.contains("hello") && !text.contains("stty"))
    }

    @Test func filesAreOnlyMine() async throws {
        let p = Place()
        let d = try await open(p, ["/bin/cat"])
        func mode(_ path: String) -> Int { (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? 0 }
        #expect(mode(p.desks.folder.url.path) == 0o700)
        #expect(mode(p.desks.folder.record(d.id).path) == 0o600)
        #expect(mode(p.desks.folder.socket(d.id)) == 0o600)
        // Not under the app's name: hooks take a process called that for the app itself.
        func called(_ name: String) -> Set<String> {
            Set((WorkDiff.run("/usr/bin/pgrep", ["-x", name], in: "/", timeout: 30) ?? "").split(separator: "\n").map(String.init))
        }
        #expect(called(DeskFolder.tool).contains("\(d.record.host)"))
        #expect(!called("AgentBar").contains("\(d.record.host)"))
        p.desks.end(d)
        #expect(await until { d.record.exited != nil })
    }

    @Test func whatWaitsToBeTypedCanBeCalledOff() async throws {
        let p = Place()
        // Shows nothing of what is typed, so a prompt's Return is held back.
        let d = try await open(p, ["/bin/sh", "-c", "stty -echo; echo ready; while read a; do echo \"got $a\"; done"])
        let w = watch(d, p.desks)
        #expect(await until { lines(w.last).contains("ready") })
        // In this order, which two tasks started at once would not promise: the second waits
        // behind the first, and alone it would be typed right away.
        var took: [Bool] = []
        p.desks.type(d, text: "one", key: .enter, sure: true) { took.append($0) }
        p.desks.type(d, text: "two", key: .enter) { took.append($0) }
        try await Task.sleep(for: .milliseconds(300))
        p.desks.hush(d)
        #expect(await until { took.count == 2 })
        #expect(took == [false, false])
        // The line it left is still there to be sent, by somebody who presses Return now.
        #expect(await typed(p.desks, d, "", .enter))
        #expect(await until { lines(w.last).contains { $0.hasPrefix("got") } })
        #expect(!lines(w.last).contains { $0.contains("two") })
    }

    @Test func itOutlivesTheApp() async throws {
        let p = Place()
        let id: String, host: Int32
        do {
            let app = Place.app(p.url)
            let d = try await open(p, ["/bin/sh", "-c", "echo still here; exec /bin/cat"], desks: app)
            let w = watch(d, app)
            #expect(await until { lines(w.last).contains("still here") })
            (id, host) = (d.id, d.record.host)
        }
        // A session of its own, so nothing that happens to the app's reaches it.
        #expect(getsid(host) == host)
        let again = Place.app(p.url)
        again.start()
        let d = try #require(again.find(id))
        #expect(d.isRunning)
        let w = watch(d, again)
        #expect(await until { lines(w.last).contains("still here") })
        again.end(d)
        #expect(await until { d.record.exited != nil })
    }

    @Test func endingTakesTheFamilyAlong() async throws {
        let p = Place()
        // One child on the terminal that will not hear a hang-up, one in a session of its own.
        let script = "trap '' HUP TERM; /bin/sleep 901 & "
            + "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); exec \"/bin/sleep\", \"903\"' & echo ready; while :; do /bin/sleep 1; done"
        let d = try await open(p, ["/bin/sh", "-c", script])
        let w = watch(d, p.desks)
        #expect(await until { lines(w.last).contains("ready") })
        var family: [DeskProcess.Row] = []
        #expect(await until { family = DeskProcess.family(of: d.record.pid, tty: nil, in: DeskProcess.table()); return family.count >= 3 })
        let host = d.record.host
        p.desks.end(d)
        #expect(await until { d.record.exited != nil && DeskProcess.row(of: host) == nil })
        #expect(await until { !family.contains { DeskProcess.isAlive($0.pid, start: $0.start) } })
    }

    @Test func aKilledHostIsCleanedUp() async throws {
        let p = Place()
        let deaf = ["/bin/sh", "-c", "trap '' HUP; echo up; while :; do /bin/sleep 1; done"]
        // While the app looks on, the agent goes with its desk.
        let seen = try await open(p, deaf)
        let w = watch(seen, p.desks)
        #expect(await until { lines(w.last).contains("up") })
        kill(seen.record.host, SIGKILL)
        #expect(await until { seen.record.exited == 137 })
        #expect(await until { !DeskProcess.isAlive(seen.record.pid, start: seen.record.pidStart) })
        // While it does not, the next launch finds it.
        var r: DeskRecord
        do {
            let app = Place.app(p.url)
            let d = try await open(p, deaf, desks: app)
            let v = watch(d, app)
            #expect(await until { lines(v.last).contains("up") })
            r = d.record
        }
        kill(r.host, SIGKILL)
        #expect(await until { DeskProcess.row(of: r.host) == nil })
        #expect(DeskProcess.isAlive(r.pid, start: r.pidStart))
        let again = Place.app(p.url)
        again.start()
        #expect(again.find(r.id)?.record.exited == 137)
        #expect(await until { !DeskProcess.isAlive(r.pid, start: r.pidStart) })
        // And one from long ago is forgotten.
        r.exited = 0; r.endedAt = 1
        p.desks.folder.save(r)
        let later = Place.app(p.url)
        later.start()
        #expect(later.find(r.id) == nil && p.desks.folder.load(r.id) == nil)
    }

    @Test func aPromptWaitsUntilItIsSeen() async throws {
        let p = Place()
        // One that shows what is typed, and one that hides it, as a question would.
        let shows = try await open(p, ["/bin/sh", "-c", "echo ready; read a; echo \"[$a]\"; /bin/sleep 600"])
        let w = watch(shows, p.desks)
        #expect(await until { lines(w.last).contains("ready") })
        #expect(await typed(p.desks, shows, "add the tests", .enter, sure: true))
        #expect(await until { lines(w.last).contains("[add the tests]") })
        let hides = try await open(p, ["/bin/sh", "-c", "stty -echo; echo ready; read a; echo \"[$a]\"; /bin/sleep 600"])
        let v = watch(hides, p.desks)
        #expect(await until { lines(v.last).contains("ready") })
        #expect(await typed(p.desks, hides, "add the tests", .enter, sure: true) == false)
        #expect(!lines(v.last).contains("[add the tests]"))
        for d in [shows, hides] { p.desks.end(d) }
        #expect(await until { shows.record.exited != nil && hides.record.exited != nil })
    }

    @Test func aPasteIsOnePiece() async throws {
        let p = Place()
        let d = try await open(p, ["/bin/sh", "-c", "stty raw -echo; printf '\\033[?2004hon\\r\\n'; /bin/dd bs=1 count=25 2>/dev/null | /usr/bin/xxd -p -c 60; stty sane; /bin/sleep 600"])
        let w = watch(d, p.desks)
        #expect(await until { lines(w.last).contains("on") })
        #expect(await typed(p.desks, d, "one\ntwo", .enter))
        #expect(await typed(p.desks, d, "12345", nil))
        let hex = Data("\u{1B}[200~one\ntwo\u{1B}[201~\r12345".utf8).map { String(format: "%02x", $0) }.joined()
        #expect(await until { lines(w.last).contains { $0.contains(hex) } })
        p.desks.end(d)
        #expect(await until { d.record.exited != nil })
    }

    @Test func attachedTerminalGetsTheBytesAndSetsTheSize() async throws {
        let p = Place()
        let d = try await open(p, ["/bin/sh", "-c", "echo before; while read a; do stty size; done"])
        let w = watch(d, p.desks)
        #expect(await until { lines(w.last).contains("before") })
        // `agentbar-desk attach` in a pseudo-terminal, as a window on the Mac would run it.
        let t = try #require(DeskProcess.onTerminal([p.desks.folder.link.path, "attach", d.id], cwd: "/", env: ["TERM_PROGRAM": "Apple_Terminal"],
                                                    cols: 100, rows: 30))
        let mine = TerminalEmulator(cols: 100, rows: 30)
        func pump(_ what: () -> Bool) async -> Bool {
            await until { if let o = DeskIO.read(t.master) { mine.feed(o) }; return what() }
        }
        #expect(await pump { mine.grid.lines.contains { $0.text == "before" } })
        #expect(await until { d.status.shownBy == t.pid && d.status.shownIn == "Apple_Terminal" })
        var keys = Data("\r".utf8)
        #expect(DeskIO.write(t.master, &keys))
        #expect(await pump { mine.grid.lines.contains { $0.text == "30 100" } })
        #expect(await until { w.last?.cols == 100 })
        keys = Data([0x1D])
        #expect(DeskIO.write(t.master, &keys))
        #expect(await pump { (mine.grid.lines + mine.scrollback).contains { $0.text.hasPrefix("It keeps running") } })
        var s: Int32 = 0
        #expect(await until { waitpid(t.pid, &s, WNOHANG) == t.pid })
        close(t.master)
        // The window is gone and the desk is a phone's size again.
        #expect(await until { w.last?.cols == 60 && d.status.shownBy == nil })
        #expect(d.isRunning)
        p.desks.end(d)
        #expect(await until { d.record.exited != nil })
    }

    @Test func limits() async throws {
        let p = Place()
        var all: [Desks.Desk] = []
        for _ in 0..<Desks.limit { all.append(try await open(p, ["/bin/cat"])) }
        await #expect(throws: Desks.Refusal.self) { try await open(p, ["/bin/cat"]) }
        all.forEach(p.desks.end)
        #expect(await until(120) { all.allSatisfy { !$0.isRunning } })
        // An ended one goes from the list when it is ended again.
        p.desks.end(all[0])
        #expect(p.desks.find(all[0].id) == nil && p.desks.folder.load(all[0].id) == nil)
        #expect(!DeskFolder.safe("../../ab") && !DeskFolder.safe("ABCDEFGH") && DeskFolder.safe(DeskFolder.newID()))
    }

    @Test func whatIsTypedIsOnlyText() {
        #expect(DeskKeys.clean("a\u{1B}[201~\rb\u{3}\tc\u{202E}\u{7F}") == "a[201~\nb    c")
        #expect(DeskKeys.clean(String(repeating: "x", count: DeskKeys.limit + 1)) == nil)
        #expect(DeskKeys.bytes(.up, application: true) == Array("\u{1B}OA".utf8))
        #expect(DeskKeys.bytes("a\nb", paste: false) == Array("a\rb".utf8))
        #expect(DeskAttach.detach(in: Data("ab\u{1D}".utf8)) == 2)
        #expect(DeskAttach.detach(in: Data("\u{1B}[93;5u".utf8)) == 0)
        #expect(DeskAttach.detach(in: Data("plain".utf8)) == nil)
        #expect(DeskKeys.seen("add the tests", on: "│ > add the │\n│ tests     │") == 1)
        #expect(DeskKeys.seen("long", on: "> [Pasted text #1 +12 lines]") == 1)
    }

    @Test func theEnvironmentIsATerminals() {
        let e = DeskProcess.environment(["PATH": "/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "TERM": "dumb", "AGENTBAR_HOME": "/x", "TMUX": "1"])
        #expect(e == ["PATH": "/bin", "AGENTBAR_HOME": "/x", "TERM": "xterm-256color", "COLORTERM": "truecolor",
                      "TERM_PROGRAM": "AgentBar", "LANG": "en_US.UTF-8"])
        #expect(DeskProcess.shell(argv: ["/x/claude", "it's"], cwd: "/a b", shell: "/bin/zsh")
                == ["/bin/zsh", "-l", "-i", "-c", "cd '/a b' && exec '/x/claude' 'it'\\''s'"])
        #expect(DeskProcess.shell(argv: ["x"], cwd: "/", shell: "/bin/tcsh")[0] == "/bin/zsh")
    }

    // MARK: - Through the hub

    /// A script stands in for an agent, and a row names its process as a hook would.
    @Test func fromThePhone() async throws {
        let p = Place()
        let repo = p.url.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        // A repository with one commit in it, made from plumbing.
        #expect(WorkDiff.git(["init", "-q"], in: repo.path) != nil)
        try Data().write(to: repo.appendingPathComponent("a.txt"))
        #expect(WorkDiff.git(["add", "a.txt"], in: repo.path) != nil)
        let tree = try #require(WorkDiff.git(["write-tree"], in: repo.path)).trimmingCharacters(in: .whitespacesAndNewlines)
        let first = try #require(WorkDiff.git(["-c", "user.name=t", "-c", "user.email=t@t", "commit-tree", tree, "-m", "first"], in: repo.path))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(WorkDiff.git(["update-ref", "HEAD", first], in: repo.path) != nil)
        let script = p.url.appendingPathComponent("agent.sh")
        try "#!/bin/sh\necho \"agent in $(pwd)\"\nwhile read a; do echo \"you said $a\"; done\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        let d = try await open(p, [script.path], cwd: repo.path, lane: true)
        #expect(d.record.lane == "lane/claude-" + d.id.prefix(6))
        #expect(d.record.cwd.contains("/shop-lanes/claude-"))
        let w = watch(d, p.desks)
        #expect(await until { lines(w.last).joined().contains("shop-lanes") })

        func row(_ state: String, id: String = "s1", pid: Int32) throws -> Session {
            let url = p.url.appendingPathComponent(id + ".json")
            try JSONSerialization.data(withJSONObject: ["agent": "codex", "state": state, "cwd": d.record.cwd, "pid": Int(pid),
                                                        "ts": Date().timeIntervalSince1970]).write(to: url)
            return try #require(Session(fileURL: url))
        }
        let mine = try row("tool", pid: d.record.pid), other = try row("tool", id: "s2", pid: getpid())
        p.desks.observe([mine, other], [])
        #expect(p.desks.desk(of: mine) === d && p.desks.desk(of: other) == nil)
        var snap = LinkSnapshot()
        snap.sessions = [PhoneSnapshot.session(mine, promptBlock: nil), PhoneSnapshot.session(other, promptBlock: nil)]
        p.desks.annotate(&snap)
        #expect(snap.sessions.map(\.desk) == [d.id, nil] && snap.desks.first?.session == "s1")

        var rows: [[String: Any]] = []
        func send(_ a: LinkAction, prompts: Bool = true, paused: Bool = false) async -> (Bool, String) {
            await withCheckedContinuation { c in
                DeskHub.perform(a, id: "x", desks: p.desks, sessions: [mine], prompts: prompts, paused: paused,
                                record: { f, _ in rows.append(f) }) { c.resume(returning: ($0, $1)) }
            }
        }
        #expect(await send(.type(desk: d.id, text: "hi", key: .enter), prompts: false).0 == false)
        #expect(await send(.type(desk: d.id, text: "hi", key: .enter), paused: true) == (false, DeskHub.stopped))
        #expect(await send(.type(desk: "zzzzzzzz", text: "hi", key: .enter)).0 == false)
        #expect(await send(.start(agent: "claude", project: "x", text: "hi", how: .init()), paused: true) == (false, DeskHub.stopped))
        #expect(await send(.start(agent: "claude", project: "x", text: "/clear", how: .init())).0 == false)
        #expect(await send(.start(agent: "claude", project: "/etc", text: "hi", how: .init())) == (false, "That folder is not there any more"))
        for shell in ["!ls", "  !ls", "!\u{FE0F}ls"] { #expect(await send(.type(desk: d.id, text: shell, key: .enter)).0 == false) }
        #expect(PhonePrompts.clean("!\u{FE0F}ls") == nil && PhonePrompts.clean("/\u{FE0F}x") == nil)
        #expect(rows.isEmpty)
        #expect(await send(.type(desk: d.id, text: "hi", key: .enter)).0)
        #expect(await until { lines(w.last).contains("you said hi") })
        #expect(rows.count == 1 && rows[0]["text"] as? String == "hi" && rows[0]["session"] as? String == "s1")

        // A prompt to the row goes to its desk, whichever agent it is.
        #expect(DeskHub.block(for: mine, paused: false) == nil)
        #expect(DeskHub.block(for: try row("permission", pid: d.record.pid), paused: false) != nil)
        let took: Bool = await withCheckedContinuation { c in
            if !DeskHub.prompt("run the tests", session: "s1", desks: p.desks, done: { c.resume(returning: $0) }) { c.resume(returning: false) }
        }
        #expect(took)
        #expect(await until { lines(w.last).contains("you said run the tests") })
        #expect(!DeskHub.prompt("no", session: "s2", desks: p.desks) { _ in })

        // Something waits that no phone may allow: Return may not say yes to it either,
        // also after the hook has handed it back to the terminal.
        let waits = try row("permission", pid: d.record.pid)
        let file = p.url.appendingPathComponent("r.json")
        try JSONSerialization.data(withJSONObject: ["sessionId": "s1", "agent": "claude", "toolName": "Bash", "display": "rm", "cwd": d.record.cwd,
                                                    "ts": Date().timeIntervalSince1970, "pid": Int(d.record.pid),
                                                    "context": ["kind": "bash", "command": "sudo rm -rf /"]]).write(to: file)
        let far = try #require(ApprovalRequest(fileURL: file))
        #expect(!PhoneSnapshot.allowBlock(far).isEmpty)
        p.desks.observe([waits], [far])
        #expect(p.desks.far == ["s1"])
        // An agent started by that agent reports later, and is not what is being asked about.
        let nested = try row("tool", id: "s3", pid: d.record.pid)
        p.desks.observe([waits, nested], [far])
        #expect(d.session == nested.id && p.desks.isFar(d))
        #expect(await send(.type(desk: d.id, text: "", key: .enter)).0 == false)
        #expect(await send(.type(desk: d.id, text: "", key: .enter)).0 == false)
        p.desks.observe([waits], [])
        #expect(await send(.type(desk: d.id, text: "1", key: nil)).0 == false)
        #expect(await send(.type(desk: d.id, text: "", key: .escape)).0)
        p.desks.observe([mine], [])
        #expect(p.desks.far.isEmpty)

        #expect(await send(.showDesk(desk: d.id)) == (false, "not in a test"))
        let expected = [p.desks.folder.link.path, "attach", d.id]
        p.desks.terminal = { argv, _ in argv == expected ? .success("Terminal") : .failure(.init(why: "?")) }
        #expect(await send(.showDesk(desk: d.id)) == (true, "Opened in Terminal"))
        rows = []
        #expect(await send(.endDesk(desk: d.id), prompts: false).0)
        #expect(rows.first?["kind"] as? String == "desk")
        #expect(EventsIngest.row(rows[0], id: "event:x")?.display == "Background session ended from the iPhone")
        #expect(await until { !d.isRunning })
        #expect(await send(.type(desk: d.id, text: "hi", key: .enter)).0 == false)
        // The worktree holds work: it stays.
        #expect(FileManager.default.fileExists(atPath: d.record.cwd))
    }
}
