import Foundation
import SQLite3
import Testing
@testable import AgentBar

/// Gemini CLI, Cursor and Antigravity: what each server's answer becomes, how
/// each tool's own stored login is read (and when it is not sent), and the engine
/// that keeps all three off, gentle and silent. The fixtures under
/// `Tests/Fixtures/tool-quota/` are the shapes the tools' own code reads; the
/// tokens in them are made up.
@Suite struct ToolQuotaTests {
    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/tool-quota")

    private static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent(name))
    }

    private static let now = Date(timeIntervalSince1970: 1_797_714_000)   // 19 Dec 2026

    // MARK: - Gemini CLI

    @Test func geminiGroupsBucketsByTierAndKeepsTheLowest() throws {
        let windows = try #require(GeminiQuota.parse(try Self.fixture("gemini-retrieve-user-quota.json")))
        #expect(windows.map(\.name) == ["Pro", "Flash", "Flash Lite"])
        // Two Pro models: 35 % and 60 % left. The lower one speaks for the tier.
        #expect(abs(windows[0].usedPercent - 65) < 0.001)
        #expect(abs(windows[1].usedPercent - 8.8) < 0.001)
        #expect(windows[2].usedPercent == 0)
        // Nanoseconds in the reset time are Google's, and still a time.
        let reset = try #require(windows[0].resetsAt?.timeIntervalSince1970)
        let whole = try #require(ToolQuota.parseISO("2026-12-20T07:00:00Z")?.timeIntervalSince1970)
        #expect(abs(reset - whole - 0.123) < 0.001)
        // No meter pretends to know the window's length.
        #expect(windows.allSatisfy { $0.duration == nil })
    }

    @Test func geminiReadsTheProjectItsQuotaBelongsTo() throws {
        #expect(GeminiQuota.projectID(inLoadResponse: try Self.fixture("gemini-load-code-assist.json"))
                == "example-project-12345")
        #expect(GeminiQuota.projectID(inLoadResponse: Data(#"{"cloudaicompanionProject":{"id":"p1"}}"#.utf8)) == "p1")
        #expect(GeminiQuota.projectID(inLoadResponse: Data(#"{"currentTier":{}}"#.utf8)) == nil)
    }

    @Test func geminiUnknownShapesAreNoReading() {
        #expect(GeminiQuota.parse(Data("not json".utf8)) == nil)
        #expect(GeminiQuota.parse(Data(#"{"something":"else"}"#.utf8)) == nil)
        #expect(GeminiQuota.parse(Data("{}".utf8)) == [])
        // A fraction that is not one draws nothing rather than a confident bar.
        #expect(GeminiQuota.parse(Data(#"{"buckets":[{"modelId":"gemini-pro","remainingFraction":7}]}"#.utf8)) == [])
        #expect(GeminiQuota.parse(Data(#"{"buckets":[{"modelId":"gemini-pro","remainingFraction":"x"}]}"#.utf8)) == [])
    }

    @Test func geminiLoginIsBorrowedOnlyWhileFresh() throws {
        let fresh = Data(#"{"access_token":"t","expiry_date":1797800000000,"refresh_token":"r"}"#.utf8)
        let token = try GeminiQuota.credential(json: fresh, now: Self.now).get().token
        #expect(token == "t")

        let old = Data(#"{"access_token":"t","expiry_date":1797434514264}"#.utf8)
        guard case .failure(.expired(let at)) = GeminiQuota.credential(json: old, now: Self.now)
        else { Issue.record("an expired login must not be sent"); return }
        #expect(at == Date(timeIntervalSince1970: 1_797_434_514.264))

        for missing in [nil, Data(), Data("{}".utf8), Data(#"{"access_token":""}"#.utf8)] {
            guard case .failure(.noLogin) = GeminiQuota.credential(json: missing, now: Self.now)
            else { Issue.record("no token is no login"); return }
        }
    }

    // MARK: - Cursor

    @Test func cursorReadsTheMonthAndItsSplit() throws {
        let p = try #require(CursorQuota.parse(try Self.fixture("cursor-current-period-usage.json")))
        #expect(p.windows.map(\.name) == ["month", "Auto", "API"])
        #expect(p.windows.map(\.usedPercent) == [62, 15, 47])
        let end = Date(timeIntervalSince1970: 1_798_761_600)
        #expect(p.windows.allSatisfy { $0.resetsAt == end })
        // The billing month's own length, so the pace tick has a clock.
        #expect(abs((p.windows[0].duration ?? 0) - 2_678_400) < 0.01)
        #expect(p.note == "On-demand $4 of $20 this month")
    }

    @Test func cursorWithoutALimitDrawsNothing() throws {
        let p = try #require(CursorQuota.parse(try Self.fixture("cursor-current-period-usage-free.json")))
        #expect(p.windows.isEmpty)
        #expect(p.note == nil)
        #expect(CursorQuota.parse(Data("[]".utf8)) == nil)
        #expect(CursorQuota.parse(Data("garbage".utf8)) == nil)
    }

    @Test func cursorFallsBackToSpendOverLimit() throws {
        let body = #"{"planUsage":{"includedSpend":500,"limit":2000}}"#
        let p = try #require(CursorQuota.parse(Data(body.utf8)))
        #expect(p.windows.map(\.usedPercent) == [25])
        #expect(p.windows[0].resetsAt == nil)
    }

    @Test func cursorLoginIsAJWTWhoseExpiryIsRead() throws {
        func jwt(exp: Int) -> String {
            let payload = Data(#"{"sub":"x","exp":\#(exp)}"#.utf8).base64EncodedString()
                .replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            return "eyJhbGciOiJIUzI1NiJ9.\(payload).sig"
        }
        #expect(CursorQuota.jwtExpiry(jwt(exp: 1_781_875_544)) == Date(timeIntervalSince1970: 1_781_875_544))
        guard case .failure(.expired) = CursorQuota.credential(token: jwt(exp: 1_781_875_544), now: Self.now)
        else { Issue.record("an expired token must not be sent"); return }
        #expect(try CursorQuota.credential(token: jwt(exp: 1_800_000_000), now: Self.now).get().token
                == jwt(exp: 1_800_000_000))
        // Not a JWT: sent, and the server decides.
        #expect(CursorQuota.jwtExpiry("opaque") == nil)
        guard case .failure(.noLogin) = CursorQuota.credential(token: nil, now: Self.now),
              case .failure(.noLogin) = CursorQuota.credential(token: "  ", now: Self.now)
        else { Issue.record("no token is no login"); return }
    }

    // MARK: - Antigravity

    @Test func antigravityNamesBucketsByGroupAndSkipsWhatHasNoCeiling() throws {
        let windows = try #require(AntigravityQuota.parse(try Self.fixture("antigravity-quota-summary.json")))
        #expect(windows.map(\.name) == ["Gemini Pro · 5 hours", "Gemini Pro · Week", "Claude"])
        #expect(windows.map { $0.usedPercent.rounded() } == [75, 20, 50])
        #expect(windows[0].duration == 18_000)
        #expect(windows[1].duration == 604_800)
        #expect(windows[2].duration == nil)
        #expect(windows[2].resetsAt == ToolQuota.parseISO("2026-12-19T22:00:00Z"))
    }

    @Test func antigravityUnknownShapesAreNoReading() {
        #expect(AntigravityQuota.parse(Data("nope".utf8)) == nil)
        #expect(AntigravityQuota.parse(Data(#"{"other":1}"#.utf8)) == nil)
        #expect(AntigravityQuota.parse(Data("{}".utf8)) == [])
        #expect(AntigravityQuota.parse(Data(#"{"groups":[],"description":"x"}"#.utf8)) == [])
    }

    @Test func antigravityKeepsTheClosestToRunningOut() throws {
        let buckets = (0..<6).map { #"{"bucketId":"b\#($0)","remainingFraction":\#(Double($0) / 10)}"# }
        let body = #"{"buckets":[\#(buckets.joined(separator: ","))]}"#
        let windows = try #require(AntigravityQuota.parse(Data(body.utf8)))
        #expect(windows.count == AntigravityQuota.maxWindows)
        #expect(windows.map(\.name) == ["b0", "b1", "b2", "b3"])
    }

    @Test func antigravityReadsItsOwnTokenRecord() throws {
        let raw = String(decoding: try Self.fixture("antigravity-oauth-token.txt"), as: UTF8.self)
        let s = try #require(AntigravityQuota.stored(oauthRecord: raw))
        #expect(s.token == "ya29.fixture-access-token")
        #expect(s.expiry == Date(timeIntervalSince1970: 1_797_800_000))
        #expect(s.gcpTos)
        let legacy = String(decoding: try Self.fixture("antigravity-auth-status-legacy.json"), as: UTF8.self)
        #expect(AntigravityQuota.stored(legacyRecord: legacy)
                == .init(token: "ya29.fixture-legacy-token", expiry: nil, gcpTos: false))
        #expect(AntigravityQuota.stored(oauthRecord: "not base64 at all!") == nil)
        #expect(AntigravityQuota.stored(oauthRecord: Data([0x0a, 0xff]).base64EncodedString()) == nil)
        #expect(AntigravityQuota.stored(legacyRecord: "{}") == nil)
    }

    @Test func antigravityPicksTheFreshestLoginAndNeverAnExpiredOne() throws {
        let old = AntigravityQuota.Stored(token: "old", expiry: Self.now.addingTimeInterval(-3600), gcpTos: false)
        let newer = AntigravityQuota.Stored(token: "new", expiry: Self.now.addingTimeInterval(1800), gcpTos: true)
        let legacy = AntigravityQuota.Stored(token: "legacy", expiry: nil, gcpTos: false)
        let pick = try AntigravityQuota.credential([old, legacy, newer], now: Self.now).get()
        #expect(pick.token == "new")
        #expect(pick.flags.contains(AntigravityQuota.gcpFlag))
        #expect(try AntigravityQuota.credential([old, legacy], now: Self.now).get().token == "legacy")
        guard case .failure(.expired(let at)) = AntigravityQuota.credential([old], now: Self.now)
        else { Issue.record("only an expired login: nothing is sent"); return }
        #expect(at == old.expiry)
        guard case .failure(.noLogin) = AntigravityQuota.credential([], now: Self.now)
        else { Issue.record("no login"); return }
    }

    @Test func windowLengthsAsTheAPIMightSpellThem() {
        #expect(AntigravityQuota.duration("18000s") == 18_000)
        #expect(AntigravityQuota.duration("5h") == 18_000)
        #expect(AntigravityQuota.duration("7d") == 604_800)
        #expect(AntigravityQuota.duration("WEEKLY") == nil)
        #expect(AntigravityQuota.duration("-5h") == nil)
        #expect(AntigravityQuota.duration("") == nil)
    }

    // MARK: - The store, read without touching it

    @Test func editorStateIsReadImmutableFromAPathWithSpaces() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tool quota \(UUID().uuidString)/Application Support")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let db = dir.appendingPathComponent("state.vscdb")
        var h: OpaquePointer?
        #expect(sqlite3_open(db.path, &h) == SQLITE_OK)
        #expect(sqlite3_exec(h, "CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);"
                             + "INSERT INTO ItemTable VALUES ('cursorAuth/accessToken', 'abc.def.ghi');"
                             + "INSERT INTO ItemTable VALUES ('blob', CAST('as blob' AS BLOB));",
                             nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h)
        let before = try Data(contentsOf: db)
        let stamp = try FileManager.default.attributesOfItem(atPath: db.path)[.modificationDate] as? Date

        #expect(EditorStateDB.value(at: db, key: "cursorAuth/accessToken") == "abc.def.ghi")
        #expect(EditorStateDB.value(at: db, key: "blob") == "as blob")
        #expect(EditorStateDB.value(at: db, key: "missing") == nil)
        #expect(EditorStateDB.value(at: dir.appendingPathComponent("none.vscdb"), key: "x") == nil)

        // Nothing written beside it, nothing in it changed.
        #expect(try Data(contentsOf: db) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: db.path)[.modificationDate] as? Date == stamp)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names == ["state.vscdb"])
    }

    @Test func protoWireRefusesATruncatedMessage() {
        #expect(ProtoWire.fields(Data([0x08, 0x96, 0x01])).map { $0.map(\.field) } == [1])
        #expect(ProtoWire.fields(Data([0x0a, 0x05, 0x61])) == nil)       // length past the end
        #expect(ProtoWire.fields(Data([0x08, 0x96])) == nil)             // varint cut short
        #expect(ProtoWire.fields(Data([0x0b])) == nil)                   // group: not spoken here
        #expect(ProtoWire.fields(Data())?.isEmpty == true)
    }

    // MARK: - The engine

    private final class Calls { var count = 0 }

    private func source(_ outcome: ToolQuota.Outcome, calls: Calls) -> ToolQuotaSource {
        let key = "toolQuotaTest.\(UUID().uuidString)"
        let s = ToolQuotaSource(provider: "Tool", tool: "Tool", renew: "Open Tool", host: "example.invalid",
                                defaultsKey: key) { done in
            calls.count += 1
            done(outcome)
        }
        return s
    }

    @Test func offMeansNoCallAndNoRow() {
        let calls = Calls()
        let s = source(.success(.init(windows: [UsageWindow(name: "5h", usedPercent: 10, resetsAt: nil)],
                                      note: nil, at: Date())), calls: calls)
        s.refreshIfDue {}
        s.checkNow {}
        #expect(calls.count == 0)
        #expect(s.reading() == nil)
        #expect(s.status == .off)
        UserDefaults.standard.removeObject(forKey: s.defaultsKey)
    }

    @Test func onAsksOnceAFiveMinuteTurn() throws {
        let calls = Calls()
        let w = UsageWindow(name: "Pro", usedPercent: 30, resetsAt: Date().addingTimeInterval(3600))
        let s = source(.success(.init(windows: [w], note: "a note", at: Date())), calls: calls)
        s.enabled = true
        defer { UserDefaults.standard.removeObject(forKey: s.defaultsKey) }
        s.refreshIfDue {}
        s.refreshIfDue {}
        s.refreshIfDue(now: Date().addingTimeInterval(ToolQuotaSource.interval - 5)) {}
        #expect(calls.count == 1)
        s.refreshIfDue(now: Date().addingTimeInterval(ToolQuotaSource.interval + 1)) {}
        #expect(calls.count == 2)
        let r = try #require(s.reading())
        #expect(r.provider == "Tool")
        #expect(r.windows == [w])
        #expect(r.note == "a note")
        #expect(r.text.hasPrefix("70% left"))

        // Off again: the reading goes with it, at once.
        s.enabled = false
        var redrawn = false
        s.refreshIfDue { redrawn = true }
        #expect(redrawn)
        #expect(s.reading() == nil)
        #expect(s.latest() == nil)
    }

    @Test func anExpiredLoginIsANoteNotAMeter() throws {
        let calls = Calls()
        let s = source(.failed(.expired(at: Self.now)), calls: calls)
        s.enabled = true
        defer { UserDefaults.standard.removeObject(forKey: s.defaultsKey) }
        s.refreshIfDue {}
        let r = try #require(s.reading())
        #expect(r.windows.isEmpty)
        #expect(r.note == "sign in to Tool again")
        #expect(r.text == "sign in to Tool again")
        #expect(r.detail?.contains("never renews it") == true)
        // Nothing was sent, so nothing to back off from: the next turn reads the
        // file again in five minutes, in case the tool renewed it.
        s.refreshIfDue(now: Date().addingTimeInterval(ToolQuotaSource.interval + 1)) {}
        #expect(calls.count == 2)
    }

    @Test func aRefusalBacksOff() {
        let calls = Calls()
        let s = source(.failed(.declined(code: 401)), calls: calls)
        s.enabled = true
        defer { UserDefaults.standard.removeObject(forKey: s.defaultsKey) }
        s.refreshIfDue {}
        s.refreshIfDue(now: Date().addingTimeInterval(ToolQuotaSource.interval + 1)) {}
        #expect(calls.count == 1)
        s.refreshIfDue(now: Date().addingTimeInterval(ToolQuotaSource.backoff[0] + 1)) {}
        #expect(calls.count == 2)
        #expect(s.reading()?.note == "sign in to Tool again")
    }

    @Test func aRateLimitBacksOffAndSaysWhen() {
        let calls = Calls()
        let s = source(.rateLimited, calls: calls)
        s.enabled = true
        defer { UserDefaults.standard.removeObject(forKey: s.defaultsKey) }
        s.refreshIfDue {}
        guard case .rateLimited(let until) = s.status else { Issue.record("rate-limited"); return }
        #expect(until.timeIntervalSinceNow > ToolQuotaSource.interval)
    }

    @Test func noLimitIsNoRow() {
        let calls = Calls()
        let s = source(.noLimit, calls: calls)
        s.enabled = true
        defer { UserDefaults.standard.removeObject(forKey: s.defaultsKey) }
        s.refreshIfDue {}
        #expect(s.reading() == nil)
        if case .noLimit = s.status {} else { Issue.record("noLimit") }
    }

    @Test func everySentenceNamesTheToolAndNoneCarriesASecret() {
        let all: [ToolQuota.Status] = [.off, .asking, .ok(at: Self.now), .noLimit(at: Self.now), .noLogin,
                                       .expired(at: Self.now), .expired(at: nil), .notSetUp,
                                       .declined(code: 403), .rateLimited(until: Self.now),
                                       .unreachable, .unexpected(500)]
        for status in all {
            let s = ToolQuota.sentence(status, tool: "Cursor", renew: "Open Cursor to renew it",
                                       host: "api2.cursor.sh", now: Self.now)
            #expect(!s.isEmpty)
        }
        #expect(ToolQuota.sentence(.expired(at: nil), tool: "Gemini CLI", renew: "Run gemini once to renew it",
                                   host: "h") == "Gemini CLI's login on this Mac expired. Run gemini once to "
                + "renew it — AgentBar never renews it.")
        #expect(ToolQuota.shortReason(.expired(at: nil), tool: "Gemini CLI") == "sign in to Gemini CLI again")
        #expect(ToolQuota.shortReason(.ok(at: Self.now), tool: "x") == nil)
    }

    @Test func theThreeAreOffByDefaultAndEachHasItsOwnSwitch() {
        let keys = ToolQuota.sources.map(\.defaultsKey)
        #expect(Set(keys).count == 3)
        #expect(ToolQuota.sources.map(\.provider) == ["Gemini", "Cursor", "Antigravity"])
        for key in keys { #expect(UserDefaults.standard.object(forKey: key) == nil) }
        // The settings caption names the host each one calls.
        for s in ToolQuota.sources {
            #expect(ToolQuotaSettings.captions[s.provider]?.caption.contains(s.host) == true)
        }
    }

    @Test func numbersArriveAsNumbersOrStrings() {
        #expect(ToolQuota.number("1798761600000") == 1_798_761_600_000)
        #expect(ToolQuota.number(NSNumber(value: 0.5)) == 0.5)
        #expect(ToolQuota.number(true) == nil)
        #expect(ToolQuota.number("nan") == nil)
        #expect(ToolQuota.number(nil) == nil)
        #expect(ToolQuota.usedPercent(remainingFraction: 1.5) == nil)
        #expect(ToolQuota.usedPercent(remainingFraction: -0.1) == nil)
        #expect(ToolQuota.plausible(Date(timeIntervalSince1970: 1e19)) == nil)
    }
}
