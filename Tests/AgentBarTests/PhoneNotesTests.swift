import CryptoKit
import Foundation
import Testing
@testable import AgentBar

/// Notifications through the person's own iCloud: which road is taken, never two, what lies
/// there, and when it goes. iCloud is `MemoryCloud`, Apple a closure.
@Suite(.serialized) @MainActor struct PhoneNotesTests {
    private let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agentbar-notes-\(UUID().uuidString)")
    private let cloud = MemoryCloud(), pairings: PhonePairings
    private let phone = PhonePairing(id: "phone", name: "iPhone", key: LinkRandom.bytes(32), signingKey: Data(), pairedAt: 0)
    private var key: Data { LinkPushSeal.key(pairing: phone.key) }
    private final class Box { var now = Date(timeIntervalSince1970: 1_800_000_000), pushes = 0, asked: [ApprovalRequest] = [], answer: PushRoute.Got? = (200, [:], Data()), on = true }
    private let it = Box()

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pairings = PhonePairings(file: dir.appendingPathComponent("phones.json"))
        pairings.add(phone)
    }

    private func until(_ ok: () -> Bool) async -> Bool {
        for _ in 0 ..< 500 { if ok() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return false
    }
    private func engine(_ w: LinkPushWish, withKey: Bool = false) throws -> PhonePush {
        pairings.setWish(w, for: phone.id)
        let it = self.it, cloud = self.cloud
        let own = withKey ? try ApplePushKey(pem: P256.Signing.PrivateKey().pemRepresentation, keyID: "ABCDE12345", teamID: "team123456") : nil
        let r = PushRoute(key: own, host: { URL(string: "https://\($0).invalid") }, carry: { _, done in it.pushes += 1; done(it.answer) })
        r.relay = { "" }; r.now = { it.now }
        let n = PhoneNotes(keeps: false)
        n.present = { true }; n.box = { MemoryBox(cloud, $0) }; n.pause = 0.01
        let p = PhonePush(pairings: pairings, route: r, notes: n, file: dir.appendingPathComponent("told.json"))
        p.enabled = { it.on }; p.isAway = { true }; p.isLooking = { _ in false }; p.now = { it.now }; p.summary = { _, _ in "" }
        p.requests = { it.asked }
        return p
    }
    private func wish(token: String = "", cloud: Bool? = true) -> LinkPushWish { var w = LinkPushWish(token: token); w.cloud = cloud; return w }
    private func request(_ name: String, command: String = "swift test --secret-flag") throws -> ApprovalRequest {
        let url = dir.appendingPathComponent(name + ".json")
        try JSONSerialization.data(withJSONObject: ["sessionId": "s1", "agent": "claude", "toolName": "Bash", "display": command, "cwd": "/Users/x/repo",
                                                    "context": ["kind": "bash", "command": command], "pid": 1, "hookPid": 2, "ts": 1_000]).write(to: url)
        return try #require(ApprovalRequest(fileURL: url))
    }
    private func opened(_ r: MemoryCloud.Record) -> LinkPushNote? { LinkPushSeal.open(String(decoding: r.data, as: UTF8.self), key: key) }
    private var there: [LinkPushNote] { (cloud.zones[LinkCloud.notes(key)] ?? [:]).values.sorted { $0.turn < $1.turn }.compactMap(opened) }
    private var quiet: LinkPushNote? { cloud.zones[LinkCloud.quiet(key)]?["0"].flatMap(opened) }

    // MARK: - The road

    @Test func withoutAKeyItGoesThroughICloudSealedAndIsTakenBack() async throws {
        let p = try engine(wish())
        #expect(p.state == LinkPushState(ready: false, problem: "", cloud: false))
        p.begin()
        #expect(await until { p.state.cloud == true })
        it.asked = [try request("r1")]
        p.look(); p.look()
        #expect(await until { there.count == 1 })
        #expect(it.pushes == 0 && there[0].body == "swift test --secret-flag" && there[0].category == "ask" && there[0].waiting == 1)
        // Whoever may read the account finds no word of it, and no name.
        for h in cloud.history { for w in ["secret-flag", "Claude", "iPhone"] { #expect(!String(decoding: h.data, as: UTF8.self).contains(w) && !h.zone.contains(w)) } }

        let ask = try #require(there[0].ask)
        it.asked = []
        p.look(); it.now += 2; p.look()
        #expect(await until { quiet != nil })
        #expect(quiet?.gone == [ask] && quiet?.waiting == 0)
        // Nothing was deleted by itself: Apple would have told the phone of that too.
        #expect(there.count == 1)
    }

    @Test func aKeyTheyGaveComesFirstAndNeverBoth() async throws {
        let p = try engine(wish(token: "ab"), withKey: true)
        p.begin()
        #expect(await until { p.state.cloud == true })
        it.asked = [try request("r1")]
        p.look(); p.look()
        try await Task.sleep(for: .milliseconds(60))
        #expect(it.pushes == 1 && there.isEmpty && p.state.ready)
    }

    @Test func aTestToAForgottenAddressGoesThroughICloud() async throws {
        let p = try engine(wish(token: "ab"), withKey: true)
        p.begin()
        #expect(await until { p.state.cloud == true })
        it.answer = (410, [:], Data(#"{"reason":"Unregistered"}"#.utf8))
        var said: [String?] = []
        p.test(phone.id) { said.append($0) }
        #expect(await until { said.count == 1 })
        #expect(said == [nil] && it.pushes == 1 && there.count == 1 && there[0].session == LinkPushNote.test)
    }

    @Test func whatAppleRefusedGoesThroughICloudOnce() async throws {
        for (status, reason) in [(403, "InvalidProviderToken"), (400, "BadDeviceToken")] {
            it.answer = (status, [:], Data(#"{"reason":"\#(reason)"}"#.utf8)); it.pushes = 0; it.asked = []
            cloud.zones = [:]
            let p = try engine(wish(token: "ab"), withKey: true)
            p.begin()
            #expect(await until { p.state.cloud == true })
            it.asked = [try request("r-\(status)")]
            p.look()
            #expect(it.pushes == 1)
            p.look(); p.look()
            #expect(await until { there.count == 1 })
            #expect(it.pushes == 1)
        }
    }

    @Test func appleBeingSlowIsNoReasonToTellItTwice() async throws {
        it.answer = nil
        let p = try engine(wish(token: "ab"), withKey: true)
        p.begin()
        #expect(await until { p.state.cloud == true })
        it.asked = [try request("r1")]
        p.look(); p.look()
        try await Task.sleep(for: .milliseconds(60))
        #expect(it.pushes == 1 && there.isEmpty)
    }

    @Test func aPhoneThatHasNotAskedAppleYetIsNotToldAndAnOlderOneGetsNoPlace() async throws {
        let p = try engine(wish(cloud: false))
        p.begin()
        #expect(await until { p.state.cloud == true })
        it.asked = [try request("r1")]
        p.look()
        try await Task.sleep(for: .milliseconds(40))
        #expect(there.isEmpty)
        // It has asked: what still waits is told now.
        p.wish(wish(), from: phone.id); p.look()
        #expect(await until { there.count == 1 })

        cloud.zones = [:]
        let old = try engine(wish(cloud: nil))
        old.begin()
        try await Task.sleep(for: .milliseconds(40))
        #expect(cloud.zones.isEmpty)
    }

    @Test func offAndForgottenLeaveNothingThere() async throws {
        let p = try engine(wish())
        p.begin()
        #expect(await until { p.state.cloud == true })
        it.on = false; p.settingsChanged()
        #expect(await until { cloud.zones.isEmpty })
        // The phone has to ask Apple again, for the new place.
        #expect(pairings.all[0].wish?.cloud == false)
        it.on = true; p.settingsChanged()
        #expect(await until { cloud.zones.count == 2 && p.state.cloud == true })
        cloud.trouble = .offline
        pairings.remove(phone.id); p.forget(phone.id)
        try await Task.sleep(for: .milliseconds(40))
        #expect(p.notes.owed.count == 2)
    }

    @Test func aTestSaysWhatBecameOfIt() async throws {
        let p = try engine(wish())
        var said: [String?] = []
        p.begin()
        p.test(phone.id) { said.append($0) }
        #expect(said.count == 1 && said[0]?.contains("not ready") == true)
        #expect(await until { p.state.cloud == true })
        p.test(phone.id) { said.append($0) }
        #expect(await until { said.count == 2 })
        #expect(said[1] == nil && there.first?.session == LinkPushNote.test)
        it.now += 5; cloud.trouble = .signedOut
        p.test(phone.id) { said.append($0) }
        #expect(await until { said.count == 3 })
        #expect(said[2]?.contains("Sign in") == true && p.state.cloud == false && p.state.problem.contains("Sign in"))
    }

    // MARK: - What lies there

    @Test func fewNotesLieThereAndWhatIsOverGoesWithTheNext() async throws {
        let n = PhoneNotes(keeps: false), cloud = self.cloud
        n.present = { true }; n.box = { MemoryBox(cloud, $0) }; n.pause = 0.01
        n.sync([phone])
        #expect(await until { n.isUp(phone.id) })
        func note(_ i: Int, _ k: LinkPushKind = .waits) -> LinkPushNote { LinkPushNote(kind: k, title: "t", body: "\(i)", ask: k == .waits ? "a\(i)" : nil, session: "s\(i)", ts: it.now.timeIntervalSince1970 + Double(i)) }
        for i in 0 ..< 11 { n.leave(note(i), for: phone.id, now: it.now) { _ in } }
        #expect(await until { there.count == LinkCloud.places && there.last?.body == "10" })
        n.takeBack(LinkPushNote(kind: .waits, title: "", body: "", gone: ["a9", "a10"]), for: phone.id)
        n.leave(note(11, .limit), for: phone.id, now: it.now) { _ in }
        #expect(await until { there.last?.body == "11" })
        #expect(there.map(\.body) == ["4", "5", "6", "7", "8", "11"])
        // A second word to take back repeats the first, which may have been missed.
        n.takeBack(LinkPushNote(kind: .waits, title: "", body: "", gone: ["a8"]), for: phone.id)
        #expect(await until { quiet?.gone == ["a9", "a10", "a8"] })
    }

    @Test func aWriteThatDidNotArriveIsTriedAgain() async throws {
        let n = PhoneNotes(keeps: false), cloud = self.cloud
        n.present = { true }; n.box = { MemoryBox(cloud, $0) }; n.pause = 0.02
        n.sync([phone])
        #expect(await until { n.isUp(phone.id) })
        cloud.trouble = .offline
        var end: [MailTrouble?] = []
        n.leave(LinkPushNote(kind: .failed, title: "t", body: "b", ts: 1), for: phone.id, now: it.now) { end.append($0) }
        try await Task.sleep(for: .milliseconds(10))
        cloud.trouble = nil
        #expect(await until { end.count == 1 })
        #expect(end[0] == nil && there.count == 1)
    }

    // MARK: - What a push shows

    @Test func aPushShowsWhatIsNewOnceAndNothingThatIsOver() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), t = now.timeIntervalSince1970
        func item(_ a: String, _ ago: Double, _ k: LinkPushKind = .waits) -> LinkCloud.Item {
            .init(sealed: "\(a)\(ago)", note: LinkPushNote(kind: k, title: "", body: "", ask: k == .waits ? a : nil, session: a, ts: t - ago))
        }
        let a = item("a", 30), b = item("b", 5)
        #expect(LinkCloud.pick([b, a], seen: [], quiet: nil, now: now) == .show(b, others: [a]))
        #expect(LinkCloud.pick([a, b], seen: [a.id], quiet: nil, now: now) == .show(b, others: []))
        // Three pushes for two notes: the third does not say something new.
        #expect(LinkCloud.pick([a, b], seen: [a.id, b.id], quiet: nil, now: now) == .again(b))
        #expect(LinkCloud.pick([item("a", 600)], seen: [item("a", 600).id], quiet: nil, now: now) == .over)
        #expect(LinkCloud.pick([], seen: [], quiet: nil, now: now) == .over)
        // Answered on the Mac while the phone was off.
        var q = LinkPushNote(kind: .waits, title: "", body: "", ts: t - 1, gone: ["b"])
        #expect(LinkCloud.pick([a, b], seen: [a.id], quiet: q, now: now) == .over)
        // Said again after it was taken back, it counts again.
        q.ts = t - 20
        #expect(LinkCloud.pick([b], seen: [], quiet: q, now: now) == .show(b, others: []))
        // Five hours in a drawer: a failure is no news, a request may still wait.
        #expect(LinkCloud.pick([item("f", 18_000, .failed)], seen: [], quiet: nil, now: now) == .over)
        #expect(LinkCloud.pick([item("w", 18_000)], seen: [], quiet: nil, now: now) == .show(item("w", 18_000), others: []))
    }

    @Test func theNamesAndTheFixedWordsTellNothing() {
        let n = LinkCloud.notes(key), q = LinkCloud.quiet(key)
        #expect(n != q && LinkCloud.isNotes(n) && LinkCloud.isNotes(q) && !LinkCloud.isNotes(MailSeal(pairing: phone.key).zone))
        #expect(LinkCloud.words(.unread).hasPrefix(LinkPushSeal.cover) && LinkCloud.words(.locked).hasPrefix(LinkPushSeal.cover))
        #expect(!LinkCloud.words(.over).contains(LinkPushSeal.cover))
    }
}
