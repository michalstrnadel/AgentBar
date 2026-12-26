import CryptoKit
import Foundation
import Testing
@testable import AgentBar

/// Notifications to the iPhone: what earns one, what they carry, and what Apple's
/// answers do. Apple here is a closure; nothing in this file can reach a network.
@Suite struct PhonePushTests {
    private final class Apple {
        var got: [URLRequest] = []
        var answer: (URLRequest) -> PushRoute.Got? = { _ in (200, [:], Data()) }
        var bodies: [[String: Any]] { got.map { (try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data())) as? [String: Any] ?? [:] } }
        func kinds() -> [String] { got.map { $0.value(forHTTPHeaderField: "apns-push-type") ?? "" } }
        static func no(_ status: Int, _ reason: String, _ headers: [String: String] = [:]) -> PushRoute.Got {
            (status, headers, Data(#"{"reason":"\#(reason)"}"#.utf8))
        }
    }

    private let dir: URL
    private let apple = Apple()
    private let pairings: PhonePairings
    private let phone = PhonePairing(id: "phone", name: "iPhone", key: LinkRandom.bytes(32), signingKey: Data(), pairedAt: 0)
    private let device = String(repeating: "ab", count: 32), live = String(repeating: "cd", count: 80), begin = String(repeating: "ef", count: 80)
    /// A Tuesday, mid-morning.
    private let clock = Clock()
    private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    init() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agentbar-push-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pairings = PhonePairings(file: dir.appendingPathComponent("phones.json"))
        pairings.add(phone)
    }

    private static func key() throws -> ApplePushKey {
        try ApplePushKey(pem: P256.Signing.PrivateKey().pemRepresentation, keyID: "ABCDE12345", teamID: "team123456")
    }

    private func wish(_ change: (inout LinkPushWish) -> Void = { _ in }) -> LinkPushWish {
        var w = LinkPushWish(token: device)
        change(&w)
        return w
    }

    private func route(_ key: ApplePushKey?) -> PushRoute {
        let apple = self.apple, clock = self.clock
        let r = PushRoute(key: key, host: { URL(string: "https://\($0).invalid") }, carry: { q, done in apple.got.append(q); done(apple.answer(q)) })
        r.relay = { "" }
        r.now = { clock.now }
        return r
    }

    /// Everything around it still: away, nobody connected, nothing recorded.
    private func engine(_ w: LinkPushWish?, key: ApplePushKey? = nil, noKey: Bool = false) throws -> PhonePush {
        if let w { pairings.setWish(w, for: "phone") }
        let clock = self.clock
        let p = PhonePush(pairings: pairings, route: route(noKey ? nil : try key ?? Self.key()), file: dir.appendingPathComponent("told.json"))
        p.enabled = { true }; p.isAway = { true }; p.isLooking = { _ in false }; p.now = { clock.now }; p.summary = { _, _ in "" }
        p.fleet = { FleetState.make(sessions: $0, requests: $1, paused: false, awakeUntil: nil, now: $2) }
        return p
    }

    private func session(_ id: String = "s1", _ state: String = "thinking", project: String = "repo", label: String = "build") throws -> Session {
        let url = dir.appendingPathComponent(id + ".json")
        try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": state, "started": true, "ts": 1_000, "project": project,
                                                    "label": label, "pid": 1, "sessionId": id, "cwd": "/Users/x/" + project]).write(to: url)
        return try #require(Session(fileURL: url))
    }

    private func request(_ name: String = "r1", pid: Int = 2, command: String = "swift test", context: [String: Any]? = nil) throws -> ApprovalRequest {
        let url = dir.appendingPathComponent(name + ".json")
        try JSONSerialization.data(withJSONObject: ["sessionId": "s1", "agent": "claude", "toolName": "Bash", "display": command, "cwd": "/Users/x/repo",
                                                    "context": context ?? ["kind": "bash", "command": command], "pid": 1, "hookPid": pid, "ts": 1_000]).write(to: url)
        return try #require(ApprovalRequest(fileURL: url))
    }

    private func note(_ i: Int) throws -> LinkPushNote {
        let sealed = try #require(apple.bodies[i][LinkPushSeal.field] as? String)
        return try #require(LinkPushSeal.open(sealed, key: LinkPushSeal.key(pairing: phone.key)))
    }
    private func aps(_ i: Int) throws -> [String: Any] { try #require(apple.bodies[i]["aps"] as? [String: Any]) }

    // MARK: - A request

    @Test func aRequestIsToldOnceSealedAndTakenBack() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request(command: "swift test --secret-flag")
        var asked: [ApprovalRequest] = []
        p.sessions = { [s] }; p.requests = { asked }
        p.begin(); p.look()
        #expect(apple.got.isEmpty)
        asked = [r]
        p.look(); p.look()
        #expect(apple.got.count == 1)

        let q = apple.got[0]
        var clear = apple.bodies[0]
        clear[LinkPushSeal.field] = nil      // base64 may spell anything
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: clear), as: UTF8.self)
        #expect(q.url?.absoluteString == "https://production.invalid/3/device/" + device)
        #expect(q.value(forHTTPHeaderField: "apns-topic") == "com.michalstrnadel.agentbar.phone")
        #expect(q.value(forHTTPHeaderField: "apns-priority") == "10")
        #expect((q.value(forHTTPHeaderField: "apns-collapse-id") ?? "").count == 32)
        #expect(q.value(forHTTPHeaderField: "apns-expiration") == "1800003600")
        for word in ["secret-flag", "repo", "Claude", "s1"] { #expect(!raw.contains(word)) }
        let a = try aps(0)
        #expect((a["alert"] as? [String: String]) == ["title": "AgentBar", "body": LinkPushSeal.cover])
        #expect(a["mutable-content"] as? Int == 1 && a["category"] as? String == "ask" && a["badge"] as? Int == 1)
        #expect(a["interruption-level"] as? String == "time-sensitive")
        let n = try note(0)
        #expect(n.title == "Claude wants to run a command" && n.project == "repo" && n.wants == .command && n.body == "swift test --secret-flag")
        #expect(n.ask == PhoneSnapshot.ask(r, project: "repo").id && n.waiting == 1 && n.agent == "claude")

        asked = []
        p.look()
        clock.now += 2
        p.look(); p.look()
        #expect(apple.kinds() == ["alert", "background"])
        #expect(try note(1).gone == [n.ask])
        #expect(try aps(1).keys.sorted() == ["content-available"])
        #expect(apple.got[1].value(forHTTPHeaderField: "apns-priority") == "5")
    }

    @Test func anAgentInCirclesIsToldOnceAndOnlyToWhoAsked() throws {
        var s = try session("s1", "tool")
        s.stuck = Stuck(kind: .test, count: 5, id: "test|1")
        // A phone from before does not ask for it.
        let old = try engine(wish())
        old.sessions = { [s] }; old.begin(); old.look()
        #expect(apple.got.isEmpty)
        let p = try engine(wish { $0.stuck = true; $0.discreet = true })
        p.sessions = { [s] }
        p.begin(); p.look(); p.look()
        #expect(apple.got.count == 1)
        let n = try note(0)
        #expect(n.kind == .failed && n.stuck == true && n.id == "stuck|s1" && !n.body.contains("test"))
        s.stuck = nil
        p.look(); clock.now += 2; p.look()
        #expect(apple.kinds() == ["alert", "background"])
        #expect(try note(1).gone == ["stuck|s1"])
    }

    @Test func aRestartTellsNothingTwice() throws {
        let s = try session("s1", "permission"), r = try request()
        for _ in 0 ..< 2 {
            let p = try engine(wish())
            p.sessions = { [s] }; p.requests = { [r] }
            p.begin(); p.look()
        }
        #expect(apple.got.count == 1)
    }

    @Test func theSameFileWithAnotherRequestIsAnotherRequest() throws {
        let p = try engine(wish()), s = try session("s1", "permission")
        var asked = [try request(pid: 2)]
        p.sessions = { [s] }; p.requests = { asked }
        p.begin(); p.look()
        asked = [try request(pid: 3)]
        p.look()
        #expect(apple.kinds() == ["alert", "alert"])
        // The old banner goes with the new one, in one push.
        #expect(try note(1).gone == [try note(0).ask])
    }

    @Test func nobodyIsToldWhatTheyAreLookingAt() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        var here = true, away = false
        p.sessions = { [s] }; p.requests = { [r] }; p.isLive = { _ in here }; p.isAway = { away }
        p.begin(); p.look()
        // The app was closed at once: it was not seen.
        here = false; away = true
        clock.now += 5
        p.look()
        #expect(apple.got.count == 1)
    }

    @Test func aRequestThatStayedOnThePhoneIsNotToldLater() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        var here = true
        p.sessions = { [s] }; p.requests = { [r] }; p.isLive = { _ in here }
        p.begin(); p.look()
        clock.now += 25
        p.look()
        here = false
        p.look()
        #expect(apple.got.isEmpty)
    }

    @Test func atTheMacItWaitsUntilTheyLeave() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        var away = false
        p.sessions = { [s] }; p.requests = { [r] }; p.isAway = { away }
        p.begin(); p.look()
        #expect(apple.got.isEmpty)
        away = true
        p.look()
        #expect(apple.got.count == 1)
    }

    @Test func alwaysIsAlsoWhileTheMacIsInUse() throws {
        let p = try engine(wish { $0.onlyAway = false; $0.startToken = begin }), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }; p.isAway = { false }
        p.begin(); p.look(); p.look()
        #expect(apple.kinds() == ["alert", "liveactivity"])
    }

    /// The terminal was in front when it asked, and the person went to the sofa.
    @Test func alwaysReachesWhoLeftTheTerminalInFront() throws {
        let p = try engine(wish { $0.onlyAway = false }), s = try session("s1", "permission"), r = try request()
        var looking = true
        p.sessions = { [s] }; p.requests = { [r] }; p.isAway = { false }; p.isLooking = { _ in looking }
        p.begin(); p.look()
        #expect(apple.got.isEmpty)
        looking = false
        p.look(); p.look()
        #expect(apple.got.count == 1)
    }

    /// The choice counts for what already waits, without waiting for the next request.
    @Test func choosingAlwaysTellsWhatAlreadyWaits() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }; p.isAway = { false }
        p.begin(); p.look()
        #expect(apple.got.isEmpty)
        p.wish(wish { $0.onlyAway = false }, from: "phone")
        p.look()
        #expect(apple.got.count == 1 && pairings.all.first?.wish?.onlyAway == false)
    }

    @Test func wishesAreKept() throws {
        let s = try session("s1", "permission"), r = try request()
        let minute = (Int(clock.now.timeIntervalSince1970) / 60) % 1440
        for (what, w) in [("kind off", wish { $0.kinds = [.failed] }), ("muted", wish { $0.mutedUntil = 1_800_000_100 }),
                          ("project", wish { $0.mutedProjects = ["repo"] }), ("no token", wish { $0.token = "" }),
                          ("quiet hours", wish { $0.quietFrom = minute - 5; $0.quietTo = minute + 5 })] {
            let p = try engine(w)
            p.sessions = { [s] }; p.requests = { [r] }
            p.begin(); p.look()
            #expect(apple.got.isEmpty, "\(what)")
        }
        let p = try engine(wish { $0.quietFrom = minute - 5; $0.quietTo = minute + 5; $0.waitsThroughQuiet = true })
        p.sessions = { [s] }; p.requests = { [r] }
        p.begin(); p.look()
        #expect(apple.got.count == 1)
    }

    @Test func switchedOffNothingLeaves() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }; p.enabled = { false }
        p.begin(); p.look(); p.tripped(["wire": "loop"])
        #expect(apple.got.isEmpty)
    }

    // MARK: - What it says

    @Test func theCategoriesSayWhatCanBeDoneFromTheBanner() throws {
        func said(_ r: ApprovalRequest, discreet: Bool = false) -> PhonePushWords.Said { PhonePushWords.waits(r, project: "repo", discreet: discreet) }
        #expect(said(try request()).category == .ask)
        let far = said(try request(command: "sudo ls /etc"))
        #expect(far.category == .askFar && far.note.body == "sudo ls /etc")
        let asks: [String: Any] = ["kind": "question", "questions": [["question": "Which one?", "header": "", "multiSelect": false,
                                                                    "options": [["label": "A", "description": ""]]]]]
        #expect(said(try request(context: asks)).category == .news)
        #expect(said(try request(context: asks)).note.body == "Which one?")
        let quiet = said(try request(command: "deploy --token hunter2"), discreet: true)
        #expect(quiet.note.title == "Claude wants to run a command" && !quiet.note.body.contains("hunter2"))
        #expect(quiet.category == .ask)
        // A change reads as one, and discreet it does not name the file.
        let edit = try request(context: ["kind": "diff", "old": "a\nb", "new": "a\nc"])
        #expect(said(edit).note.body == "a\n− b\n+ c" || said(edit).note.body.contains("− b\n+ c"))
        #expect(said(edit, discreet: true).note.title == "Claude wants to edit a file")
    }

    @Test func aFailureIsToldOnItsEdge() throws {
        let p = try engine(wish())
        var s = try session("s1", "error")
        p.sessions = { [s] }
        p.begin(); p.look()
        #expect(apple.got.isEmpty)   // it had failed before anyone looked
        s = try session("s1", "thinking"); p.look()
        s = try session("s1", "error"); p.look(); p.look()
        #expect(apple.got.count == 1)
        #expect(try note(0).kind == .failed && note(0).body == "The turn ended with an error: build")
        #expect(try aps(0)["category"] as? String == "news" && aps(0)["interruption-level"] as? String == "active")
    }

    @Test func aTripwireIsAnAlarmOnceInTenMinutes() throws {
        let p = try engine(wish { $0.discreet = true }), s = try session()
        p.sessions = { [s] }
        p.begin()
        let trip: [String: Any] = ["wire": "canary", "session": "s1", "what": "~/.aws/credentials", "action": "paused"]
        p.tripped(trip); p.tripped(trip)
        #expect(apple.got.count == 1)
        #expect(try aps(0)["interruption-level"] as? String == "active" && aps(0)["sound"] != nil)
        #expect(try note(0).body == "A tripwire fired. Everything is stopped" && note(0).project == "repo")
        clock.now += 700
        p.tripped(trip)
        #expect(apple.got.count == 2)
    }

    @Test func whatAnAgentShowsIsToldOnceInAWhile() throws {
        let p = try engine(wish { $0.kinds = [.shown]; $0.discreet = false })
        p.begin()
        let s = LinkShow(id: "p1", ts: 1, title: "The new page", note: "", agent: "claude", session: "s1", project: "repo", width: 10, height: 10, port: nil)
        p.shown(s); p.shown(s)
        #expect(apple.got.count == 1)
        #expect(try note(0).title == "Claude in repo" && note(0).body == "The new page" && note(0).show == "p1")
        clock.now += 130
        p.shown(s)
        #expect(apple.got.count == 2)
    }

    @Test func allQuietIsToldOnceWhenAllOfItIsOver() throws {
        let p = try engine(wish { $0.kinds = [.quiet] })
        p.summary = { _, _ in "3 sessions · 1h" }
        var s = try session()
        p.sessions = { [s] }
        p.begin(); p.look()
        s = try session("s1", "done")
        for _ in 0 ..< 12 { p.look(); clock.now += 15 }
        #expect(apple.got.count == 1)
        #expect(try note(0).title == "All quiet" && note(0).body == "3 sessions · 1h")
    }

    @Test func aLimitReached() throws {
        let p = try engine(wish { $0.kinds = [.limit] })
        p.begin()
        func reading(_ used: Double) -> UsageCenter.Reading {
            .init(provider: "Codex", text: "", windows: [UsageWindow(name: "5h", usedPercent: used, resetsAt: nil)], asOf: clock.now)
        }
        p.usageChanged([reading(80)]); p.usageChanged([reading(100)]); p.usageChanged([reading(100)])
        #expect(apple.got.count == 1)
        #expect(try note(0).kind == .limit)
    }

    // MARK: - Apple's answers

    @Test func aDeadTokenIsForgotten() throws {
        for no in [Apple.no(410, "Unregistered"), Apple.no(400, "BadDeviceToken")] {
            let p = try engine(wish()), s = try session("s1", "permission"), r = try request("r\(no.status)")
            p.sessions = { [s] }; p.requests = { [r] }
            apple.answer = { _ in no }
            p.begin(); p.look()
            #expect(pairings.all.first?.wish?.token == "")
            #expect(p.state.ready)
        }
    }

    @Test func aRefusedKeyIsSaidAndNotTriedAgainAndAgain() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }
        apple.answer = { _ in Apple.no(403, "InvalidProviderToken") }
        p.begin()
        for _ in 0 ..< 5 { p.look(); clock.now += 15 }
        #expect(apple.got.count == 1)
        #expect(!p.state.ready && p.state.problem.contains("Key ID and Team ID"))
        // A new key, and what still waits is told after all.
        apple.answer = { _ in (200, [:], Data()) }
        p.use(try Self.key()); p.look()
        #expect(apple.got.count == 2 && p.state.ready)
    }

    @Test func anExpiredSignatureIsMadeAgainOnce() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }
        apple.answer = { _ in Apple.no(403, "ExpiredProviderToken") }
        p.begin(); p.look()
        #expect(apple.got.count == 2)
        #expect(Set(apple.got.map { $0.value(forHTTPHeaderField: "authorization") }).count == 2)
    }

    @Test func aBusyAppleIsAskedAgainLater() throws {
        let p = try engine(wish()), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }
        apple.answer = { _ in Apple.no(503, "ServiceUnavailable", ["retry-after": "40"]) }
        p.begin(); p.look()
        clock.now += 30; p.look()
        #expect(apple.got.count == 1)
        apple.answer = { _ in (200, [:], Data()) }
        clock.now += 15; p.look(); p.look()
        #expect(apple.got.count == 2)
    }

    @Test func withoutAKeyItWaitsForOne() throws {
        let p = try engine(wish(), noKey: true), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }
        p.begin(); p.look()
        #expect(apple.got.isEmpty && !p.state.ready && p.state.problem.contains("Apple push key"))
        p.use(try Self.key()); p.look()
        #expect(apple.got.count == 1)
    }

    @Test func aTestGoesWhateverTheWishes() throws {
        let p = try engine(wish { $0.kinds = []; $0.mutedUntil = 1_900_000_000 })
        p.isAway = { false }; p.isLive = { _ in true }
        p.begin()
        var said: [String?] = []
        p.test("phone") { said.append($0) }
        p.test("phone") { said.append($0) }
        #expect(said == [nil, "One was sent a moment ago"])
        #expect(try note(0).title == "It works")
        apple.answer = { _ in Apple.no(410, "Unregistered") }
        clock.now += 5
        p.test("phone") { said.append($0) }
        #expect(said.last??.contains("does not know this iPhone") == true)
    }

    // MARK: - The key and its signature

    @Test func aKeyIsCheckedBeforeItIsKept() throws {
        let pem = P256.Signing.PrivateKey().pemRepresentation
        #expect(throws: ApplePushKey.Problem.file) { try ApplePushKey(pem: "hello", keyID: "ABCDE12345", teamID: "TEAM123456") }
        #expect(throws: ApplePushKey.Problem.keyID) { try ApplePushKey(pem: pem, keyID: "ABC", teamID: "TEAM123456") }
        #expect(throws: ApplePushKey.Problem.teamID) { try ApplePushKey(pem: pem, keyID: "ABCDE12345", teamID: "a team\"}") }
        #expect(ApplePushKey.keyID(fromFile: "AuthKey_ABCDE12345.p8") == "ABCDE12345")
        #expect(ApplePushKey.keyID(fromFile: "key.p8") == nil)
        let item = SecretItem(service: "x", account: "x", file: dir.appendingPathComponent("key.json"))
        let key = try ApplePushKey(pem: pem, keyID: " abcde12345 ", teamID: "TEAM123456")
        try key.save(item)
        #expect(ApplePushKey.load(item) == key && key.keyID == "ABCDE12345")
        #expect(item.delete() && ApplePushKey.load(item) == nil && item.delete())
    }

    @Test func theSignatureIsApplesKindAndServesFortyMinutes() throws {
        let secret = P256.Signing.PrivateKey()
        let key = try ApplePushKey(pem: secret.pemRepresentation, keyID: "ABCDE12345", teamID: "TEAM123456")
        let t = try #require(key.token(at: clock.now)), parts = t.split(separator: ".").map(String.init)
        let head = try JSONSerialization.jsonObject(with: try #require(Base64URL.decode(parts[0]))) as? [String: String]
        let claims = try JSONSerialization.jsonObject(with: try #require(Base64URL.decode(parts[1]))) as? [String: Any]
        #expect(head == ["alg": "ES256", "kid": "ABCDE12345"])
        #expect(claims?["iss"] as? String == "TEAM123456" && claims?["iat"] as? Int == 1_800_000_000)
        let sig = try P256.Signing.ECDSASignature(rawRepresentation: try #require(Base64URL.decode(parts[2])))
        #expect(secret.publicKey.isValidSignature(sig, for: Data((parts[0] + "." + parts[1]).utf8)))

        var kept = ApplePushToken()
        let one = kept.current(key, now: clock.now)
        #expect(kept.current(key, now: clock.now + 39 * 60) == one)
        #expect(kept.current(key, now: clock.now + 41 * 60) != one)
    }

    // MARK: - The Live Activity and the widgets

    /// As the iPhone app has it, read the way ActivityKit does.
    private struct ContentState: Codable, Equatable {
        var working: Int; var waiting: Int; var paused: Bool
        var waitingSince: Date?; var awakeUntil: Date?; var crew: [String]?
        var ask: String?; var wants: String?; var limit: Int?; var limitBy: String?; var asOf: Date
    }

    @Test func theLiveActivityReadsBackAsThePhoneReadsIt() throws {
        let asked = Date(timeIntervalSince1970: 1_799_999_000), now = clock.now
        let state = FleetState(working: 2, waiting: 1, paused: false, waitingSince: asked, awakeUntil: nil, crew: ["claude", "codex"], asOf: now)
        let body = try #require(ApplePush.activity(.start, state, now: now, stale: now + 900))
        let a = try #require((JSONSerialization.jsonObject(with: body) as? [String: Any])?["aps"] as? [String: Any])
        let back = try JSONDecoder().decode(ContentState.self, from: JSONSerialization.data(withJSONObject: try #require(a["content-state"])))
        #expect(back == ContentState(working: 2, waiting: 1, paused: false, waitingSince: asked, awakeUntil: nil, crew: ["claude", "codex"], asOf: now))
        // iOS reads the dates beside it as Unix time.
        #expect(a["timestamp"] as? Int == 1_800_000_000 && a["stale-date"] as? Int == 1_800_000_900)
        #expect(a["attributes-type"] as? String == "FleetAttributes" && (a["attributes"] as? [String: Any])?.isEmpty == true)
    }

    @Test func aLiveActivityStartsFollowsAndEnds() throws {
        let p = try engine(wish { $0.kinds = []; $0.startToken = begin })
        var s = try session(), asked: [ApprovalRequest] = []
        p.sessions = { [s] }; p.requests = { asked }
        p.begin(); p.look(); p.look()
        #expect(apple.kinds() == ["liveactivity"])   // started, once
        #expect(try aps(0)["event"] as? String == "start")
        #expect(apple.got[0].value(forHTTPHeaderField: "apns-topic") == "com.michalstrnadel.agentbar.phone.push-type.liveactivity")
        pairings.setWish(wish { $0.kinds = []; $0.startToken = begin; $0.activityToken = live }, for: "phone")

        clock.now += 10
        s = try session("s1", "permission"); asked = [try request()]
        p.look()
        #expect(try aps(1)["event"] as? String == "update")
        #expect(apple.got[1].value(forHTTPHeaderField: "apns-priority") == "10")
        #expect((try aps(1)["content-state"] as? [String: Any])?["waiting"] as? Int == 1)
        p.look()
        #expect(apple.got.count == 2)                // nothing new to say

        s = try session("s1", "done"); asked = []
        clock.now += 10
        for _ in 0 ..< 10 { p.look(); clock.now += 15 }
        #expect(try aps(apple.got.count - 1)["event"] as? String == "end")
        #expect(pairings.all.first?.wish?.activityToken == "")
    }

    /// The island and the notification: one request, one of them.
    @Test func aRequestOpensTheIslandInsteadOfANotification() throws {
        let p = try engine(wish { $0.activityToken = live; $0.island = true })
        var s = try session(), asked: [ApprovalRequest] = []
        p.sessions = { [s] }; p.requests = { asked }
        p.begin(); p.look()
        #expect(apple.kinds() == ["liveactivity"])
        #expect(try aps(0)["alert"] == nil)
        s = try session("s1", "permission"); asked = [try request()]; clock.now += 10
        p.look(); p.look()
        #expect(apple.kinds() == ["liveactivity", "liveactivity"])
        #expect(try aps(1)["alert"] as? [String: String] == ["title": "AgentBar", "body": LinkPushSeal.cover, "sound": "default"])
        let state = try #require(try aps(1)["content-state"] as? [String: Any]), id = asked[0].fileName + "|" + asked[0].identity
        #expect(state["ask"] as? String == LinkPushSeal.hashed(id, key: LinkPushSeal.key(pairing: phone.key)) && state["wants"] as? String == "command")
        #expect(!String(decoding: apple.got[1].httpBody ?? Data(), as: UTF8.self).contains("swift test"))
        // Nothing on the phone could keep it, so it is told of it on connecting; also once settled.
        asked = []; p.look()
        #expect(p.rang(on: "phone").map(\.ask) == [id] && p.rang(on: "phone")[0].ts == clock.now.timeIntervalSince1970 && p.rang(on: "nobody").isEmpty)
        // Later the counts go out again, without a sound.
        clock.now += 13 * 60; p.look()
        #expect(try aps(2)["alert"] == nil)
    }

    @Test @MainActor func aRequestTheIslandCouldNotShowIsANotification() async throws {
        let p = try engine(wish { $0.activityToken = live; $0.island = true })
        let s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }
        apple.answer = { [live] in $0.url?.path.contains(live) == true ? Apple.no(410, "Unregistered") : (200, [:], Data()) }
        p.begin(); p.look()
        for _ in 0 ..< 200 where apple.got.count < 2 { try await Task.sleep(for: .milliseconds(10)); p.look() }
        #expect(apple.kinds() == ["liveactivity", "alert"])
        #expect(try note(1).ask == r.fileName + "|" + r.identity && p.rang(on: "phone").isEmpty)
    }

    @Test func aPhoneThatDidNotChooseItIsNotRung() throws {
        let p = try engine(wish { $0.activityToken = live }), s = try session("s1", "permission"), r = try request()
        p.sessions = { [s] }; p.requests = { [r] }
        p.begin(); p.look()
        #expect(apple.kinds() == ["alert", "liveactivity"])
        #expect(try aps(1)["alert"] == nil)
    }

    @Test func aTurnThatEndsIsNotTheEnd() throws {
        let p = try engine(wish { $0.kinds = []; $0.activityToken = live })
        var s = try session()
        p.sessions = { [s] }
        p.begin(); p.look()
        s = try session("s1", "done"); clock.now += 10; p.look(); clock.now += 15; p.look()
        #expect(apple.got.count == 1)
        clock.now += 10; p.look()
        #expect(try aps(1)["event"] as? String == "update" && (try aps(1)["content-state"] as? [String: Any])?["working"] as? Int == 0)
    }

    @Test func theActivityNamesOnlyPlainWords() throws {
        #expect(FleetState.plain("claude") == "claude" && FleetState.plain("my-bot2") == "my-bot2")
        for x in ["", "Run it", "a b", "/Users/x", String(repeating: "a", count: 25), "čáp"] { #expect(FleetState.plain(x) == "other") }
        let s = FleetState(working: 1, waiting: 0, paused: false, asOf: clock.now)
        #expect(s.warning(["Claude|5h": 89.9]).limit == nil)
        let w = s.warning(["Claude|5h": 93.6, "Codex|5h": 40])
        #expect(w.limit == 93 && w.limitBy == "claude" && w.naming("a|b", key: phone.key).ask == nil)
    }

    @Test func workingCountsChangeTheLiveActivityOnceAMinute() throws {
        let p = try engine(wish { $0.kinds = []; $0.activityToken = live })
        var all = [try session()]
        p.sessions = { all }
        p.begin(); p.look()
        #expect(apple.got.count == 1)
        all.append(try session("s2")); clock.now += 15; p.look()
        #expect(apple.got.count == 1)
        clock.now += 50; p.look()
        #expect(apple.got.count == 2 && apple.got[1].value(forHTTPHeaderField: "apns-priority") == "5")
        clock.now += 13 * 60; p.look()
        #expect(apple.got.count == 3)                // before iOS calls it stale
    }

    @Test func widgetsAreRedrawnSparingly() throws {
        let p = try engine(wish { $0.kinds = []; $0.widgetToken = device })
        var s = try session()
        p.sessions = { [s] }
        p.begin(); p.look()
        s = try session("s1", "permission"); p.look()
        #expect(apple.got.isEmpty)
        clock.now += 16 * 60; p.look(); p.look()
        #expect(apple.kinds() == ["widgets"])
        #expect(try aps(0)["content-changed"] as? Bool == true)
        #expect(apple.got[0].value(forHTTPHeaderField: "apns-topic") == "com.michalstrnadel.agentbar.phone.push-type.widgets")
    }

    // MARK: - Through a relay

    @Test func aRelayWithAKeySendsWhenTheMacHasNone() throws {
        let p = try engine(wish(), noKey: true), s = try session("s1", "permission"), r = try request()
        p.route.relay = { "https://relay.example" }
        p.sessions = { [s] }; p.requests = { [r] }
        apple.answer = { $0.httpMethod == "POST" ? (200, [:], Data(#"{"status":200,"reason":""}"#.utf8)) : (200, [:], Data(#"{"push":true}"#.utf8)) }
        p.begin(); p.look()
        #expect(p.state.ready && apple.got.map(\.httpMethod) == ["GET", "POST"])
        #expect(apple.got.allSatisfy { $0.url?.absoluteString == "https://relay.example/v1/push" })
        let b = apple.bodies[1]
        #expect(b["token"] as? String == device && b["type"] as? String == "alert" && b["environment"] as? String == "production")
        #expect(apple.got[1].value(forHTTPHeaderField: "authorization") == nil)
        #expect(Set(b.keys) == ["token", "environment", "type", "priority", "expiration", "collapse", "payload"])
    }

    @Test func aRelayWithoutOneSaysSo() throws {
        let p = try engine(wish(), noKey: true)
        p.route.relay = { "https://relay.example" }
        apple.answer = { _ in (404, [:], Data("not found".utf8)) }
        p.begin(); p.look()
        #expect(!p.state.ready && p.state.problem.contains("relay"))
        #expect(apple.got.count == 1)
        #expect(PushRoute.relayURL("http://relay.example") == nil && PushRoute.relayURL("http://127.0.0.1:8787")?.absoluteString == "http://127.0.0.1:8787/v1/push")
    }

    // MARK: - The wish itself

    @Test func aWishIsKeptWithThePairingAndChecked() throws {
        let p = try engine(nil)
        p.wish(wish { $0.gmtOffset = .max; $0.quietFrom = 9_999; $0.quietTo = -3 }, from: "phone")
        let kept = try #require(PhonePairings(file: dir.appendingPathComponent("phones.json")).all.first?.wish)
        #expect(kept.gmtOffset == 50_400 && kept.quietFrom == 1_439 && kept.quietTo == 0)
        for bad in [wish { $0.token = "../x" }, wish { $0.environment = "elsewhere" }, wish { $0.startToken = String(repeating: "a", count: 600) }] {
            #expect(bad.checked == nil)
        }
        pairings.add(phone)          // paired again
        #expect(pairings.all.first?.wish == nil)
    }

    @Test func aPairingFromBeforeStillReads() throws {
        let old = #"[{"id":"p","name":"iPhone","key":"AA==","signingKey":"AA==","pairedAt":1}]"#
        let f = dir.appendingPathComponent("old.json")
        try Data(old.utf8).write(to: f)
        #expect(PhonePairings(file: f).all.first?.id == "p")
    }

    // MARK: - The day

    /// 1_800_000_000 is 08:00 in Greenwich on 15 January 2027.
    private func dayEngine(at minute: Int = 480, _ d: LinkDay = SpendTests.day(), _ change: (inout LinkPushWish) -> Void = { _ in }) throws -> PhonePush {
        let p = try engine(wish { $0.dayAt = minute; $0.kinds = []; change(&$0) })
        p.today = { $0(d) }
        p.begin()
        return p
    }

    @Test func theDayIsSaidOnceAlsoOverARestart() throws {
        let p = try dayEngine()
        p.look(); clock.now += 30; p.look()
        #expect(apple.kinds() == ["alert"])
        let n = try note(0)
        #expect(n.kind == .quiet && n.day == "2027-01-15" && n.title == "Your day is ready")
        #expect(n.body == "3 h 12 min of agent work in 9 sessions, over $14.20 at API prices so far")
        // Gone before the phone would say it itself.
        #expect(apple.got[0].value(forHTTPHeaderField: "apns-expiration") == "1800000180")
        try dayEngine().look()
        #expect(apple.got.count == 1)
        clock.now += 86_400 - 30
        p.look()
        #expect(apple.got.count == 2)
        #expect(try note(1).day == "2027-01-16")
    }

    @Test func theDayComesAtItsHourAndNoOther() throws {
        for minute in [481, 469] { try dayEngine(at: minute).look() }
        #expect(apple.got.isEmpty)
        try dayEngine(at: 471).look()
        #expect(apple.got.count == 1)
        // By the phone's clock, not the Mac's, and never over midnight.
        #expect(wish { $0.dayAt = 600; $0.gmtOffset = 7_200 }.dayDue(at: clock.now) == "2027-01-15")
        #expect(wish { $0.dayAt = 1_439; $0.gmtOffset = -8 * 3_600 - 60 }.dayDue(at: clock.now) == "2027-01-14")
        #expect(wish { $0.dayAt = 1_439; $0.gmtOffset = -8 * 3_600 }.dayDue(at: clock.now) == nil)
    }

    @Test func noDayWithoutWorkOrWithoutTheWish() throws {
        var empty = SpendTests.day(); empty.agentSeconds = 30
        try dayEngine(at: 480, empty).look()
        for (w, live) in [(wish(), false), (wish { $0.dayAt = 480; $0.mutedUntil = 1_900_000_000 }, false), (wish { $0.dayAt = 480 }, true)] {
            let p = try engine(w)
            p.today = { _ in Issue.record("nobody asked") }
            p.isLive = { _ in live }
            p.begin(); p.look()
        }
        #expect(apple.got.isEmpty)
    }

    /// The person chose the hour, so neither the Mac being in use nor quiet hours hold it back.
    @Test func theChosenHourWinsAndDiscreetSaysNoMoney() throws {
        let p = try dayEngine { $0.quietFrom = 0; $0.quietTo = 1_000; $0.discreet = true }
        p.isAway = { false }
        p.look()
        #expect(try note(0).body == "3 h 12 min of agent work in 9 sessions so far")
    }

    @Test func anOldPhoneAsksForNoDay() throws {
        let old = LinkProtocol.encode(wish())
        #expect(!String(decoding: old, as: UTF8.self).contains("dayAt"))
        #expect(LinkProtocol.decode(LinkPushWish.self, old)?.dayAt == nil)
        #expect(wish { $0.dayAt = 9_000 }.checked?.dayAt == 1_439)
    }
}
