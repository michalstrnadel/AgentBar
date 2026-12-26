import Foundation
import Testing
@testable import AgentBar

/// The hub with a phone at the other end of a pipe in memory.
@Suite struct PhoneHubTalkTests {
    @Test @MainActor func aPhoneAsksToBeToldAndIsKeptAndTalksAreAnswered() async throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("phones-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let phone = PhoneOnAPipe(), pairings = PhonePairings(file: file)
        pairings.add(phone.pairing)
        let hub = PhoneHub(pairings: pairings, port: 0)
        // As from a relay: a stranger at the door has only six seconds.
        hub.adopt(phone.mac, fromRelay: phone.pairing.id)
        phone.connect()
        #expect(try await phone.until { if case .pong = $0 { true } else { nil } } == true)

        let wish = LinkPushWish(token: String(repeating: "ab", count: 32), discreet: true)
        phone.say(.push(wish))
        phone.say(.wantTalk(session: "nobody"))
        let talk = try #require(try await phone.until { if case .talk(let t) = $0 { t } else { nil } })
        #expect(talk.session == "nobody" && talk.missing == "That session has ended")
        #expect(PhonePairings(file: file).all.first?.wish == wish)

        // Not signed, not started; signed, still only where prompts are allowed.
        let start = LinkAction.start(agent: "claude", project: "x", text: "go", how: LinkStart(background: false))
        try phone.act(start, id: "1", signed: false)
        try phone.act(start, id: "2", signed: true)
        func said(_ id: String) async throws -> String? { try await phone.until { if case .result(id, false, let t) = $0 { t } else { nil } } }
        #expect(try await said("1") == "Not confirmed with Face ID")
        #expect(try await said("2")?.contains("Turn on prompts") == true)
        // A task in line is no way around either: it is a prompt that goes later.
        let line = LinkAction.task(.add(LinkTaskDraft(text: "go", agent: "claude", project: "x")))
        try phone.act(line, id: "3", signed: false)
        try phone.act(line, id: "4", signed: true)
        #expect(try await said("3") == "Not confirmed with Face ID")
        #expect(try await said("4")?.contains("prompts") == true)
        phone.mac.close()
        #expect(hub.connected.isEmpty)
    }
}
