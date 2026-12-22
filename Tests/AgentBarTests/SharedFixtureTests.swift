import Foundation
import Testing
@testable import AgentBar

/// The app's half of every rule the Linux CLI implements a second time. Each fixture
/// under `Tests/Fixtures/` is language-neutral JSON that `Scripts/test/shared-fixtures.js`
/// (run by `Scripts/test/cli-test.sh`) reads too, against the CLI's own functions —
/// so the two halves cannot drift apart without one of the two suites going red. A
/// new case goes into the fixture, never into one side's test.
struct SharedFixtureTests {
    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    private static func load(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: fixtures.appendingPathComponent("\(name)/cases.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func cases(_ fixture: [String: Any]) -> [[String: Any]] {
        fixture["cases"] as? [[String: Any]] ?? []
    }

    private static func temporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("agentbar-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Rule matching and the live-command refusal table

    /// A case without `request` is a Bash request built from `command`, `cwd` and
    /// `agent` — the same expansion the CLI half makes.
    private static func request(of c: [String: Any]) -> [String: Any] {
        if let r = c["request"] as? [String: Any] { return r }
        return ["agent": c["agent"] as? String ?? "claude", "toolName": "Bash",
                "cwd": c["cwd"] as? String ?? "/work/proj",
                "context": ["kind": "bash", "command": c["command"] as? String ?? ""]]
    }

    /// The request file's bytes: `requestText` exactly when the case has one (the
    /// only way to put a character JSONSerialization drops in front of the reader),
    /// otherwise the request serialised.
    private static func approval(of c: [String: Any], in dir: URL) throws -> ApprovalRequest {
        let url = dir.appendingPathComponent("req-\(UUID().uuidString).json")
        if let text = c["requestText"] as? String {
            try Data(raw(text).utf8).write(to: url)
        } else {
            try JSONSerialization.data(withJSONObject: request(of: c)).write(to: url)
        }
        return try #require(ApprovalRequest(fileURL: url))
    }

    /// `$FEFF` is a U+FEFF that has to reach the file as it is. Written as an escape
    /// in the fixture it never would: JSONSerialization drops it while reading the
    /// fixture itself. The CLI half fills it the same way.
    static func raw(_ text: String) -> String {
        text.replacingOccurrences(of: "$FEFF", with: "\u{FEFF}")
    }

    @Test func ruleMatchingAgreesWithTheFixture() throws {
        let fixture = try Self.load("rule-matching")
        let classes = try #require(fixture["refusals"] as? [String: String])
        let sets = try #require(fixture["rulesets"] as? [String: [[String: Any]]])
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Every rule set is a file the app would apply, or the cases prove nothing.
        var rulesets: [String: [RulesStore.Rule]] = [:]
        for (name, rules) in sets {
            let url = dir.appendingPathComponent("\(name).json")
            try JSONSerialization.data(withJSONObject: ["v": 1, "rules": rules]).write(to: url)
            let load = RulesStore.load(url: url)
            guard case .rules(let parsed) = load else {
                Issue.record("rule set \(name) does not load: \(load)"); continue
            }
            rulesets[name] = parsed
        }

        func refusalClass(_ reason: String?) -> String? {
            guard let reason else { return nil }
            if reason.hasPrefix("`"), reason.hasSuffix("` is never approved by a rule") {
                return "never:" + reason.dropFirst().prefix { $0 != "`" }
            }
            return classes.first { reason.hasPrefix($0.value) }?.key ?? "unclassified: \(reason)"
        }

        let all = Self.cases(fixture)
        #expect(all.count > 60)
        for c in all {
            let name = c["name"] as? String ?? "?"
            let expect = try #require(c["expect"] as? [String: Any])
            let rules = try #require(rulesets[c["rules"] as? String ?? ""], "\(name): no rule set")
            let req = try Self.approval(of: c, in: dir)

            #expect(DecisionLedger.shape(of: req) == expect["shape"] as? String, "\(name): shape")
            let verdict = RuleEngine.verdict(for: req, cwd: req.cwd, rules: rules)
            let answers = verdict?.rule.answers == true
            #expect((answers ? verdict?.behavior : "none") == expect["answer"] as? String, "\(name): answer")
            #expect((answers ? nil : verdict?.behavior) == expect["would"] as? String, "\(name): would")
            #expect(verdict?.rule.id == expect["rule"] as? String, "\(name): rule")
            #expect(refusalClass(RuleEngine.refusal(for: req, cwd: req.cwd)) == expect["refusal"] as? String,
                    "\(name): refusal")
        }
    }

    // MARK: - The shape of a call Claude Code decided itself

    @Test func aClaudeCodeDecisionHasTheShapeTheFixtureSays() throws {
        let cases = Self.cases(try Self.load("tool-shape"))
        #expect(cases.count >= 15)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let shape = DecisionLedger.shape(tool: c["tool"] as? String ?? "",
                                             input: c["input"] as? [String: Any] ?? [:])
            #expect(shape == c["shape"] as? String, "\(name)")
        }
    }

    // MARK: - The rules file, whole-file refusals included

    @Test func rulesFileReadingAgreesWithTheFixture() throws {
        let fixture = try Self.load("rules-file")
        let classes = try #require(fixture["classes"] as? [String: [String: String]])
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        for (i, c) in Self.cases(fixture).enumerated() {
            let name = c["name"] as? String ?? "?"
            let expect = try #require(c["expect"] as? [String: Any])
            let url = dir.appendingPathComponent("rules-\(i).json")
            if let text = c["file"] as? String { try Data(Self.raw(text).utf8).write(to: url) }
            let load = RulesStore.load(url: url)
            switch (expect["state"] as? String, load) {
            case ("none", .none):
                break
            case ("rules", .rules(let rules)):
                #expect(rules.map(\.id) == expect["ids"] as? [String], "\(name): ids")
            case ("invalid", .invalid(let why)):
                let cls = expect["class"] as? String ?? ""
                let needle = try #require(classes[cls]?["swift"], "\(name): unknown class \(cls)")
                #expect(why.contains(needle), "\(name): expected \(cls), got “\(why)”")
            default:
                Issue.record("\(name): expected \(expect["state"] ?? "?"), got \(load)")
            }
        }
    }

    // MARK: - wire-disabled

    @Test func wireDisabledReadingAgreesWithTheFixture() throws {
        for c in Self.cases(try Self.load("wire-disabled")) {
            let name = c["name"] as? String ?? "?"
            let home = try Self.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: home) }
            if let text = c["file"] as? String {
                try FileManager.default.createDirectory(at: home.appendingPathComponent(".agentbar"),
                                                        withIntermediateDirectories: true)
                try Data(Self.raw(text).utf8).write(to: WiringPrefs.url(home: home))
            }
            #expect(WiringPrefs.load(home: home).sorted() == c["ids"] as? [String], "\(name)")
        }
    }

    @Test func wireEnabledAgreesWithTheFixture() throws {
        for c in Self.cases(try Self.load("wire-enabled")) {
            let name = c["name"] as? String ?? "?"
            let home = try Self.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: home) }
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".agentbar"),
                                                    withIntermediateDirectories: true)
            if let text = c["disabled"] as? String {
                try Data(Self.raw(text).utf8).write(to: WiringPrefs.url(home: home))
            }
            if let text = c["enabled"] as? String {
                try Data(Self.raw(text).utf8).write(to: WiringPrefs.enabledURL(home: home))
            }
            #expect(WiringPrefs.effectiveDisabled(home: home).sorted() == c["off"] as? [String], "\(name)")
        }
    }

    // MARK: - Unwiring one agent

    /// One shape for comparing JSON: what the file holds, not how it is spaced.
    private static func canonical(_ object: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: object,
                                     options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    private static func backups(of url: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        return names.filter { $0.hasPrefix(url.lastPathComponent + ConfigBackup.marker) }
    }

    @Test func unwiringAgreesWithTheFixture() throws {
        for c in Self.cases(try Self.load("unwire")) {
            let name = c["name"] as? String ?? "?"
            let agent = try #require(c["agent"] as? String)
            let files = try #require(c["files"] as? [String: String])
            let expect = try #require(c["expect"] as? [String: [String: Any]])
            let home = try Self.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: home) }
            for (rel, text) in files {
                let url = home.appendingPathComponent(rel)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            // An empty environment: the runner's own CLAUDE_CONFIG_DIR or COPILOT_HOME
            // must never reach a pass (HookInstallerTests says why).
            let ctx = HookInstaller.Context(home: home, environment: [:], node: "/opt/homebrew/bin/node",
                                            log: home.appendingPathComponent(".agentbar/config-changes.json"),
                                            disabled: [agent])
            _ = HookInstaller.runPass(ctx, preview: false, only: agent)

            for (rel, want) in expect {
                let url = home.appendingPathComponent(rel)
                let now = try? Data(contentsOf: url)
                let kept = Self.backups(of: url)
                if want["unchanged"] as? Bool == true {
                    #expect(now == files[rel].map { Data($0.utf8) }, "\(name): \(rel) was rewritten")
                    #expect(kept.isEmpty, "\(name): \(rel) was backed up for nothing")
                } else if want["removed"] as? Bool == true {
                    #expect(now == nil, "\(name): \(rel) is still there")
                    #expect(kept.count == 1, "\(name): \(rel) was not kept first")
                } else if let text = want["text"] as? String {
                    #expect(now.map { String(decoding: $0, as: UTF8.self) } == text, "\(name): \(rel)")
                    #expect(kept.count == 1, "\(name): \(rel) was not kept first")
                } else if let json = want["json"] {
                    let parsed = now.flatMap { try? JSONSerialization.jsonObject(with: $0) }
                    #expect(parsed.flatMap(Self.canonical) == Self.canonical(json), "\(name): \(rel)")
                    #expect(kept.count == 1, "\(name): \(rel) was not kept first")
                } else {
                    Issue.record("\(name): \(rel) expects nothing the test knows")
                }
            }
        }
    }

    // MARK: - Session rows

    @Test func sessionRowsAgreeWithTheFixture() throws {
        let now = Int(Date().timeIntervalSince1970)
        let live = Int(ProcessInfo.processInfo.processIdentifier)
        for c in Self.cases(try Self.load("session-rows")) {
            let name = c["name"] as? String ?? "?"
            let expect = try #require(c["expect"] as? [String: Any])
            let row = Self.filled(try #require(c["row"] as? String), now: now, live: live)
            let dir = try Self.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("row.json")
            try Data(row.utf8).write(to: url)

            // SessionStore.refresh, decision for decision: unreadable is skipped and
            // left; not live is deleted; never started or hollow is left and not listed.
            let session = Session(fileURL: url)
            let kept = session.map(SessionStore.isLive) ?? true
            let visible = kept && session?.started == true && !(session.map(SessionStore.isHollow) ?? false)
            #expect(kept == expect["kept"] as? Bool, "\(name): kept")
            #expect(visible == expect["visible"] as? Bool, "\(name): visible")
            #expect((session?.agentName ?? "") == expect["agentName"] as? String, "\(name): agentName")
        }
    }

    // MARK: - Hook wiring

    /// The installer's event table and the doctor's verdict, held to the same JSON the
    /// CLI half reads — so `install-hooks` and the app cannot wire different events,
    /// and `doctor` and Diagnostics cannot call the same config different things.
    @Test func hookWiringAgreesWithTheFixture() throws {
        let f = try Self.load("hook-wiring")
        let events = try #require(f["events"] as? [String: [[String: Any]]])
        #expect(Set(events.keys) == Set(HookWiring.agents.keys))
        for (agent, rows) in events {
            let fromFixture = rows.map { r in
                HookWiring.Event(event: r["event"] as? String ?? "", script: r["script"] as? String ?? "",
                                 arg: r["arg"] as? String, matcher: r["matcher"] as? Bool ?? false,
                                 timeout: r["timeout"] as? Int, since: r["since"] as? String)
            }
            #expect(fromFixture == HookWiring.events(for: agent), "\(agent): the event table")
        }
        let cases = Self.cases(f)
        #expect(cases.count >= 20)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let expect = try #require(c["expect"] as? [String: Any])
            let v = HookWiring.verdict(agent: c["agent"] as? String ?? "", text: c["config"] as? String ?? "")
            if expect["status"] as? String == "unparseable" { #expect(v == nil, "\(name)"); continue }
            let verdict = try #require(v, "\(name): parses")
            #expect(verdict.status.rawValue == expect["status"] as? String, "\(name): status")
            #expect(verdict.missing == expect["missing"] as? [String], "\(name): missing")
            #expect(verdict.misplaced == expect["misplaced"] as? [String], "\(name): misplaced")
        }
    }

    /// What each bridge covers is one fact, written in both integration tables.
    @Test func protectionGuardsAgreeWithTheFixture() throws {
        let f = try Self.load("protection-guards")
        let guards = try #require(f["guards"] as? [String: [String: Any]])
        #expect(Set(guards.keys) == Set(Diagnostics.integrations.map(\.id)))
        for i in Diagnostics.integrations {
            let g = try #require(guards[i.id], "\(i.id)")
            #expect(i.guards.stopAt == g["stopAt"] as? String, "\(i.id): stopAt")
            #expect(i.guards.snapshots == g["snapshots"] as? Bool, "\(i.id): snapshots")
            #expect(i.guards.tripwires == g["tripwires"] as? Bool, "\(i.id): tripwires")
            #expect(i.guards.canary.rawValue == g["canary"] as? String, "\(i.id): canary")
        }
    }

    /// AgentBar's own entries in an agent's config hash the same in the app and the
    /// CLI, so a baseline either installer wrote is one the other can check.
    @Test func hookFingerprintsAgreeWithTheFixture() throws {
        let f = try Self.load("hook-fingerprint")
        let cases = Self.cases(f)
        #expect(cases.count >= 15)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let got = HookTamper.fingerprint(agent: c["agent"] as? String ?? "", text: c["config"] as? String)
            #expect(got == c["fingerprint"] as? String, "\(name)")
        }
    }

    /// What a test run is: the away recap says "tests failed" for exactly the
    /// commands the hook labels "Running tests" (`Scripts/hooks/claude/testrun.js`).
    @Test func testRunsAgreeWithTheFixture() throws {
        let cases = Self.cases(try Self.load("test-run"))
        #expect(cases.count >= 15)
        for c in cases {
            let command = c["command"] as? String ?? ""
            #expect(AwayFailure.isTestRun(command) == (c["test"] as? Bool), "\(command)")
        }
    }

    /// The chain through `decisions.jsonl`: the same verdict, and the same first bad
    /// line, as the CLI gets without the key — and with the key, the seals the
    /// fixture's own generator made are checked, so a seal written by one language
    /// verifies in the other.
    @Test func ledgerChainsAgreeWithTheFixture() throws {
        let f = try Self.load("ledger-chain")
        let hex = Array(try #require(f["key"] as? String))
        let key = Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(String(hex[$0...$0 + 1]), radix: 16) ?? 0 })
        let cases = Self.cases(f)
        #expect(cases.count >= 12)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let lines = c["lines"] as? [String] ?? []
            let data = Data(lines.map { $0 + "\n" }.joined().utf8)
            for (expect, k) in [(c["noKey"], nil as Data?), (c["withKey"], key)] {
                let e = expect as? [String: Any] ?? [:]
                let r = LedgerVerify.verify(data, key: k, head: nil)
                let which = k == nil ? "without the key" : "with the key"
                #expect(r.status.rawValue == e["status"] as? String, "\(name), \(which): status")
                if let line = e["line"] as? Int {
                    #expect(r.firstBreak?.line == line, "\(name), \(which): line")
                }
                if let kinds = c["kinds"] as? [String: Int] {
                    #expect(r.kinds == kinds, "\(name), \(which): kinds")
                }
                if let n = c["eventGaps"] as? Int {
                    let named = r.gaps.filter { $0.range(of: #"^line \d+ (records|says)"#, options: .regularExpression) != nil }
                    #expect(named.count == n, "\(name), \(which): event gaps")
                }
            }
        }
    }

    // MARK: - Lanes

    @Test func lanePlanMatchesTheCLI() throws {
        let f = try Self.load("lane-plan")
        for s in f["slugs"] as? [[String: String]] ?? [] {
            #expect(Lanes.slug(agent: s["agent"] ?? "", session: s["session"] ?? "") == s["slug"], "slug \(s)")
        }
        for d in f["folders"] as? [[String: String]] ?? [] {
            #expect(Lanes.folder(top: d["top"] ?? "") == d["folder"], "folder \(d)")
        }
        let cases = Self.cases(f)
        #expect(cases.count >= 7)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let taken = Set(c["existing"] as? [String] ?? [])
            let place = Lanes.place(top: c["top"] as? String ?? "", agent: c["agent"] as? String ?? "",
                                    session: c["session"] as? String ?? "",
                                    branches: Set(c["branches"] as? [String] ?? []), exists: { taken.contains($0) })
            let expect = c["expect"] as? [String: Any] ?? [:]
            if let e = expect["place"] as? [String: String] {
                #expect(place == Lanes.Place(path: e["path"] ?? "", branch: e["branch"] ?? ""), "\(name): place")
            } else {
                #expect(place == nil, "\(name): place")
            }
            #expect(Lanes.files(edits: c["edits"] as? [String] ?? [], top: c["top"] as? String ?? "")
                    == expect["files"] as? [String], "\(name): files")
        }
    }

    /// `$LIVE`, `$DEAD`, `$NOW` and `$NOW-N`, exactly as the CLI half fills them.
    static func filled(_ row: String, now: Int, live: Int) -> String {
        var out = row.replacingOccurrences(of: "$LIVE", with: "\(live)")
            .replacingOccurrences(of: "$DEAD", with: "999999")
        while let r = out.range(of: #"\$NOW-[0-9]+"#, options: .regularExpression) {
            let ago = Int(out[r].dropFirst("$NOW-".count)) ?? 0
            out.replaceSubrange(r, with: "\(now - ago)")
        }
        return out.replacingOccurrences(of: "$NOW", with: "\(now)")
    }
}
