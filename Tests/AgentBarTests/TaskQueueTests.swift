import AppKit
import Foundation
import Testing
@testable import AgentBar

/// The tasks lined up for the agents, over a made-up world: nothing is started, no clock
/// is waited for, and the list lives in a folder of its own.
@MainActor final class TaskBench {
    let folder = temporaryFolder("tasks").appendingPathComponent("tasks.d", isDirectory: true)
    var now = 1_800_000_000.0, up = 1_000.0
    var rows: [String: [String: Any]] = [:]
    var asking: Set<String> = [], paused = false, prompts = true, away = false, exists = true
    var readings: [UsageCenter.Reading] = [], desks: [String: TaskWorld.Desk] = [:], awake = false
    var given: [QueuedTask] = [], answers: [(Result<String?, TaskHands.Refusal>) -> Void] = []
    var noted: [(QueuedTask, Bool)] = [], told: [QueuedTask] = [], proof = TaskHands.Proof.none
    var q: TaskQueue!

    init() { q = make() }
    /// As after a launch: a new queue on the same folder.
    func make() -> TaskQueue {
        let q = TaskQueue(store: TaskStore(folder: folder))
        q.world = TaskWorld(now: { self.now }, uptime: { self.up }, sessions: { self.sessions }, asking: { self.asking }, paused: { self.paused },
                            prompts: { self.prompts }, usage: { self.readings }, away: { self.away }, exists: { _ in self.exists }, top: { $0 },
                            folder: { id in ["/w/shop", "/w/blog"].first { PhoneStart.id($0) == id }.map { (($0 as NSString).lastPathComponent, $0) } },
                            agents: { ["claude", "codex", "antigravity"].map { Agent.byID($0) } },
                            promptBlock: { $0.agentID == "claude" ? nil : "takes no follow-up here" },
                            desks: { self.desks.values.filter { $0.exited == nil }.count }, desk: { self.desks[$0] }, awake: { _ in self.awake })
        q.hands = TaskHands(give: { t, _, done in self.given.append(t); self.answers.append(done) }, proof: { _ in self.proof },
                            note: { self.noted.append(($0, $1)) }, tell: { self.told.append($0) })
        return q
    }
    var sessions: [Session] {
        rows.compactMap { id, o in
            let f = folder.deletingLastPathComponent().appendingPathComponent(id + ".json")
            try? JSONSerialization.data(withJSONObject: o).write(to: f)
            return Session(fileURL: f)
        }.sorted { $0.id < $1.id }
    }
    func row(_ id: String, _ state: String, cwd: String = "/w/shop", agent: String = "claude", ts: Double, prompt: String = "", label: String = "", recap: String = "") {
        rows[id] = ["agent": agent, "state": state, "cwd": cwd, "project": (cwd as NSString).lastPathComponent, "ts": ts, "prompt": prompt, "label": label, "recap": recap]
    }
    func draft(_ text: String, _ cwd: String = "/w/shop", agent: String = "claude", follows: String? = nil, lane: Bool = false, when: LinkTaskWhen = .next) -> LinkTaskDraft {
        LinkTaskDraft(text: text, agent: agent, project: PhoneStart.id(cwd), follows: follows, lane: lane, when: when)
    }
    @discardableResult
    func add(_ text: String, _ cwd: String = "/w/shop", agent: String = "claude", follows: String? = nil, lane: Bool = false, when: LinkTaskWhen = .next, via: String = "phone") -> (ok: Bool, said: String) {
        q.change(.add(draft(text, cwd, agent: agent, follows: follows, lane: lane, when: when)), via: via)
    }
    func look(_ seconds: Double = 0) { now += seconds; up += seconds; q.observe() }
    /// The turn is over, and stays over.
    func settle() { look(); look(4) }
    func task(_ text: String) -> QueuedTask? { q.tasks.first { $0.text == text } }
    func state(_ text: String) -> LinkTask.State? { task(text)?.state }
    func why(_ text: String) -> String { task(text)?.why ?? "gone" }
    var went: [String] { given.map(\.text) }
    /// The last one handed over runs at a desk of its own, in this row.
    func arrive(_ desk: String, _ row: String, _ state: String = "thinking", cwd: String = "/w/shop") {
        desks[desk] = .init(session: row, exited: nil)
        self.row(row, state, cwd: cwd, ts: now)
        answers.last!(.success(desk))
        look()
    }
    func usage(_ used: Double, _ resets: Double?, asOf: Double) {
        readings = [.init(provider: "Claude", text: "", windows: [.init(name: "5h", usedPercent: used, resetsAt: resets.map(Date.init(timeIntervalSince1970:)))],
                          asOf: Date(timeIntervalSince1970: asOf))]
    }
}

@MainActor @Suite(.serialized) struct TaskQueueTests {
    // MARK: - One after another

    @Test func oneAfterAnotherInAFolderAndDoneLeadsToItsSession() {
        let b = TaskBench()
        b.look()
        #expect(b.add("one").ok && b.add("two").ok && b.add("else", "/w/blog").ok)
        b.look()
        #expect(b.went == ["one"] && b.state("one") == .handing)
        b.arrive("d1", "s1")
        // Another folder does not wait for this one; the same folder does.
        #expect(b.went == ["one", "else"] && b.state("two") == .waiting && b.why("two") == "After the one before it")
        b.arrive("d2", "s2", cwd: "/w/blog")
        b.row("s1", "permission", ts: b.now); b.look()
        #expect(b.state("one") == .needsYou && b.why("two") == "The one before it waits for your answer")
        b.row("s1", "tool", ts: b.now); b.look()
        #expect(b.state("one") == .working)
        b.row("s1", "done", ts: b.now, recap: "Fixed the header"); b.look()
        // Not in the same breath: a turn may go on at once.
        #expect(b.state("one") == .working && b.went.count == 2)
        b.look(4)
        #expect(b.state("one") == .done && b.task("one")?.result == "Fixed the header" && b.went.last == "two")
        let l = b.q.link.list.first { $0.text == "one" }
        #expect(l?.session == "s1" && l?.endedAt == b.now)
        #expect(b.noted.count == 2 && b.noted.allSatisfy { !$0.1 } && b.told.isEmpty)
    }

    @Test func aFolderSomebodyWorksInIsWaitedForAndAWorktreeIsNot() {
        let b = TaskBench()
        b.row("mine", "tool", ts: 5)
        b.look()
        b.add("here"); b.add("beside", lane: true); b.look()
        #expect(b.went == ["beside"])
        b.arrive("d1", "s1", cwd: "/w/shop-lanes/x")
        #expect(b.state("here") == .waiting && b.why("here") == "After Claude, which works in this folder")
        b.row("mine", "done", ts: 6); b.look()
        #expect(b.went == ["beside", "here"])
    }

    @Test func aFollowUpWaitsForTheTurnAndTheNextOneForIt() {
        let b = TaskBench()
        b.row("s", "thinking", ts: 5); b.look()
        #expect(b.add("then this", follows: "s").ok && b.add("then that", follows: "s").ok)
        b.look(60)
        #expect(b.given.isEmpty && b.why("then this") == "")
        b.row("s", "done", ts: 6); b.settle()
        #expect(b.went == ["then this"] && b.given.first?.follows == "s" && b.given.first?.before == 6)
        b.answers.first?(.success(nil)); b.settle()
        // The old turn's end is not this one's.
        #expect(b.state("then this") == .working && b.went.count == 1)
        b.row("s", "tool", ts: 8); b.look()
        b.row("s", "done", ts: 9); b.settle(); b.look(4)
        #expect(b.state("then this") == .done && b.went == ["then this", "then that"])
        // So quick that nobody saw it work: its words are the row's last prompt, and it is news.
        b.answers.last?(.success(nil))
        b.row("s", "done", ts: 10, prompt: "then that"); b.settle()
        #expect(b.state("then that") == .done)
    }

    @Test func aFollowUpDoesNotGoWhereSomethingIsWrong() {
        let b = TaskBench()
        b.row("s", "question", ts: 5); b.look()
        #expect(b.add("next", follows: "s").ok)
        b.look(9)
        #expect(b.why("next") == "Claude waits for your answer first")
        b.row("s", "error", ts: 6); b.settle()
        #expect(b.why("next") == "Claude's last turn failed")
        b.row("s", "idle", ts: 7, label: "Stopped"); b.settle()
        #expect(b.why("next").hasPrefix("You stopped Claude"))
        b.rows = [:]; b.settle()
        #expect(b.why("next").hasPrefix("That session has ended") && b.given.isEmpty)
        // Agents that take none say so at once.
        b.row("c", "tool", agent: "codex", ts: 5)
        #expect(!b.add("no", follows: "c").ok)
        #expect(b.add("no", agent: "antigravity").said == "Antigravity takes no task when it starts")
    }

    // MARK: - It stops by itself

    @Test func aFailedOneHoldsTheRestUntilThePersonSays() {
        let b = TaskBench()
        b.look(); b.add("one"); b.add("two"); b.look()
        b.arrive("d1", "s1")
        b.row("s1", "error", ts: b.now, label: "API error"); b.settle()
        #expect(b.state("one") == .failed && b.why("one").contains("API error") && b.why("two") == "The one before it failed")
        // Taking it away would let the other go, and that wants a signature.
        let one = b.task("one")!.id
        #expect(!b.q.change(.takeBack(id: one)).ok && !LinkTaskChange.takeBack(id: one).needsProof && LinkTaskChange.goOn(id: one).needsProof)
        #expect(b.q.change(.again(id: one)).ok); b.look()
        #expect(b.went == ["one", "one"] && b.given[0].token != b.given[1].token)
        b.answers.last?(.failure(.init(why: "The Mac has no command for that agent")))
        #expect(b.state("one") == .failed && b.told.count == 1)
        #expect(b.q.change(.goOn(id: one)).ok); b.look()
        #expect(b.went.last == "two" && b.task("one") == nil)
    }

    @Test func aStoppedOneAndOneThatWentAwayAreNotDone() {
        let b = TaskBench()
        b.look(); b.add("one"); b.look(); b.arrive("d1", "s1")
        b.row("s1", "idle", ts: b.now, label: "Stopped"); b.settle()
        #expect(b.state("one") == .failed && b.why("one") == "You stopped it")
        b.add("two", "/w/blog"); b.look(); b.arrive("d2", "s2", cwd: "/w/blog")
        b.rows["s2"] = nil; b.desks["d2"] = .init(session: "s2", exited: 137); b.look()
        #expect(b.state("two") == .failed && b.why("two") == "Its agent ended with an error (137)")
    }

    @Test func nothingGoesWhileItIsStoppedOrTheFolderIsGoneOrTheLimitIsUsedUp() {
        let b = TaskBench()
        b.look(); b.paused = true
        b.add("one"); b.look()
        #expect(b.q.link.held == "Everything is stopped. Resume first" && b.q.link.asks == nil)
        b.paused = false; b.exists = false; b.look()
        #expect(b.why("one") == "The folder is not there now")
        b.exists = true; b.usage(100, b.now + 600, asOf: b.now); b.look()
        #expect(b.why("one") == "Claude's limit is used up")
        // Another agent has a limit of its own.
        b.add("codex one", "/w/blog", agent: "codex"); b.look()
        #expect(b.went == ["codex one"])
        b.arrive("d1", "s1", cwd: "/w/blog")
        // The switch on the Mac counts at the moment it goes, not when it was written.
        b.readings = []; b.prompts = false; b.look()
        #expect(b.why("one") == DeskHub.notAllowed && !b.add("three").ok)
        for n in 0 ..< Desks.limit { b.desks["x\(n)"] = .init(session: nil, exited: nil) }
        #expect(b.add("from the Mac", lane: true, via: "mac").ok)
        b.look()
        #expect(b.why("from the Mac").contains("already run in the background") && b.went.count == 1)
    }

    @Test func soManyWithNobodyThereAndNoMore() {
        let b = TaskBench(), most = TaskQueue.most
        b.look(); b.away = true
        for n in 0 ..< most + 2 { b.add("t\(n)", lane: true) }
        for n in 0 ..< most { b.look(); b.arrive("d\(n)", "s\(n)"); b.desks["d\(n)"] = .init(session: "s\(n)", exited: 0) }
        b.look()
        #expect(b.given.count == most && b.q.link.asks == true && b.told.count == 1)
        // Still so after a restart, until the person says so or is there again.
        b.q = b.make(); b.look()
        #expect(b.given.count == most)
        #expect(b.q.change(.goOn(id: nil)).ok); b.look()
        #expect(b.given.count == most + 1 && LinkTaskChange.goOn(id: nil).needsProof)
        b.away = false; b.look()
        #expect(b.q.alone == 0 && b.q.link.asks == nil)
    }

    // MARK: - Time

    @Test func aTimeIsAMomentAndALateOneAsks() {
        let b = TaskBench()
        b.look()
        #expect(b.add("later", when: .at(b.now + 3_600)).ok && !b.add("past", when: .at(b.now - 900)).ok && !b.add("far", when: .at(b.now + 8 * 86_400)).ok)
        b.look(3_500)
        #expect(b.given.isEmpty && b.why("later") == "" && b.q.link.mayDoze == true)
        b.awake = true
        #expect(b.q.link.mayDoze == nil)
        // The clock is set back, then right again: once, and at its moment.
        b.now -= 7_200; b.look(5)
        #expect(b.given.isEmpty)
        b.now += 7_300; b.look()
        #expect(b.went == ["later"])
        b.answers.first?(.success("d")); b.desks["d"] = .init(session: nil, exited: 0); b.look()
        #expect(b.state("later") == .done)
        // The Mac slept through this one's by half a day.
        b.add("slept", when: .at(b.now + 60)); b.look(TaskQueue.late + 120)
        #expect(b.state("slept") == .failed && b.why("slept").contains("asleep") && b.went.count == 1 && b.told.count == 1)
    }

    @Test func aClockSetBackDoesNotKeepAFinishedOneRunning() {
        let b = TaskBench()
        b.look(); b.add("one"); b.look(); b.arrive("d1", "s1")
        b.now -= 86_400
        b.row("s1", "done", ts: b.now); b.settle()
        #expect(b.state("one") == .done)
    }

    @Test func theEveningAndTheMorningByTheWallClock() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
        // The night the clocks go forward.
        let now = try #require(cal.date(from: DateComponents(year: 2027, month: 3, day: 27, hour: 22)))
        let m = TaskMenu.moments(now, cal)
        #expect(m.map { cal.component(.hour, from: $0.at) } == [23, 7] && m[1].at.timeIntervalSince(now) == 8 * 3_600)
        #expect(m[0].title.hasPrefix("Tonight") && m[1].title.hasPrefix("Tomorrow"))
        // The same moment said in another zone is another hour.
        cal.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(cal.component(.hour, from: m[1].at) == 1)
    }

    // MARK: - The refill

    @Test func aRefillRestsOnAStatedTimeAndIsChecked() {
        let b = TaskBench()
        b.look()
        #expect(b.add("x", when: .refill).said == "Nothing says when Claude's limit refills")
        let end = b.now + 1_000
        b.usage(97, end, asOf: b.now)
        #expect(b.add("x", when: .refill).ok && b.q.link.refills["claude"] == end)
        b.look(900)
        #expect(b.given.isEmpty && b.why("x") == "")
        // Its time has passed, and nothing newer says what came of it.
        b.look(200)
        #expect(b.why("x") == "Checking that Claude's limit has refilled")
        // The next window has begun.
        b.usage(2, end + 5 * 3_600, asOf: b.now); b.look()
        #expect(b.went == ["x"])
    }

    @Test func withNothingNewerToReadOneGoesAloneAsTheCheck() {
        let b = TaskBench()
        b.look()
        b.usage(97, b.now + 1_000, asOf: b.now)
        b.add("first", when: .refill); b.add("second", "/w/blog", when: .refill)
        b.look(1_100)
        #expect(b.given.isEmpty)
        b.look(TaskRefill.patience); b.look()
        #expect(b.went == ["first"])
        b.arrive("d", "s")
        #expect(b.went == ["first"] && b.why("second") == "Checking that Claude's limit has refilled")
        // It did not refill after all: the other one stays where it is.
        b.row("s", "error", ts: b.now, label: "Limit reached"); b.settle(); b.look(3_600)
        #expect(b.went == ["first"])
    }

    @Test func theWindowMeantIsTheOneThatRunsOut() {
        let d = Date(timeIntervalSince1970: 1_800_000_000)
        func r(_ a: Double, _ w: Double) -> [UsageCenter.Reading] {
            [.init(provider: "Claude", text: "", windows: [.init(name: "5h", usedPercent: a, resetsAt: d + 3_600), .init(name: "weekly", usedPercent: w, resetsAt: d + 86_400),
                                                           .init(name: "Opus", usedPercent: 100, resetsAt: d + 90_000)], asOf: d)]
        }
        #expect(TaskRefill.next(for: "claude", model: nil, r(50, 40), now: d)?.window == "5h")
        #expect(TaskRefill.next(for: "claude", model: nil, r(95, 100), now: d)?.window == "weekly")
        #expect(TaskRefill.next(for: "claude", model: "opus", r(95, 40), now: d)?.window == "Opus")
        #expect(TaskRefill.next(for: "qwen", model: nil, r(95, 40), now: d) == nil)
        #expect(!TaskRefill.isUsedUp("claude", model: nil, r(95, 40), now: d) && TaskRefill.isUsedUp("claude", model: "opus", r(95, 40), now: d))
    }

    // MARK: - Once

    @Test func itIsWrittenDownBeforeItGoesAndACrashNeverRepeatsIt() {
        let b = TaskBench()
        b.look(); b.add("one"); b.look()
        #expect(b.went == ["one"] && TaskStore(folder: b.folder).load().tasks.first?.state == .handing)
        // Gone before anybody answered, and nothing proves it: asked, not repeated.
        b.q = b.make(); b.q.start(); b.look(); b.look(600)
        #expect(b.state("one") == .unsure && b.given.count == 1 && b.told.count == 1)
        // Proof: it runs, and is followed as if nothing had happened. The ledger hears of it.
        _ = b.q.change(.again(id: b.task("one")!.id)); b.look()
        #expect(b.given.count == 2)
        b.proof = .desk("d1"); b.desks["d1"] = .init(session: "s1", exited: nil); b.row("s1", "tool", ts: b.now)
        b.q = b.make(); b.q.start(); b.look()
        #expect(b.state("one") == .working && b.noted.last?.1 == true && b.given.count == 2)
        b.row("s1", "done", ts: b.now); b.settle()
        #expect(b.state("one") == .done)
    }

    @Test func aFollowUpWithAReceiptArrived() {
        let b = TaskBench()
        b.row("s", "done", ts: 5); b.look(); b.add("next", follows: "s"); b.settle()
        #expect(b.went == ["next"])
        b.proof = .taken; b.q = b.make(); b.q.start()
        #expect(b.state("next") == .working && b.task("next")?.session == "s")
    }

    @Test func noAnswerIsNotTakenForANo() {
        let b = TaskBench()
        b.look(); b.add("one"); b.look(); b.look(TaskQueue.begins + 1)
        #expect(b.state("one") == .unsure)
        // It comes after all.
        b.answers.first?(.success("d1"))
        #expect(b.state("one") == .working && b.given.count == 1)
    }

    @Test func whatCannotBeWrittenDownDoesNotGo() throws {
        let b = TaskBench()
        b.look(); b.add("one", when: .at(b.now + 60)); b.look()
        // A folder in the file's place: it can be neither written nor replaced.
        let file = b.folder.appendingPathComponent("tasks.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appendingPathComponent("x"), withIntermediateDirectories: true)
        b.look(61)
        #expect(b.given.isEmpty && b.why("one") == "The Mac could not write its list down")
        #expect(!b.add("two").ok && b.q.tasks.count == 1)
    }

    @Test func theFileIsForThisUserOnlyAndANewerOneIsLeftAlone() throws {
        let b = TaskBench(), file = b.folder.appendingPathComponent("tasks.json")
        b.add("one")
        func mode(_ u: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int }
        #expect(try mode(file) == 0o600 && mode(b.folder) == 0o700)
        let newer = Data(#"{"v":9,"tasks":"other"}"#.utf8)
        try newer.write(to: file)
        b.q = b.make(); b.look()
        #expect(!b.add("two").ok)
        #expect(try Data(contentsOf: file) == newer)
        // One that cannot be read is put aside, not thrown away.
        try Data("{".utf8).write(to: file)
        b.q = b.make()
        #expect(b.q.tasks.isEmpty && FileManager.default.fileExists(atPath: file.path + ".unreadable") && b.add("three").ok)
    }

    // MARK: - The person's changes

    @Test func takenBackAtTheLastMomentOrTooLate() {
        let b = TaskBench()
        b.look(); b.add("one", when: .at(b.now + 10)); b.look(9.9)
        let id = b.task("one")!.id
        #expect(b.q.change(.takeBack(id: id)).ok); b.look(5)
        #expect(b.given.isEmpty && b.q.tasks.isEmpty)
        b.add("two"); b.look()
        let two = b.task("two")!.id
        #expect(b.q.change(.takeBack(id: two)).said == "Too late, it is on its way")
        b.arrive("d", "s")
        #expect(b.q.change(.takeBack(id: two)).said.contains("Stop it instead") && b.state("two") == .working)
        // Twice says the same thing: it is gone.
        #expect(b.q.change(.takeBack(id: id)).ok)
    }

    @Test func editedAndMovedOnlyWhileItWaits() {
        let b = TaskBench()
        b.row("busy", "tool", ts: 5); b.look()
        for t in ["a", "b", "c"] { b.add(t) }
        let ids = b.q.tasks.map(\.id)
        #expect(b.q.change(.move(id: ids[2], before: ids[0])).ok && b.q.tasks.map(\.text) == ["c", "a", "b"])
        #expect(b.q.change(.move(id: ids[2], before: nil)).ok && b.q.tasks.map(\.text) == ["a", "b", "c"])
        #expect(b.q.change(.edit(id: ids[0], rev: 1, b.draft("a, better", "/w/blog"))).ok)
        // The other phone had the old one on its screen.
        #expect(!b.q.change(.edit(id: ids[0], rev: 1, b.draft("a, worse"))).ok)
        #expect(!b.q.change(.edit(id: ids[1], rev: 1, b.draft("!ls"))).ok && b.state("b") == .waiting)
        b.look()
        #expect(b.went == ["a, better"] && b.given.first?.cwd == "/w/blog")
        #expect(b.q.change(.edit(id: ids[0], rev: 2, b.draft("too late"))).said == "It has started already" && !b.q.change(.move(id: ids[0], before: nil)).ok)
    }

    @Test func aPictureStaysAsLongAsItsTask() throws {
        let b = TaskBench(), photos = b.folder.appendingPathComponent("photos")
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        var d = b.draft("like this"); d.photo = try #require(rep.representation(using: .png, properties: [:]))
        #expect(b.q.change(.add(d)).ok)
        func kept() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: photos.path)) ?? [] }
        #expect(kept().count == 1 && b.q.link.list.first?.hasPhoto == true)
        _ = b.q.change(.takeBack(id: b.q.tasks[0].id))
        #expect(kept().isEmpty)
        d.photo = Data("nothing".utf8)
        #expect(!b.q.change(.add(d)).ok && b.q.tasks.isEmpty)
    }

    /// A phone whose line dropped before it heard the answer sends the same one again.
    @Test func theSameOneTwiceIsOne() {
        let b = TaskBench()
        b.row("busy", "tool", ts: 5); b.look()
        var d = b.draft("one"); d.ref = "r1"
        #expect(b.q.change(.add(d)).ok && b.q.change(.add(d)).ok && b.q.tasks.count == 1)
        d.ref = "r2"
        #expect(b.q.change(.add(d)).ok && b.q.tasks.count == 2)
    }

    @Test func theListHasAnEnd() {
        let b = TaskBench()
        b.row("busy", "tool", ts: 5); b.look()
        for n in 0 ..< TaskQueue.limit { #expect(b.add("t\(n)").ok) }
        #expect(!b.add("one more").ok)
        b.q = TaskBench().q
        #expect(!b.add(String(repeating: "a", count: PhonePrompts.limit + 1)).ok && !b.add("  ").ok)
    }

    // MARK: - On the wire

    @Test func whatAnOlderOrNewerOneSendsIsUnderstood() throws {
        // A Mac that keeps no list says nothing of it.
        let bare = LinkProtocol.encode(LinkSnapshot())
        #expect(LinkProtocol.decode(LinkSnapshot.self, bare)?.tasks == nil && !String(decoding: bare, as: UTF8.self).contains("tasks"))
        // Words of a newer version cost one row its meaning, and not the picture its rest.
        let b = TaskBench()
        b.row("busy", "tool", ts: 5); b.look(); b.add("one")
        var s = LinkSnapshot(); s.tasks = b.q.link
        var o = try #require(JSONSerialization.jsonObject(with: LinkProtocol.encode(s)) as? [String: Any])
        var t = try #require(o["tasks"] as? [String: Any]), l = try #require(t["list"] as? [[String: Any]])
        l[0]["when"] = ["kind": "fullMoon"]; l[0]["state"] = "dreaming"; t["list"] = l; o["tasks"] = t
        let read = try #require(LinkProtocol.decode(LinkSnapshot.self, try JSONSerialization.data(withJSONObject: o)))
        #expect(read.tasks?.list.first?.when == .unknown && read.tasks?.list.first?.state == .unknown)
        #expect(!b.q.change(.add(b.draft("x", when: .unknown))).ok)
        // A command it does not know is no command.
        #expect(LinkCommand(id: "1", body: Data(#"{"task":{"_0":{"dance":{}}}}"#.utf8)).action == nil)
        for w in [LinkTaskWhen.next, .refill, .at(12.5)] { #expect(LinkProtocol.decode(LinkTaskWhen.self, LinkProtocol.encode(w)) == w) }
    }

    @Test func everyChangeThatLetsSomethingGoIsSigned() {
        let d = LinkTaskDraft(text: "x", agent: "claude", project: "p")
        for c in [LinkTaskChange.add(d), .edit(id: "1", rev: 1, d), .move(id: "1", before: nil), .again(id: "1"), .goOn(id: "1"), .goOn(id: nil)] { #expect(LinkAction.task(c).needsProof) }
        for c in [LinkTaskChange.takeBack(id: "1"), .clear] { #expect(!LinkAction.task(c).needsProof) }
    }

    // MARK: - Said

    @Test func theLedgerSaysWhatWentAndWhoWroteIt() {
        let row = EventsIngest.row(["kind": "prompt", "queued": true, "started": "claude", "via": "phone", "text": "Fix it"], id: "event:x")
        #expect(row?.display == "Lined-up task started from the iPhone: Fix it")
        #expect(EventsIngest.row(["kind": "prompt", "queued": true, "via": "mac", "text": "Fix it"], id: "event:x")?.display == "Lined-up prompt sent: Fix it")
    }

    @Test func theMenuIsThereOnlyWithSomethingInIt() throws {
        let b = TaskBench()
        #expect(TaskMenu.shared.items(b.q).isEmpty)
        b.row("busy", "tool", ts: 5); b.look()
        b.add("Write the release notes"); b.add("Then the other thing", when: .at(b.now + 600)); b.look()
        let menu = try #require(TaskMenu.shared.items(b.q, now: Date(timeIntervalSince1970: b.now)).first)
        #expect(menu.title == "Tasks · 2")
        let first = try #require(menu.submenu?.items.first { $0.title == "Write the release notes" }?.submenu)
        let titles = first.items.map(\.title)
        #expect(titles.contains("Claude in shop") && titles.contains("After Claude, which works in this folder") && titles.contains("Take Back") && titles.contains("Move Down") && !titles.contains("Move Up"))
        #expect(menu.submenu?.items.contains { $0.title == "The Mac may fall asleep before then" } == true)
    }

    @Test func theNotificationNamesTheTaskOnlyWhereItMay() {
        var t = QueuedTask(text: "Secret plan", agent: "claude", cwd: "/w/shop", project: "shop")
        t.why = "The one before it failed"
        #expect(PhonePushWords.task(t, discreet: false).note.body.contains("Secret plan"))
        let quiet = PhonePushWords.task(t, discreet: true).note
        #expect(!quiet.body.contains("Secret") && quiet.title == "Claude in shop" && quiet.kind == .failed)
    }

    /// Words a link or AgentBar wrote can be started by hand, and never wait to start alone.
    @Test func onlyTypedWordsWaitInLine() {
        #expect(LauncherPanel.mayLineUp(fromLink: false, handedFrom: nil, lane: nil))
        #expect(!LauncherPanel.mayLineUp(fromLink: true, handedFrom: nil, lane: nil))
        #expect(!LauncherPanel.mayLineUp(fromLink: false, handedFrom: "Claude", lane: nil))
        #expect(!LauncherPanel.mayLineUp(fromLink: false, handedFrom: nil, lane: "lane/x"))
    }
}
