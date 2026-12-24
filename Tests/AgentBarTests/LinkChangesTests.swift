import Foundation
import Testing
@testable import AgentBar

/// A difference has to lead exactly to the new picture, and one that does not fit must say
/// so instead of drawing something that never was.
@Suite struct LinkChangesTests {
    private struct Dice: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    }
    private func session(_ id: String, _ label: String) -> LinkSession {
        LinkSession(id: id, agent: "claude", agentName: "Claude", state: "tool", label: label, project: id, startedAt: 1, ts: 2, prompt: "p", recap: "", activity: [],
                    subagents: 0, collision: false, cloud: false)
    }
    private func again<T: Codable>(_ v: T) throws -> T { try #require(LinkProtocol.decode(T.self, LinkProtocol.encode(v))) }

    @Test(arguments: 1 ... 40) func anyChangeOfThePictureArrives(_ seed: UInt64) throws {
        var dice = Dice(s: seed &* 0x9E37_79B9), old = LinkSnapshot(), made = 0
        func new() -> LinkSession { made += 1; return session("s\(made)", "a") }
        old.ts = 1; old.sessions = (0 ..< Int.random(in: 0 ... 12, using: &dice)).map { _ in new() }
        for step in 0 ..< 12 {
            var s = old
            s.ts += 1
            for _ in 0 ..< Int.random(in: 0 ... 4, using: &dice) {
                switch Int.random(in: 0 ... 5, using: &dice) {
                case 0: s.sessions.insert(new(), at: Int.random(in: 0 ... s.sessions.count, using: &dice))
                case 1: if !s.sessions.isEmpty { s.sessions.remove(at: Int.random(in: 0 ..< s.sessions.count, using: &dice)) }
                case 2: s.sessions.shuffle(using: &dice)
                case 3: s.paused.toggle()
                case 4: s.desks = [LinkDesk(id: "d", agent: "claude", agentName: "Claude", project: "p", startedAt: 0, glimpse: "\(step)")]
                default: if !s.sessions.isEmpty { s.sessions[Int.random(in: 0 ..< s.sessions.count, using: &dice)].label += "b" }
                }
            }
            let c = try #require(LinkChanges(from: old, to: s))
            #expect(try again(c).applied(to: old) == s)
            old = s
        }
    }

    @Test func nothingNewIsOnlyTheTime() throws {
        var a = LinkSnapshot(); a.ts = 1; a.sessions = [session("a", "x")]
        var b = a; b.ts = 2
        let c = try #require(LinkChanges(from: a, to: b))
        #expect(c.sessions == nil && c.asks == nil && c.desks == nil && c.rest == nil && c.applied(to: a) == b)
        // One session that moved to the front is itself and the places, not everybody.
        b.sessions = [session("b", "y"), session("a", "x")]
        #expect(try #require(LinkChanges(from: a, to: b)).sessions?.items.map(\.id) == ["b"])
    }

    @Test func aDifferenceToAnotherPictureIsRefused() throws {
        var a = LinkSnapshot(); a.sessions = (0 ..< 5).map { session("\($0)", "x") }
        var b = a; b.sessions[4].label = "y"
        let c = try #require(LinkChanges(from: a, to: b))
        #expect(c.applied(to: LinkSnapshot()) == nil)
        // Made up by nobody we know, and still no way to crash.
        for raw in [#"{"at":[9],"items":[]}"#, #"{"at":[],"items":[],"order":[7]}"#, #"{"at":[-1],"items":[],"order":[-1]}"#] {
            #expect(LinkProtocol.decode(LinkMoved<LinkSession>.self, Data(raw.utf8))?.applied(to: a.sessions) == nil)
        }
        for raw in [#"{"drop":-1,"count":2,"at":[],"rows":[]}"#, #"{"drop":0,"count":9000000000,"at":[],"rows":[]}"#, #"{"drop":0,"count":3,"at":[5],"rows":["x"]}"#,
                    #"{"drop":9,"count":1,"at":[0],"rows":["x"]}"#, #"{"drop":0,"count":-3,"at":[],"rows":[]}"#] {
            #expect(LinkProtocol.decode(LinkShift<String>.self, Data(raw.utf8))?.applied(to: ["a", "b"]) == nil)
        }
    }

    @Test(arguments: 1 ... 40) func anyChangeOfRowsArrives(_ seed: UInt64) throws {
        var dice = Dice(s: seed &* 0x51_7C_C1), old = (0 ..< 30).map { "row \($0)" }
        for step in 0 ..< 10 {
            var n = Array(old.dropFirst(Int.random(in: 0 ... 5, using: &dice)))
            for i in 0 ..< Int.random(in: 0 ... 5, using: &dice) { n.append("new \(step) \(i)") }
            if !n.isEmpty, Bool.random(using: &dice) { n[Int.random(in: 0 ..< n.count, using: &dice)] = "other" }
            if Int.random(in: 0 ... 6, using: &dice) == 0 { n = [] }
            #expect(try again(LinkShift(from: old, to: n)).applied(to: old) == n)
            old = n
        }
    }

    /// A terminal that scrolls by one line sends that line, not two hundred.
    @Test func aScreenThatScrollsSendsWhatCame() throws {
        let term = TerminalEmulator(cols: 60, rows: 40)
        func say(_ i: Int) { term.feed(Data("\u{1b}[32m\(i)\u{1b}[0m let total = lines.reduce(0)\r\n".utf8)) }
        for i in 0 ..< 400 { say(i) }
        let old = term.screen(desk: "d"); say(400)
        let new = term.screen(desk: "d"), c = try #require(LinkScreenChange(from: old, to: new))
        #expect(c.lines.drop == 1 && c.lines.rows.count <= 2)
        #expect(try again(c).applied(to: old) == new)
        #expect(LinkProtocol.encode(MacMessage.screenChange(c)).count * 20 < LinkProtocol.encode(MacMessage.screen(new)).count)
        var other = old; other.desk = "e"
        #expect(LinkScreenChange(from: other, to: new) == nil && c.applied(to: other) == nil)
    }

    // MARK: - On a slow road

    @Test func onASlowRoadOnlyTheNewestIsSent() {
        var waits = 0, sent: [MacMessage] = []
        let post = PhonePost(backlog: { waits }, send: { sent.append($0) })
        _ = post.canTakeChanges()
        func screen(_ t: String) -> LinkScreen { LinkScreen(desk: "d", cols: 9, rows: 1, lines: [[.init(t: "$")], [.init(t: t)]], above: 0) }
        post.show(screen("0"))
        waits = PhonePost.full
        for i in 1 ... 50 { post.show(screen("\(i)")) }
        post.drained(); #expect(sent.count == 1)
        waits = 0
        post.drained(); post.drained()
        #expect(sent.count == 2)
        guard case .screenChange(let c) = sent[1] else { Issue.record("a whole screen"); return }
        #expect(c.applied(to: screen("0")) == screen("50"))
        // Another desk, or the same one opened again, starts with a whole one.
        post.turnScreen(); post.show(screen("51"))
        #expect(sent.last == .screen(screen("51")))
    }
}
