import CryptoKit
import Foundation
import Testing
@testable import AgentBar

/// The mailbox, with a phone at one end and the real hub at the other. iCloud is memory
/// (`MemoryCloud`), so nothing here says how fast or how true the real one is.
@Suite(.serialized) @MainActor struct PhoneMailTests {
    /// Quick, and its clock can be moved by hours.
    final class Clock { var ahead = 0.0 }

    @MainActor final class Pair {
        let cloud = MemoryCloud(), clock = Clock(), hub: PhoneHub, pairings: PhonePairings
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("phones-\(UUID().uuidString).json")
        var pace = MailPipe.Pace()
        var pairing: PhonePairing
        let signing: P256.Signing.PrivateKey
        var zone: String { MailSeal(pairing: pairing.key).zone }

        init() {
            let made = PhoneOnAPipe()
            pairing = made.pairing; signing = made.signing
            pairings = PhonePairings(file: file)
            pairings.add(pairing)
            hub = PhoneHub(pairings: pairings, port: 0)
            pace.gather = 0.01; pace.look = 0.03; pace.calm = 0.05; pace.apart = 0.05; pace.retry = 0.02
            let c = clock
            pace.clock = { MailPipe.clock() + c.ahead }
            hub.mail.present = { true }
            hub.mail.pace = pace
            let cloud = cloud
            hub.mail.box = { MemoryBox(cloud, $0) }
            hub.mail.adopt = { [weak hub] in hub?.adopt($0, for: $1, begun: $2) }
            hub.mail.sync(pairings.all)
        }
        deinit { try? FileManager.default.removeItem(at: file) }

        func phone(_ change: (inout MailPipe.Pace) -> Void = { _ in }) -> MailPhone {
            var p = pace
            change(&p)
            return MailPhone(MailPipe(box: MemoryBox(cloud, zone), seal: MailSeal(pairing: pairing.key), pace: p), pairing, signing)
        }
        func up() async -> Bool { await until { self.hub.mail.isUp } }
        func until(_ ok: @escaping () -> Bool) async -> Bool {
            for _ in 0 ..< 1_500 { if ok() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return false
        }
    }

    /// The phone's half over a real `MailPipe`.
    @MainActor final class MailPhone {
        let pipe: MailPipe
        private(set) var got: [MacMessage] = [], ended: String?
        private let pairing: PhonePairing, signing: P256.Signing.PrivateKey
        private let mine = Curve25519.KeyAgreement.PrivateKey()
        private var hello = Data(), channel: LinkChannel?
        init(_ pipe: MailPipe, _ pairing: PhonePairing, _ signing: P256.Signing.PrivateKey) {
            self.pipe = pipe; self.pairing = pairing; self.signing = signing
            pipe.onOpen = { [weak self] in MainActor.assumeIsolated {
                guard let self else { return }
                self.hello = LinkProtocol.encode(LinkHandshake.ClientHello(v: 1, mode: .paired, who: pairing.id, key: self.mine.publicKey.rawRepresentation))
                self.pipe.send(self.hello)
            } }
            pipe.onFrame = { [weak self] f in MainActor.assumeIsolated { self?.frame(f) } }
            pipe.onClose = { [weak self] w in MainActor.assumeIsolated { self?.ended = w } }
            pipe.start()
        }
        private func frame(_ f: Data) {
            guard channel != nil else {
                guard let s = LinkProtocol.decode(LinkHandshake.ServerHello.self, f),
                      let k = try? LinkHandshake.keys(mine: mine, theirs: s.key, secret: pairing.key, clientHello: hello, serverHello: f) else { return }
                channel = LinkChannel(keys: k, isMac: false)
                say(.ping)
                return
            }
            if let p = try? channel!.open(f), let m = LinkProtocol.decode(MacMessage.self, p) { got.append(m) }
        }
        func say(_ m: PhoneMessage) { if let f = try? channel?.seal(LinkProtocol.encode(m)) { pipe.send(f) } }
        func act(_ a: LinkAction, id: String, signed: Bool = false) throws {
            var c = LinkCommand(id: id, body: LinkProtocol.encode(a))
            if signed { c.proof = try signing.signature(for: LinkSigning.message(binding: channel!.binding, id: id, body: c.body)).derRepresentation }
            say(.command(c))
        }
        var isLive: Bool { !got.isEmpty }
        func results(_ id: String) -> [String] { got.compactMap { if case .result(id, _, let t) = $0 { t } else { nil } } }
    }

    /// A command every Mac answers, and that does nothing: there is no such request.
    private let deny = LinkAction.deny(file: "none", identity: "none", note: "")

    @Test func theyMeetAndSpeakInOneRoundTrip() async throws {
        let p = Pair()
        #expect(await p.up())
        let phone = p.phone()
        #expect(await p.until { phone.isLive && p.hub.connected == ["phone"] })
        // The first picture comes along with the first word.
        #expect(await p.until { phone.got.contains { if case .snapshot = $0 { true } else { false } } })
        // The door had the Mac's half already, so the Mac has written the door, the next
        // door and one note, and the phone one.
        let notes = Set(p.cloud.history.map(\.name))
        #expect(notes.count <= 4, "\(notes.count)")
        try phone.act(deny, id: "a")
        #expect(await p.until { phone.results("a") == ["Already answered"] })
        try phone.act(.resume, id: "b", signed: false)
        #expect(await p.until { phone.results("b") == ["Not confirmed with Face ID"] })
        // What is large or live is not for the mailbox, whoever asks.
        try phone.act(.type(desk: "x", text: "ls", key: .enter), id: "c", signed: true)
        #expect(await p.until { phone.results("c") == ["This needs the fast line"] })
        // Goodbye is heard, and what is left is swept out.
        phone.pipe.close()
        #expect(await p.until { p.hub.connected.isEmpty })
        #expect(await p.until { p.cloud.zones[p.zone]?.count == 1 })
    }

    @Test func whoReadsTheAccountReadsNothing() async throws {
        let p = Pair()
        #expect(await p.up())
        let phone = p.phone()
        #expect(await p.until { phone.isLive })
        for h in p.cloud.history {
            let text = h.zone + h.name
            #expect(text.allSatisfy { $0.isHexDigit || $0 == "m" } && !text.contains("phone"))
            for word in ["phone", "door", "line", "\"v\"", "paired", "macName", "iPhone"] { #expect(h.data.range(of: Data(word.utf8)) == nil, "\(word)") }
        }
        // Moved to another name, or sealed for another pair, it does not open.
        let s = MailSeal(pairing: p.pairing.key), other = MailSeal(pairing: LinkRandom.bytes(32))
        let d = try #require(s.seal(MailDoor(id: "x", hello: Data()), as: "one"))
        #expect(s.open(MailDoor.self, MailItem(name: "one", data: d, age: 0)) != nil)
        #expect(s.open(MailDoor.self, MailItem(name: "two", data: d, age: 0)) == nil)
        #expect(other.open(MailDoor.self, MailItem(name: "one", data: d, age: 0)) == nil && other.zone != s.zone)
    }

    @Test func twiceBackwardsAndLateChangesNothing() async throws {
        let p = Pair()
        p.cloud.twice = true; p.cloud.backwards = true; p.cloud.lateBy = 2
        #expect(await p.up())
        let phone = p.phone()
        #expect(await p.until { phone.isLive })
        for i in 0 ..< 12 { try phone.act(deny, id: "n\(i)"); try await Task.sleep(for: .milliseconds(15)) }
        #expect(await p.until { !phone.results("n11").isEmpty })
        for i in 0 ..< 12 { #expect(phone.results("n\(i)").count == 1, "n\(i)") }
        #expect(phone.ended == nil)
    }

    /// The heart of it: a yes is taken once, however often iCloud brings it back.
    @Test func whatWasTakenOnceIsNeverTakenAgain() async throws {
        let p = Pair()
        #expect(await p.up())
        let phone = p.phone()
        #expect(await p.until { phone.isLive })
        try phone.act(deny, id: "once")
        #expect(await p.until { phone.results("once").count == 1 })
        // Somebody with the account puts back every record there ever was.
        let all = p.cloud.history.filter { $0.zone == p.zone }
        func rollBack() { for h in all { _ = p.cloud.put(p.zone, [h.name: h.data], []) } }
        rollBack()
        try await Task.sleep(for: .milliseconds(400))
        #expect(phone.results("once").count == 1)
        phone.pipe.close()
        #expect(await p.until { p.hub.connected.isEmpty })
        // And again once that line is over: its door is gone, so nobody is let in.
        rollBack()
        try await Task.sleep(for: .milliseconds(400))
        #expect(p.hub.connected.isEmpty)
        // The person still gets in.
        let again = p.phone()
        let ok = await p.until { again.isLive || again.ended != nil }
        #expect(ok)
        if !again.isLive { let third = p.phone(); #expect(await p.until { third.isLive }) }
    }

    /// The Mac slept through the night with a yes on its way.
    @Test func aYesFromYesterdayIsNotDone() async throws {
        let p = Pair()
        #expect(await p.up())
        let phone = p.phone()
        #expect(await p.until { phone.isLive })
        try await Task.sleep(for: .milliseconds(150))
        p.clock.ahead = 8 * 3600
        try phone.act(deny, id: "old")
        try await Task.sleep(for: .milliseconds(500))
        #expect(phone.results("old").isEmpty)
        #expect(await p.until { p.hub.connected.isEmpty })
    }

    /// Late by a minute while the line is otherwise awake: the Mac's own clock decides.
    @Test func anAnswerToOldNewsEndsTheLine() {
        let cloud = MemoryCloud(), seal = MailSeal(pairing: LinkRandom.bytes(32)), clock = Clock()
        var pace = MailPipe.Pace()
        pace.clock = { 1_000 + clock.ahead }
        let mac = MailPipe(box: MemoryBox(cloud, seal.zone), seal: seal, line: "l", pace: pace)
        var frames = 0, ended: String?
        mac.onFrame = { _ in frames += 1 }
        mac.onClose = { ended = $0 }
        func note(_ n: Int, _ clock: Double?) -> MailNote { MailNote(line: "l", mac: false, n: n, bytes: LinkFrames.frame(Data([1])), clock: clock) }
        mac.take(note(0, nil), name: "a")
        clock.ahead = 59
        mac.take(note(1, 1_000), name: "b")
        #expect(frames == 2 && ended == nil)
        clock.ahead = 61
        mac.take(note(2, 1_000), name: "c")
        #expect(frames == 2 && ended == "late")
        // And one that does not say what it answers is not taken either.
        let other = MailPipe(box: MemoryBox(cloud, seal.zone), seal: seal, line: "l", pace: pace)
        other.onFrame = { _ in frames += 1 }
        other.take(note(0, nil), name: "a"); other.take(note(1, nil), name: "b")
        #expect(frames == 3)
        // What the phone gave up on can not happen after that.
        #expect(MailPipe.patience > MailPipe.late)
    }

    @Test func aKnockFromBeforeIsNotSomebodyAtTheDoor() async throws {
        let p = Pair()
        #expect(await p.up())
        // The Mac does not look; the phone knocks and goes.
        p.cloud.lateBy = 3
        p.cloud.now = 0
        let phone = p.phone()
        #expect(await p.until { p.cloud.zones[p.zone]?.count ?? 0 > 1 })
        p.cloud.now = 600
        p.hub.mail.lookNow()
        try await Task.sleep(for: .milliseconds(400))
        // Depending on who was quicker it was let in before or never; ten minutes later never.
        if !phone.isLive { #expect(p.hub.connected.isEmpty) }
    }

    @Test func aLostNoteEndsTheLineAndNotTheOrder() {
        let cloud = MemoryCloud(), seal = MailSeal(pairing: LinkRandom.bytes(32))
        let mac = MailPipe(box: MemoryBox(cloud, seal.zone), seal: seal, line: "l")
        var got: [Data] = []
        mac.onFrame = { got.append($0) }
        func note(_ n: Int) -> MailNote { MailNote(line: "l", mac: false, n: n, bytes: LinkFrames.frame(Data([UInt8(n)])), clock: MailPipe.clock()) }
        mac.take(note(0), name: "a"); mac.take(note(2), name: "c"); mac.take(note(3), name: "d")
        #expect(got == [Data([0])])
        mac.take(note(1), name: "b"); mac.take(note(1), name: "b")
        #expect(got == [Data([0]), Data([1]), Data([2]), Data([3])])
    }

    @Test func aFullAccountAndASignedOutOneAreSaid() async throws {
        let p = Pair()
        #expect(await p.up())
        p.cloud.trouble = .full
        let phone = p.phone { $0.giveUp = 0.2 }
        #expect(await p.until { phone.ended != nil })
        #expect(phone.pipe.trouble == .full)
        p.cloud.trouble = .signedOut
        #expect(await p.until { p.hub.mail.trouble == .signedOut })
        // Back again, and nobody has to do anything here.
        p.cloud.trouble = nil
        #expect(await p.until { p.hub.mail.isUp })
        let next = p.phone()
        #expect(await p.until { next.isLive })
    }

    /// iCloud stutters: the same note again under the same name, so it is there once.
    @Test func aBusyAccountIsAskedAgain() async throws {
        let p = Pair()
        #expect(await p.up())
        let phone = p.phone()
        #expect(await p.until { phone.isLive })
        p.cloud.trouble = .busy(0.01)
        try phone.act(deny, id: "b")
        try await Task.sleep(for: .milliseconds(200))
        #expect(phone.results("b").isEmpty)
        p.cloud.trouble = nil
        #expect(await p.until { phone.results("b").count == 1 })
    }

    /// The phone is signed in to somebody else's iCloud: nothing of this Mac is there.
    @Test func anotherAccountHasNoDoor() async throws {
        let p = Pair()
        #expect(await p.up())
        let elsewhere = MemoryCloud()
        let pipe = MailPipe(box: MemoryBox(elsewhere, p.zone), seal: MailSeal(pairing: p.pairing.key), pace: p.pace)
        let phone = MailPhone(pipe, p.pairing, p.signing)
        #expect(await p.until { phone.ended != nil })
        #expect(pipe.trouble == .gone && !pipe.foundDoor && elsewhere.zones.isEmpty && elsewhere.puts == 0)
    }

    /// A lost phone: out at once, its mailbox gone, and nothing it does brings it back.
    @Test func removingAPhoneCutsItOffAndEmptiesTheMailbox() async throws {
        let p = Pair()
        #expect(await p.up())
        let phone = p.phone()
        #expect(await p.until { phone.isLive && p.hub.connected == ["phone"] })
        p.pairings.remove("phone")
        p.hub.mail.sync(p.pairings.all)
        #expect(p.hub.connected.isEmpty)
        #expect(await p.until { p.cloud.zones.isEmpty })
        try phone.act(.stopAll, id: "x")
        #expect(await p.until { phone.ended != nil })
        let back = p.phone()
        #expect(await p.until { back.ended != nil })
        #expect(back.pipe.trouble == .gone && p.cloud.zones.isEmpty && phone.results("x").isEmpty)
    }

    /// Removed on a plane: iCloud hears of it later, the door is closed at once.
    @Test func theMailboxIsDeletedAsSoonAsItCanBe() async throws {
        let p = Pair()
        #expect(await p.up())
        p.cloud.trouble = .offline
        p.pairings.remove("phone")
        p.hub.mail.sync(p.pairings.all)
        try await Task.sleep(for: .milliseconds(50))
        #expect(p.hub.mail.owed == [p.zone] && p.cloud.zones.count == 1 && !p.hub.mail.isUp)
        p.cloud.trouble = nil
        p.hub.mail.sync(p.pairings.all)
        #expect(await p.until { p.cloud.zones.isEmpty && p.hub.mail.owed.isEmpty })
    }

    /// However long a sleeping Mac is asked for, there are two records and not more.
    @Test func aMacThatSleepsIsNotBuriedInNotes() async throws {
        let p = Pair()
        #expect(await p.up())
        let zone = p.zone
        let door = p.cloud.zones[zone]
        p.hub.mail.sync([])
        #expect(await p.until { p.cloud.zones.isEmpty })
        p.cloud.zones[zone] = door
        for _ in 0 ..< 10 { let x = p.phone(); try await Task.sleep(for: .milliseconds(60)); x.pipe.close() }
        #expect((p.cloud.zones[zone]?.count ?? 0) <= 12)
        let names = Set(p.cloud.history.filter { $0.zone == zone }.map(\.name))
        #expect(names.contains(MailSeal(pairing: p.pairing.key).name("knock")))
    }

    /// Nobody is there: iCloud is asked rarely, and often for a while after a notification.
    @Test func itLooksOftenOnlyWhenAnAnswerMayCome() async throws {
        let p = Pair()
        #expect(await p.up())
        try await Task.sleep(for: .milliseconds(300))
        // Thirty seconds are 0.6 here, and four are 0.08.
        let a = p.cloud.looks
        try await Task.sleep(for: .milliseconds(1_200))
        let calm = p.cloud.looks - a
        p.hub.mail.expects("phone")
        let b = p.cloud.looks
        try await Task.sleep(for: .milliseconds(1_200))
        let keen = p.cloud.looks - b
        #expect(calm <= 3 && keen > calm, "\(calm) \(keen)")
    }

    /// Only this phone, and never a pairing, comes in by a line opened for one.
    @Test func aLineOpenedForOnePhoneIsGoodForNoOther() {
        let p = Pair()
        let other = PhoneOnAPipe()
        p.pairings.add(PhonePairing(id: "other", name: "x", key: other.pairing.key, signingKey: other.pairing.signingKey, pairedAt: 0))
        func says(_ mode: LinkHandshake.Mode, _ who: String) -> Wire {
            let w = Wire()
            p.hub.adopt(w, for: "phone")
            w.onFrame?(LinkProtocol.encode(LinkHandshake.ClientHello(v: 1, mode: mode, who: who, key: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)))
            return w
        }
        #expect(says(.paired, "other").closed && says(.pairing, "other").closed && !says(.paired, "phone").closed)
    }

    @Test func onlyTheRightKindOfAddressIsGoneTo() {
        #expect(LinkLive.url("https://a-b-c.trycloudflare.com")?.absoluteString == "wss://a-b-c.trycloudflare.com/")
        for bad in ["http://a.trycloudflare.com", "https://trycloudflare.com", "https://a.trycloudflare.com.evil.example", "https://x@a.trycloudflare.com",
                    "https://a.trycloudflare.com:81", "https://evil.example/#.trycloudflare.com", "ws://localhost"] { #expect(LinkLive.url(bad) == nil, "\(bad)") }
    }

    @Test func withoutICloudInTheBuildItSaysSoAndNothingHappens() {
        // `swift test` is signed without it, as every copy built from source is.
        #expect(!CloudMail.isPresent && CloudMail(zone: "x") == nil)
        let page = PhoneAppPage.anywhere(there: false, on: true, paired: true, trouble: nil, missing: nil)
        #expect(page.contains("built without iCloud"))
        let signedOut = PhoneAppPage.anywhere(there: true, on: true, paired: true, trouble: .signedOut, missing: nil)
        #expect(signedOut.contains("Sign in to iCloud"))
        #expect(PhoneAppPage.anywhere(there: true, on: true, paired: true, trouble: nil, missing: "brew install cloudflared").contains("brew install cloudflared"))
    }
}
