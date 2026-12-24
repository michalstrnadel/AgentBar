import CryptoKit
import Foundation
import Testing
@testable import AgentBar

@Suite struct PhoneLinkTests {
    private func pair(secretA: Data, secretB: Data) throws -> (LinkHandshake.Keys, LinkHandshake.Keys) {
        let a = Curve25519.KeyAgreement.PrivateKey(), b = Curve25519.KeyAgreement.PrivateKey()
        let ch = Data("client".utf8), sh = Data("server".utf8)
        return (try LinkHandshake.keys(mine: a, theirs: b.publicKey.rawRepresentation, secret: secretA, clientHello: ch, serverHello: sh),
                try LinkHandshake.keys(mine: b, theirs: a.publicKey.rawRepresentation, secret: secretB, clientHello: ch, serverHello: sh))
    }

    @Test func bothEndsAgreeAndTalk() throws {
        let s = LinkRandom.bytes(32)
        let (p, m) = try pair(secretA: s, secretB: s)
        #expect(p.code == m.code && p.code.count == 6)
        #expect(p.pairing == m.pairing && p.binding == m.binding)
        var phone = LinkChannel(keys: p, isMac: false), mac = LinkChannel(keys: m, isMac: true)
        #expect(try mac.open(phone.seal(Data("one".utf8))) == Data("one".utf8))
        #expect(try phone.open(mac.seal(Data("two".utf8))) == Data("two".utf8))
    }

    @Test func aWrongSecretOpensNothing() throws {
        let (p, m) = try pair(secretA: LinkRandom.bytes(32), secretB: LinkRandom.bytes(32))
        var phone = LinkChannel(keys: p, isMac: false), mac = LinkChannel(keys: m, isMac: true)
        let f = try phone.seal(Data("x".utf8))
        #expect(throws: (any Error).self) { try mac.open(f) }
    }

    @Test func replayReorderReflectionAndTamperingFail() throws {
        let s = LinkRandom.bytes(32)
        let (p, m) = try pair(secretA: s, secretB: s)
        var phone = LinkChannel(keys: p, isMac: false), mac = LinkChannel(keys: m, isMac: true)
        let one = try phone.seal(Data("1".utf8)), two = try phone.seal(Data("2".utf8))
        #expect(throws: (any Error).self) { try mac.open(two) }
        _ = try mac.open(one)
        #expect(throws: (any Error).self) { try mac.open(one) }
        var bad = two; bad[bad.startIndex] ^= 1
        #expect(throws: (any Error).self) { try mac.open(bad) }
        #expect(throws: (any Error).self) { try phone.open(two) }
    }

    @Test func theOfferSurvivesTheCode() {
        let o = LinkOffer.make(service: "Míšův Mac", hosts: ["192.168.1.4", "100.80.1.2"])
        #expect(LinkOffer(text: o.text) == o)
        #expect(LinkOffer(text: "https://example.com") == nil)
        #expect(LinkOffer(text: String(o.text.dropLast(60))) == nil)
    }

    @Test func framesArriveInPiecesAndRefuseHugeLengths() throws {
        var f = LinkFrames()
        let wire = LinkFrames.frame(Data("hello".utf8)) + LinkFrames.frame(Data("you".utf8))
        var got: [Data] = []
        for b in wire { f.append(Data([b])); while let x = try f.next() { got.append(x) } }
        #expect(got == [Data("hello".utf8), Data("you".utf8)])
        var g = LinkFrames(); g.append(Data([0x7f, 0xff, 0xff, 0xff]))
        #expect(throws: (any Error).self) { try g.next() }
    }

    @Test func aSignatureIsForOneCommandOnOneConnection() throws {
        let key = P256.Signing.PrivateKey(), binding = LinkRandom.bytes(32)
        var c = LinkCommand(id: "c1", body: LinkProtocol.encode(LinkAction.resume), proof: nil)
        c.proof = try key.signature(for: LinkSigning.message(binding: binding, id: c.id, body: c.body)).derRepresentation
        let pub = key.publicKey.x963Representation
        #expect(LinkSigning.verify(c, binding: binding, publicKey: pub))
        #expect(!LinkSigning.verify(c, binding: LinkRandom.bytes(32), publicKey: pub))
        var other = c; other.body = LinkProtocol.encode(LinkAction.prompt(session: "s", text: "x"))
        #expect(!LinkSigning.verify(other, binding: binding, publicKey: pub))
        other = c; other.id = "c2"
        #expect(!LinkSigning.verify(other, binding: binding, publicKey: pub))
        other = c; other.proof = nil
        #expect(!LinkSigning.verify(other, binding: binding, publicKey: pub))
    }

    @Test func onlyWhatStopsThingsGoesWithoutFaceID() {
        #expect(!LinkAction.stopAll.needsProof && !LinkAction.deny(file: "", identity: "", note: " ").needsProof)
        // A note tells the agent what to do, which is a prompt by another name.
        #expect(LinkAction.deny(file: "", identity: "", note: "Push it instead").needsProof)
        for a in [LinkAction.allow(file: "", identity: "", digest: Data()), .resume, .prompt(session: "", text: ""),
                  .mark(show: "", text: "", picture: Data()), .rewind(session: "", point: "", digest: Data()), .answer(file: "", identity: "", labels: []),
                  .start(agent: "", project: "", text: "", how: LinkStart(background: false))] { #expect(a.needsProof) }
    }

    // MARK: What may be allowed from the phone

    private func request(_ context: String, tool: String = "Bash", path: String = "") -> ApprovalRequest {
        let json = #"{"sessionId":"s1","agent":"claude","toolName":"\#(tool)","display":"x","filePath":"\#(path)","cwd":"/Users/x/repo","context":\#(context),"pid":1,"hookPid":2,"ts":1789646400}"#
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("req-\(UUID().uuidString).json")
        try! Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return ApprovalRequest(fileURL: url)!
    }

    @Test func aShortCommandMayAFarReachingOneMayNot() {
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"bash","command":"swift test"}"#)) == "")
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"bash","command":"sudo ls /etc"}"#)) != "")
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"bash","command":"ls\u200b"}"#)) != "")
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"plan","plan":"do it"}"#, tool: "ExitPlanMode")) != "")
    }

    @Test func anEditMayOnlyWhenAllOfItIsThere() {
        let p = "/Users/x/repo/a.swift"
        let long = String(repeating: "a", count: 1500) + "…"
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"diff","old":"a","new":"b","more":0}"#, tool: "Edit", path: p)) == "")
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"diff","old":"a","new":"\#(long)","more":0}"#, tool: "Edit", path: p)) != "")
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"diff","old":"a","new":"b","more":3}"#, tool: "MultiEdit", path: p)) != "")
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"write","preview":"hi","lines":1}"#, tool: "Write", path: p)) == "")
        #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"write","preview":"hi","lines":1}"#, tool: "Write")) != "")
    }

    @Test func aPathThatDrawsAsAnotherMayNot() {
        for p in ["/Users/x/repo/a\\u202Etxt.sh", "/Users/x/repo/a\\u200b.swift", "/Users/x/repo/a\\n.swift"] {
            #expect(PhoneSnapshot.allowBlock(request(#"{"kind":"diff","old":"a","new":"b","more":0}"#, tool: "Edit", path: p)) != "")
        }
    }

    @Test func theDigestIsOfWhatWasRead() throws {
        let a = PhoneSnapshot.ask(request(#"{"kind":"bash","command":"ls"}"#), project: "p")
        let b = PhoneSnapshot.ask(request(#"{"kind":"bash","command":"ls -a"}"#), project: "p")
        let sent = try #require(LinkProtocol.decode(LinkAsk.self, LinkProtocol.encode(a)))
        #expect(sent.digest == a.digest)
        #expect(a.digest != b.digest)
    }

    @Test func promptsAndIdsAreKeptToThemselves() {
        #expect(PhonePrompts.clean(" run it ") == "run it")
        for bad in ["", "  ", "!ls", "/clear", "a\u{1b}[2J", String(repeating: "x", count: 4001)] { #expect(PhonePrompts.clean(bad) == nil) }
        #expect(PhonePrompts.safe("98496019-b413"))
        for bad in ["", "../x", "a/b", ".hidden"] { #expect(!PhonePrompts.safe(bad)) }
        #expect(PhoneHub.pointID("3f2a1b9c"))
        for bad in ["--force", "HEAD", "3f2"] { #expect(!PhoneHub.pointID(bad)) }
    }

    @Test func answersAreOnesThatWereOffered() {
        let q = ApprovalRequest.Context.Question(question: "?", header: "", options: [("A", ""), ("B", "")], multiSelect: false)
        #expect(PhoneHub.valid([["A"]], for: [q]))
        for bad in [[], [["C"]], [["A", "B"]], [[]], [["A"], ["B"]]] as [[[String]]] { #expect(!PhoneHub.valid(bad, for: [q])) }
        // The person's own words stand in for the one choice, never beside it, never blank.
        #expect(PhoneHub.valid([[]], words: ["Neither"], for: [q]))
        for (l, w) in [([[]], [" \n"]), ([["A"]], ["and more"]), ([[]], []), ([["C"]], ["x"])] as [([[String]], [String])] { #expect(!PhoneHub.valid(l, words: w, for: [q])) }
        let many = ApprovalRequest.Context.Question(question: "?", header: "", options: [("A", ""), ("B", "")], multiSelect: true)
        #expect(PhoneHub.valid([["A", "B"]], words: ["and C"], for: [many]))
    }

    /// A phone from before own words sends none, and one from after is read by an older Mac.
    @Test func anAnswerWithoutWordsIsTheSameBytes() throws {
        let a = LinkAction.answer(file: "f", identity: "i", labels: [["A"]])
        #expect(!String(decoding: LinkProtocol.encode(a), as: UTF8.self).contains("words"))
        #expect(LinkProtocol.decode(LinkAction.self, Data(#"{"answer":{"file":"f","identity":"i","labels":[["A"]]}}"#.utf8)) == a)
        #expect(LinkProtocol.decode(LinkAction.self, LinkProtocol.encode(LinkAction.answer(file: "f", identity: "i", labels: [[]], words: ["x"]))) != a)
    }
}

/// What the phone shows of an agent's words, and what a rewind is a yes to.
struct PhoneYesTests {
    @Test func theAgentsWordsHideNothing() {
        #expect(PhoneSnapshot.plain("Run\u{202E} the\u{200B} tests\n") == "Run the tests")
    }
    @Test func aLongerRewindIsAnotherRewind() {
        let a = Rewind.Outcome(ok: true, restored: ["b", "a"]), b = Rewind.Outcome(ok: true, restored: ["a", "b"])
        let more = Rewind.Outcome(ok: true, restored: ["a", "b", "c"]), moved = Rewind.Outcome(ok: true, restored: ["a"], removed: ["b"])
        #expect(PhoneSnapshot.rewindDigest(a) == PhoneSnapshot.rewindDigest(b))
        #expect(PhoneSnapshot.rewindDigest(a) != PhoneSnapshot.rewindDigest(more))
        #expect(PhoneSnapshot.rewindDigest(a) != PhoneSnapshot.rewindDigest(moved))
    }
}
