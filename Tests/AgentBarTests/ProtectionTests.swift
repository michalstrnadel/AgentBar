import Foundation
import Testing
@testable import AgentBar

/// Settings ▸ Protection and the tamper signal, against temporary homes only: what
/// each agent's bridge covers, where it fails open, and AgentBar's hooks changed
/// underneath it — reported once, sealed like any other fact, and put back by the
/// next install pass without the report being lost.
@Suite(.serialized) struct ProtectionTests {
    private let home: URL
    private var base: URL { home.appendingPathComponent(".agentbar", isDirectory: true) }
    private let noManaged = "/nonexistent/managed-settings.json"

    init() throws {
        home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("agentbar-protect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".agentbar"),
                                                withIntermediateDirectories: true)
    }

    private func put(_ rel: String, _ text: String) throws {
        let url = home.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func dir(_ rel: String) throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(rel), withIntermediateDirectories: true)
    }

    /// A config wired the way the installer wires it, from the same table.
    private func wired(_ agent: String, drop: Set<String> = [], extra: [String: Any] = [:]) throws -> String {
        let hooksDir = home.appendingPathComponent(".agentbar/hooks").path
        var hooks: [String: Any] = [:]
        for e in HookWiring.events(for: agent) where !drop.contains(e.event) {
            let cmd = HookWiring.command(e, hooksDir: hooksDir, node: "/opt/homebrew/bin/node")
            hooks[e.event] = [["matcher": "*", "hooks": [["type": "command", "command": cmd]]]]
        }
        var root: [String: Any] = ["hooks": hooks]
        for (k, v) in extra { root[k] = v }
        return String(decoding: try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]), as: UTF8.self)
    }

    private func run() -> [Diagnostics.Check] {
        Protection.run(home: home, base: base, managedSettings: noManaged, gitPath: nil)
    }

    private func check(_ id: String, in checks: [Diagnostics.Check]) throws -> Diagnostics.Check {
        try #require(checks.first { $0.id == id }, "no \(id)")
    }

    private func eventFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("events.d").path)) ?? [])
            .filter { $0.hasSuffix(".json") }.sorted()
    }

    // MARK: - Every agent

    @Test func anAgentThatIsNotHereIsSkipped() throws {
        let c = try check("protect.claude", in: run())
        #expect(c.status == .skipped)
        #expect(c.detail == "Not installed on this Mac.")
    }

    @Test func theSharedRowsReadWhatIsOnDisk() throws {
        var checks = run()
        #expect(try check("protect.stop", in: checks).status == .ok)
        #expect(try check("protect.snapshots", in: checks).status == .ok)
        #expect(try check("protect.canaries", in: checks).status == .skipped)
        #expect(try check("protect.tripwires", in: checks).detail?.contains("loop wire off") == true)

        try put(".agentbar/paused", #"{"since":1,"via":"tripwire:loop"}"#)
        try put(".agentbar/rewind-off", "")
        try put(".agentbar/tripwires.json", #"{"loop":8,"burn":2.5}"#)
        try put(".agentbar/canaries.json", #"{"armed":1,"values":[{"id":"a","value":"DECOYVALUE-one-0001","where":"~/.aws/credentials [agentbar-decoy]"},{"id":"b","value":"DECOYVALUE-two-0002","where":"~/.aws/credentials [agentbar-decoy]"}]}"#)
        checks = run()
        let stop = try check("protect.stop", in: checks)
        #expect(stop.status == .warn && stop.detail?.contains("tripwire:loop") == true && stop.fix != nil)
        #expect(try check("protect.snapshots", in: checks).status == .warn)
        let wires = try check("protect.tripwires", in: checks).detail ?? ""
        #expect(wires.contains("8× in a row") && wires.contains("$2.5 an hour"))
        let decoys = try check("protect.canaries", in: checks)
        #expect(decoys.status == .ok)
        // The place, once, and never a decoy's value.
        #expect(decoys.detail?.components(separatedBy: "[agentbar-decoy]").count == 2)
        #expect(decoys.detail?.contains("DECOYVALUE") == false)
    }

    @Test func theRewindRowSaysWhatTheBackupsTake() throws {
        #expect(try check("protect.snapshots", in: run()).detail?.contains("Backups") == false)
        try put(".agentbar/snapshots/.clean.json", #"{"ts":1,"bytes":3210000000}"#)
        #expect(try check("protect.snapshots", in: run()).detail?.hasSuffix(" Backups take 3.2 GB.") == true)
        #expect(Rewind.size(48_600_000) == "49 MB")
    }

    /// The row says how much went, and never which folder: the ledger can be shown elsewhere.
    @Test func aCleaningIsARowWithoutAPath() throws {
        let r = try #require(EventsIngest.row(["kind": "clean", "ts": 1000, "via": "app", "projects": 2, "points": 9,
                                               "bytes": 1_500_000_000], id: "event:c"))
        #expect(r.display == "Old rewind points cleaned: 9 points, 1.5 GB freed")
        #expect(r.cwd.isEmpty && r.project.isEmpty && !r.detail.contains("/"))
        #expect(PhoneLog.all(ledger: [r], history: [], awake: [], rules: [:]).isEmpty)
    }

    @Test func noGitMeansNoRewindPoints() throws {
        let checks = Protection.run(home: home, base: base, managedSettings: noManaged, gitPath: "/nonexistent/git")
        let c = try check("protect.snapshots", in: checks)
        #expect(c.status == .fail && c.fix != nil)
    }

    // MARK: - Each agent

    @Test func anUnwiredAgentIsNotProtected() throws {
        try put(".gemini/settings.json", "{}")
        let c = try check("protect.gemini", in: run())
        #expect(c.status == .fail)
        #expect(c.repair == .reinstallHooks)
    }

    @Test func aWiredAgentSaysWhatCoversIt() throws {
        try put(".gemini/settings.json", try wired("gemini"))
        let c = try check("protect.gemini", in: run())
        #expect(c.status == .ok)
        #expect(c.detail?.hasPrefix("Refuses at BeforeTool while stopped") == true)
        #expect(c.detail?.contains("Not covered") == false)
    }

    @Test func antigravityIsOnlyCoveredByTheStop() throws {
        try put(".gemini/antigravity/hooks.json", try wired("antigravity"))
        let c = try check("protect.antigravity", in: run())
        #expect(c.status == .ok)
        #expect(c.detail?.contains("Not covered: rewind, tripwires, decoys.") == true)
    }

    @Test func aMissingPreToolHookMeansTheStopIsNotCovered() throws {
        try put(".qwen/settings.json", try wired("qwen", drop: ["PreToolUse"]))
        let c = try check("protect.qwen", in: run())
        #expect(c.status == .warn)
        #expect(c.detail?.contains("Not covered: the stop") == true)
    }

    @Test func claudeFailsOpenWithoutManagedHooks() throws {
        try put(".claude/settings.json", try wired("claude"))
        let c = try check("protect.claude.failopen", in: run())
        #expect(c.status == .warn)
        #expect(c.fix?.contains("allowManagedHooksOnly") == true)
    }

    @Test func claudeWithEveryHookDisabledFails() throws {
        try put(".claude/settings.json", try wired("claude", extra: ["disableAllHooks": true]))
        let c = try check("protect.claude.failopen", in: run())
        #expect(c.status == .fail)
    }

    @Test func managedHooksOnlyLocksOrLocksOut() throws {
        try put(".claude/settings.json", try wired("claude"))
        let managed = home.appendingPathComponent("managed-settings.json")
        try #"{"allowManagedHooksOnly":true}"#.write(to: managed, atomically: true, encoding: .utf8)
        var checks = Protection.run(home: home, base: base, managedSettings: managed.path, gitPath: nil)
        #expect(try check("protect.claude.failopen", in: checks).status == .fail)

        try (try wired("claude", extra: ["allowManagedHooksOnly": true])).write(to: managed, atomically: true, encoding: .utf8)
        checks = Protection.run(home: home, base: base, managedSettings: managed.path, gitPath: nil)
        #expect(try check("protect.claude.failopen", in: checks).status == .ok)
    }

    @Test func codexFailsOpenUntilItsHooksAreAccepted() throws {
        let cfg = home.appendingPathComponent(".codex/config.toml").path
        let block = """
        \(HookInstaller.codexBegin)
        [[hooks.PreToolUse]]
        [[hooks.PreToolUse.hooks]]
        command = "/opt/homebrew/bin/node /x/.agentbar/hooks/codex/hook.js update.js pre"

        """
        try put(".codex/config.toml", block)
        #expect(try check("protect.codex.failopen", in: run()).status == .warn)
        try put(".codex/config.toml", block + "[hooks.state.\"\(cfg):session_start:0:0\"]\ntrusted = true\n")
        #expect(try check("protect.codex.failopen", in: run()).status == .ok)
    }

    @Test func copilotAlwaysSaysItsTimeoutFailsOpen() throws {
        try put(".copilot/hooks/agentbar.json", try wired("copilot"))
        let c = try check("protect.copilot.failopen", in: run())
        #expect(c.status == .warn)
        #expect(c.detail?.contains("(5 s here)") == true)
    }

    @Test func grokIsNamedOnlyWhenItIsHere() throws {
        #expect(run().first { $0.id == "protect.grok" } == nil)
        try dir(".grok")
        #expect(try check("protect.grok", in: run()).status == .warn)
        try put(".grok/settings.json", #"{"hooks":{"preToolUse":[{"command":"x","failClosed": true}]}}"#)
        #expect(try check("protect.grok", in: run()).status == .ok)
    }

    @Test func anAgentSwitchedOffIsSkipped() throws {
        try put(".cursor/hooks.json", "{}")
        try put(".agentbar/wire-disabled", "cursor\n")
        let c = try check("protect.cursor", in: run())
        #expect(c.status == .skipped)
    }

    // MARK: - Hooks changed underneath

    @Test func aChangeIsReportedOnceAndSealedAsATamperFact() throws {
        try put(".claude/settings.json", try wired("claude"))
        try put(".gemini/settings.json", try wired("gemini"))
        HookTamper.record(home: home, base: base, now: 1_789_646_400)
        #expect(try check("protect.claude.tamper", in: run()).status == .ok)
        #expect(HookTamper.sweep(home: home, base: base).isEmpty)

        // Something takes the pre-tool hook out of Claude's settings, and every hook
        // out of Gemini's.
        try put(".claude/settings.json", try wired("claude", drop: ["PreToolUse"]))
        try put(".gemini/settings.json", "{}")
        let c = try check("protect.claude.tamper", in: run())
        #expect(c.status == .warn)
        #expect(c.detail?.contains("edited in ~/.claude/settings.json") == true)
        #expect(c.repair == .reinstallHooks)
        #expect(try check("protect.gemini.tamper", in: run()).detail?.contains("removed from ~/.gemini/settings.json") == true)

        let found = HookTamper.sweep(home: home, base: base, now: 1_789_646_500)
        #expect(found == [.init(file: "~/.claude/settings.json", agent: "claude", change: "edited"),
                          .init(file: "~/.gemini/settings.json", agent: "gemini", change: "removed")])
        let events = eventFiles()
        #expect(events.count == 2)
        // Once: a second look at the same change writes nothing.
        #expect(HookTamper.sweep(home: home, base: base).isEmpty)
        #expect(eventFiles().count == 2)

        // Each becomes a ledger row that seals and verifies like any other.
        let rows = try events.map { name -> DecisionLedger.Record in
            let data = try Data(contentsOf: base.appendingPathComponent("events.d/\(name)"))
            let fact = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(EventsIngest.row(fact, id: "event:\(name)"))
        }
        #expect(rows.map(\.event) == ["tamper", "tamper"])
        let ledger = home.appendingPathComponent("ledger.jsonl")
        let seal = LedgerSeal(store: MemoryLedgerKeyStore(key: Data(repeating: 7, count: 32)))
        seal.warm()
        #expect(DecisionLedger.append(rows, to: ledger, seal: seal))
        seal.flush()
        let report = seal.verify(url: ledger)
        #expect(report.status == .intact)
        #expect(report.kinds["tamper"] == 2)
    }

    @Test func anUninstalledAgentIsNotTampering() throws {
        try put(".gemini/settings.json", try wired("gemini"))
        HookTamper.record(home: home, base: base)
        try FileManager.default.removeItem(at: home.appendingPathComponent(".gemini"))
        #expect(HookTamper.sweep(home: home, base: base).isEmpty)
    }

    @Test func aNewNodePathIsNotTampering() throws {
        try put(".gemini/settings.json", try wired("gemini"))
        HookTamper.record(home: home, base: base)
        let moved = try wired("gemini").replacingOccurrences(of: "/opt/homebrew/bin/node", with: "/usr/local/bin/node")
        try put(".gemini/settings.json", moved)
        #expect(HookTamper.sweep(home: home, base: base).isEmpty)
    }

    @Test func anInstallPassReportsWhatItPutsBack() throws {
        try dir(".gemini")
        let ctx = HookInstaller.Context(home: home, environment: [:], node: "/opt/homebrew/bin/node",
                                        log: home.appendingPathComponent(".agentbar/config-changes.json"))
        _ = HookInstaller.runPass(ctx, preview: false, only: "gemini")
        #expect(HookTamper.load(base: base)["~/.gemini/settings.json"]?.hash.isEmpty == false)

        try put(".gemini/settings.json", "{}")
        _ = HookInstaller.runPass(ctx, preview: false, only: "gemini")
        #expect(eventFiles().filter { $0.contains("tamper") }.count == 1)
        // Put back, and the baseline follows: nothing is left to report.
        #expect(try check("protect.gemini.tamper", in: run()).status == .ok)
        // A preview writes no baseline and reports nothing.
        try put(".gemini/settings.json", "{}")
        _ = HookInstaller.runPass(ctx, preview: true, only: "gemini")
        #expect(eventFiles().filter { $0.contains("tamper") }.count == 1)
    }

    // MARK: - The page

    @Test func thePageGroupsRowsByAgentAndFoldsAbsentOnes() throws {
        try put(".copilot/hooks/agentbar.json", try wired("copilot"))
        let checks = run()
        let g = ProtectionView.group(checks)
        #expect(g.shared.map(\.id) == ["protect.stop", "protect.snapshots", "protect.tripwires", "protect.canaries"])
        #expect(g.agents.map(\.head.id) == ["protect.copilot"])
        #expect(g.agents.first?.notes.map(\.id) == ["protect.copilot.failopen"])
        #expect(g.absent.contains("Claude Code"))
        #expect(ProtectionView.summary(checks) == "1 can fail open")
    }

    @Test func theVerifyLineSaysTheVerdictAndTheHead() {
        var r = LedgerVerify.Report()
        r.status = .intact
        r.rows = 1
        r.head = String(repeating: "a", count: 64)
        r.marks = [.init(line: 1, ts: 1, hash: r.head, sealed: true, row: true)]
        #expect(LedgerVerifyView.line(r).0 == "Intact: 1 row, 1 sealed. Head aaaaaaaaaaaa.")
        r.status = .broken
        r.firstBreak = .init(line: 3, why: "it was edited")
        #expect(LedgerVerifyView.line(r).0 == "Broken at line 3: it was edited.")
        #expect(LedgerVerifyView.line(r).1 == .systemRed)
    }
}
