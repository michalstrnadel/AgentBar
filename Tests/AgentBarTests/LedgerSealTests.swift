import Foundation
import Testing
@testable import AgentBar

/// The seal on `decisions.jsonl`: every way the record can be changed after the
/// fact is caught and named by line, every way it is merely unproven is reported as
/// that and never as tampering, and nothing about it ever stands between a decision
/// and its row.
///
/// Every seal here is made with a `MemoryLedgerKeyStore`: no test reaches the
/// Keychain, and every file is a temporary one, never `~/.agentbar`.
@Suite(.serialized) struct LedgerSealTests {
    private static let now: TimeInterval = 1_789_646_400
    private static let key = Data((0..<32).map { UInt8($0) })

    private func file() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("agentbar-seal-\(UUID().uuidString).jsonl")
    }

    private func sealer(_ store: LedgerKeyStore = MemoryLedgerKeyStore(key: LedgerSealTests.key)) -> LedgerSeal {
        let s = LedgerSeal(store: store)
        s.warm()
        return s
    }

    private func row(_ shape: String = "bash:git status", decision: String = "allow",
                     ts: TimeInterval = LedgerSealTests.now, via: String = "app") -> DecisionLedger.Record {
        var r = DecisionLedger.Record()
        r.ts = ts
        r.agent = "claude"
        r.sessionId = "s1"
        r.cwd = "/repo"
        r.tool = "Bash"
        r.shape = shape
        r.display = "Bash: \(shape)"
        r.decision = decision
        r.via = via
        return r
    }

    private func lines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private func write(_ lines: [String], to url: URL) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private func verify(_ url: URL, _ seal: LedgerSeal) -> LedgerVerify.Report {
        seal.flush()
        return seal.verify(url: url)
    }

    // MARK: - Appending

    @Test func everyRowIsLinkedToTheOneBeforeItAndSealed() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        #expect(DecisionLedger.append([row("bash:ls")], to: url, seal: seal))
        #expect(DecisionLedger.append([row("bash:git push"), row("bash:make", decision: "deny")], to: url, seal: seal))

        let text = try lines(url)
        #expect(text.count == 3)
        let first = try #require(try JSONSerialization.jsonObject(with: Data(text[0].utf8)) as? [String: Any])
        #expect(first["prev"] as? String == "")
        let second = try #require(try JSONSerialization.jsonObject(with: Data(text[1].utf8)) as? [String: Any])
        #expect(second["prev"] as? String == LedgerSeal.hash(Data(text[0].utf8)))
        // The seal is the line's last field, so it can be taken off without
        // re-encoding anything.
        #expect(text.allSatisfy { $0.hasSuffix("\"}") && $0.contains(",\"mac\":\"") })

        let r = verify(url, seal)
        #expect(r.status == .intact)
        #expect(r.rows == 3 && r.sealed == 3 && r.sealsChecked == 3)
        #expect(r.exitCode == 0)
        // The head was kept where the file cannot reach it.
        #expect(seal.head(for: url)?.hash == LedgerSeal.hash(Data(text[2].utf8)))
        #expect(seal.head(for: url)?.line == 3)
        // Readers see decisions, exactly as before.
        #expect(DecisionLedger.read(url: url).map(\.shape) == ["bash:ls", "bash:git push", "bash:make"])
    }

    @Test func aSealComesOffTheWayItWentOn() throws {
        let body = Data(#"{"a":1,"prev":""}"#.utf8)
        let sealed = LedgerSeal.sealed(body, key: Self.key)
        let back = try #require(LedgerSeal.unsealed(sealed))
        #expect(back.body == body)
        #expect(back.mac == LedgerSeal.mac(body, key: Self.key))
        #expect(LedgerSeal.unsealed(body) == nil)
    }

    // MARK: - What a change looks like

    @Test func anEditedRowIsCaughtAtItsLine() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls"), row("bash:rm", decision: "deny"), row("bash:make")], to: url, seal: seal)
        var text = try lines(url)
        text[1] = text[1].replacingOccurrences(of: "\"decision\":\"deny\"", with: "\"decision\":\"allow\"")
        try write(text, to: url)

        let r = verify(url, seal)
        #expect(r.status == .broken)
        #expect(r.firstBreak?.line == 2)
        #expect(r.exitCode == 1)
        #expect(r.summary.hasPrefix("Broken at line 2"))
    }

    /// Re-linking the rest of the file after an edit is exactly what someone without
    /// the key can do. The seals are what they cannot.
    @Test func anEditThatRelinksTheRestIsStillCaught() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls"), row("bash:rm", decision: "deny"), row("bash:make")], to: url, seal: seal)
        var text = try lines(url)
        text[1] = text[1].replacingOccurrences(of: "\"decision\":\"deny\"", with: "\"decision\":\"allow\"")
        var third = try #require(try JSONSerialization.jsonObject(with: Data(text[2].utf8)) as? [String: Any])
        third["prev"] = LedgerSeal.hash(Data(text[1].utf8))
        third["mac"] = nil
        text[2] = String(decoding: try JSONSerialization.data(withJSONObject: third, options: [.sortedKeys]), as: UTF8.self)
        try write(text, to: url)

        let r = verify(url, seal)
        #expect(r.status == .broken)
        #expect(r.firstBreak?.line == 2)
        // Without the key the links alone hold — which is why the CLI says partial,
        // not intact, about seals it cannot check.
        let blind = LedgerVerify.verify(try Data(contentsOf: url), key: nil, head: nil)
        #expect(blind.status == .partial)
    }

    @Test func twoRowsSwappedAreCaught() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls"), row("bash:rm"), row("bash:make")], to: url, seal: seal)
        let text = try lines(url)
        try write([text[0], text[2], text[1]], to: url)
        let r = verify(url, seal)
        #expect(r.status == .broken)
        #expect(r.firstBreak?.line == 2)
    }

    @Test func aRowTakenOutOfTheMiddleIsCaught() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls"), row("bash:rm"), row("bash:make")], to: url, seal: seal)
        let text = try lines(url)
        try write([text[0], text[2]], to: url)
        #expect(verify(url, seal).firstBreak?.line == 2)
    }

    /// The tail is the one cut the links cannot see: what is left still links. The
    /// head in the Keychain is what says something is missing.
    @Test func aCutTailIsCaughtByTheHead() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls"), row("bash:rm"), row("bash:make")], to: url, seal: seal)
        seal.flush()
        let text = try lines(url)
        try write(Array(text.prefix(2)), to: url)

        #expect(LedgerVerify.verify(try Data(contentsOf: url), key: Self.key, head: nil).status == .intact)
        let r = verify(url, seal)
        #expect(r.status == .broken)
        #expect(r.firstBreak?.line == 0)
        #expect(r.summary.contains("cut short or replaced"))
    }

    @Test func aDeletedLedgerIsCaughtByTheHead() throws {
        let url = file()
        let seal = sealer()
        DecisionLedger.append([row()], to: url, seal: seal)
        seal.flush()
        try FileManager.default.removeItem(at: url)
        let r = verify(url, seal)
        #expect(r.status == .broken)
        #expect(r.summary.contains("gone or empty"))
    }

    // MARK: - Pruning

    @Test func aPrunedLedgerStillVerifies() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        let now = Self.now
        DecisionLedger.append([row("bash:old", ts: now - 40 * 86_400), row("bash:ls", ts: now - 3_600)],
                              to: url, seal: seal, now: now - 3_600)
        DecisionLedger.append([row("bash:make", ts: now - 60)], to: url, seal: seal, now: now - 60)
        DecisionLedger.prune(url: url, now: now, seal: seal)

        let text = try lines(url)
        #expect(text.count == 3)
        let cp = try #require(try JSONSerialization.jsonObject(with: Data(text[0].utf8)) as? [String: Any])
        #expect(cp["kind"] as? String == "checkpoint")
        #expect(cp["reason"] as? String == "prune")
        #expect(cp["dropped"] as? Int == 1)
        #expect(cp["prior"] as? String == "intact")
        #expect(DecisionLedger.read(url: url).map(\.shape) == ["bash:ls", "bash:make"])

        let r = verify(url, seal)
        #expect(r.status == .intact)
        #expect(r.checkpoints.map(\.reason) == ["prune"])
        #expect(r.sealed == 3)
        // …and the record keeps growing from it.
        DecisionLedger.append([row("bash:next")], to: url, seal: seal, now: now)
        #expect(verify(url, seal).status == .intact)
    }

    /// A prune rewrites every row it keeps. If that re-sealed an edited record as
    /// good, waiting for the next prune would launder any edit.
    @Test func aPruneDoesNotLaunderAnEdit() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        let now = Self.now
        DecisionLedger.append([row("bash:old", ts: now - 40 * 86_400), row("bash:rm", decision: "deny", ts: now - 60)],
                              to: url, seal: seal, now: now - 60)
        var text = try lines(url)
        text[1] = text[1].replacingOccurrences(of: "\"decision\":\"deny\"", with: "\"decision\":\"allow\"")
        try write(text, to: url)
        DecisionLedger.prune(url: url, now: now, seal: seal)

        let r = verify(url, seal)
        #expect(r.status == .broken)
        #expect(r.firstBreak?.line == 1)
        #expect(r.summary.contains("already broken"))
        // A second prune carries it forward.
        DecisionLedger.append([row("bash:x", ts: now - 50 * 86_400)], to: url, seal: seal, now: now)
        DecisionLedger.prune(url: url, now: now, seal: seal)
        #expect(verify(url, seal).status == .broken)
    }

    /// A row this version cannot read is kept word for word ahead of the checkpoint,
    /// which freezes it under the seal.
    @Test func aPruneKeepsWhatItCannotReadAboveTheCheckpoint() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        let future = #"{"v":9,"ts":1,"kind":"something newer"}"#
        try write([future], to: url)
        DecisionLedger.append([row("bash:old", ts: Self.now - 40 * 86_400)], to: url, seal: seal)
        DecisionLedger.prune(url: url, now: Self.now, seal: seal)
        let text = try lines(url)
        #expect(text.first == future)
        #expect(text.count == 2)
        let r = verify(url, seal)
        #expect(r.status == .intact)
        #expect(r.preChain == 1)
        try write([#"{"v":9,"ts":2,"kind":"something newer"}"#, text[1]], to: url)
        #expect(verify(url, seal).firstBreak?.line == 2)
    }

    // MARK: - Rows from before the chain

    @Test func rowsFromBeforeTheChainAreNotTampering() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = [#"{"decision":"allow","shape":"bash:ls","ts":1789646000,"v":1}"#,
                   #"{"decision":"deny","shape":"bash:rm","ts":1789646100,"v":1}"#]
        try write(old, to: url)
        let blind = LedgerVerify.verify(try Data(contentsOf: url), key: nil, head: nil)
        #expect(blind.status == .partial)
        #expect(blind.summary.contains("the chain has not begun: 2 rows"))

        let seal = sealer()
        DecisionLedger.append([row("bash:make")], to: url, seal: seal)
        let text = try lines(url)
        #expect(text.count == 4)
        #expect(text[2].contains("\"reason\":\"start\""))
        let r = verify(url, seal)
        #expect(r.status == .intact)
        #expect(r.preChain == 2)
        #expect(r.summary.contains("2 from before the chain began"))
        // Frozen from the moment the chain began.
        try write([old[0].replacingOccurrences(of: "allow", with: "deny"), old[1], text[2], text[3]], to: url)
        let edited = verify(url, seal)
        #expect(edited.status == .broken)
        #expect(edited.firstBreak?.line == 3)
    }

    /// A row from an older writer after the chain began is a gap, not a break: the
    /// next row links to it, but nothing vouches for what came before it.
    @Test func anUnlinkedRowInsideTheChainIsAGap() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls")], to: url, seal: seal)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"{"decision":"allow","shape":"bash:old","ts":1,"v":1}"# + "\n").utf8))
        try handle.close()
        seal.forgetTail(of: url)
        DecisionLedger.append([row("bash:make")], to: url, seal: seal)
        let r = verify(url, seal)
        #expect(r.status == .partial)
        #expect(r.unlinked == 1)
        #expect(r.exitCode == 2)
    }

    // MARK: - No key

    /// The Keychain saying no must change nothing about the row or the answer:
    /// the row goes in, linked and unsealed, and is reported as exactly that.
    @Test func noKeyMeansAnUnsealedRowAndNothingElse() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer(UnavailableLedgerKeyStore(reason: "the keychain is locked"))
        let r = row("bash:git push")
        #expect(DecisionLedger.append([r], to: url, seal: seal))
        #expect(DecisionLedger.read(url: url) == [r])
        let text = try lines(url)
        #expect(text.count == 1)
        #expect(!text[0].contains("\"mac\""))
        #expect(text[0].contains("\"prev\":\"\""))
        let report = verify(url, seal)
        #expect(report.status == .partial)
        #expect(report.unsealedTail == 1)
        #expect(seal.trouble?.contains("the keychain is locked") == true)
    }

    /// The rule path: `recordNow` is the row an answer nobody clicked may not exist
    /// without. In a test process the shared seal has no key at all, and the row
    /// must still be written and the call still say so.
    @Test func aRulesRowIsWrittenWithoutAKey() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let json = #"{"sessionId":"s1","agent":"claude","toolName":"Bash","display":"Bash: ls","toolInputPretty":"{}","context":{"kind":"bash","command":"ls"},"pid":1,"hookPid":2,"ts":1789646370}"#
        let reqURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("req-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: reqURL)
        defer { try? FileManager.default.removeItem(at: reqURL) }
        let request = try #require(ApprovalRequest(fileURL: reqURL))
        #expect(LedgerSeal.shared.key == nil)
        let ok = DecisionLedger(url: url).recordNow("allow", request: request, session: nil,
                                                    via: "rule", rule: "r-1", now: Self.now)
        #expect(ok)
        let rows = DecisionLedger.read(url: url)
        #expect(rows.count == 1 && rows[0].decision == "allow" && rows[0].rule == "r-1")
    }

    /// The CLI has no key: its rows go in linked, and the app's next sealed row
    /// covers them, so the record is whole again.
    @Test func unsealedRowsAreCoveredByTheNextSeal() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let blind = sealer(UnavailableLedgerKeyStore(reason: "the CLI"))
        DecisionLedger.append([row("bash:ls", via: "cli")], to: url, seal: blind)
        let seal = sealer()
        DecisionLedger.append([row("bash:make")], to: url, seal: seal)
        let r = verify(url, seal)
        #expect(r.status == .intact)
        #expect(r.unsealed == 1 && r.unsealedTail == 0)
        #expect(r.summary.contains("1 written without the key, each covered by a later seal"))
    }

    /// A key made fresh over a file sealed with another: what came before is
    /// unverifiable, said so, and never called an edit.
    @Test func aNewKeyStartsANewSegment() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = sealer()
        DecisionLedger.append([row("bash:ls"), row("bash:rm")], to: url, seal: first)
        let second = sealer(MemoryLedgerKeyStore())
        DecisionLedger.append([row("bash:make")], to: url, seal: second)
        let text = try lines(url)
        #expect(text.count == 4)
        #expect(text[2].contains("\"reason\":\"rekey\""))
        let r = verify(url, second)
        #expect(r.status == .partial)
        #expect(r.oldKey == 2)
        #expect(r.firstBreak == nil)
    }

    /// The Keychain item deleted and made again: the old head goes with the old key,
    /// so the old seals read as unverifiable — before the next append, and after a
    /// prune, which does not re-seal rows whose seals it could not check.
    @Test func aDeletedKeyIsUnprovenNotTampered() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MemoryLedgerKeyStore(key: Self.key)
        let first = sealer(store)
        DecisionLedger.append([row("bash:old", ts: Self.now - 40 * 86_400), row("bash:ls"), row("bash:rm")],
                              to: url, seal: first)
        first.flush()
        store.deleteKey()
        let second = sealer(store)
        let before = verify(url, second)
        #expect(before.status == .partial)
        #expect(before.oldKey == 3)

        DecisionLedger.prune(url: url, now: Self.now, seal: second)
        let after = verify(url, second)
        #expect(after.status == .partial)
        #expect(after.firstBreak == nil)
        #expect(after.unsealed == 2)
        #expect(!(try lines(url)).dropFirst().contains { $0.contains("\"mac\"") })
    }

    /// A torn last line (no newline) does not swallow the next row.
    @Test func aTornLastLineDoesNotEatTheNextRow() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls")], to: url, seal: seal)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"shape":"bash:incomp"#.utf8))
        try handle.close()
        seal.forgetTail(of: url)
        DecisionLedger.append([row("bash:make")], to: url, seal: seal)
        #expect(DecisionLedger.read(url: url).map(\.shape) == ["bash:ls", "bash:make"])
        let r = verify(url, seal)
        #expect(r.unlinked == 1)
        #expect(r.firstBreak == nil)
    }

    // MARK: - What leaves with the record

    @Test func theReceiptQuotesTheHeadForItsPeriod() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row("bash:ls", ts: Self.now - 100)], to: url, seal: seal, now: Self.now - 100)
        DecisionLedger.append([row("bash:late", ts: Self.now + 100)], to: url, seal: seal, now: Self.now + 100)
        let r = verify(url, seal)
        let stamp = try #require(LedgerVerify.stamp(r, from: Self.now - 1_000, to: Self.now))
        #expect(stamp.status == .intact)
        #expect(stamp.rows == 1 && stamp.sealed == 1)
        #expect(stamp.head == String(r.marks[0].hash.prefix(12)))

        var w = WrapDemo.wrap(.today)
        w.ledger = stamp
        let lines = ReceiptRenderer.lines(w)
        #expect(lines.contains(.pair("RECORD", "INTACT")))
        #expect(lines.contains(.item("chain head", stamp.head)))
        #expect(lines.contains(.note("check: agentbar ledger verify")))
    }

    @Test func theJSONLExportNamesTheHead() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        DecisionLedger.append([row()], to: url, seal: seal)
        let r = verify(url, seal)
        let out = DecisionLedger.jsonl(DecisionLedger.read(url: url), generator: "test", since: nil, chain: r)
        let header = try #require(try JSONSerialization.jsonObject(with: Data(out.split(separator: "\n")[0].utf8)) as? [String: Any])
        let chain = try #require(header["chain"] as? [String: Any])
        #expect(chain["head"] as? String == r.head)
        #expect(chain["state"] as? String == "intact")
        #expect((chain["verify"] as? String)?.contains("agentbar ledger verify") == true)
    }

    @Test func diagnosticsSaysWhereItBroke() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agentbar-seal-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let base = home.appendingPathComponent(".agentbar")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent("decisions.jsonl")
        let seal = sealer()
        #expect(Diagnostics.ledgerCheck(base: base, seal: seal).status == .skipped)
        DecisionLedger.append([row("bash:ls"), row("bash:rm")], to: url, seal: seal)
        seal.flush()
        #expect(Diagnostics.ledgerCheck(base: base, seal: seal).status == .ok)
        var text = try lines(url)
        text[0] = text[0].replacingOccurrences(of: "bash:ls", with: "bash:la")
        try write(text, to: url)
        let c = Diagnostics.ledgerCheck(base: base, seal: seal)
        #expect(c.id == "ledger.chain")
        #expect(c.status == .fail)
        #expect(c.detail?.contains("line 1") == true)
    }

    /// The verdict the app leaves for the CLI names the line it checked through.
    @Test func theVerdictIsLeftForTheCLI() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agentbar-seal-v-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("decisions.jsonl")
        let seal = sealer()
        DecisionLedger.append([row(), row("bash:ls")], to: url, seal: seal)
        seal.flush()
        let r = seal.verifyAndRecord(url: url, now: Self.now)
        let data = try Data(contentsOf: LedgerSeal.verifiedURL(for: url))
        let o = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(o["status"] as? String == "intact")
        #expect(o["line"] as? Int == 2)
        #expect(o["hash"] as? String == r.head)
        #expect(o["sealsChecked"] as? Int == 2)
    }
}
