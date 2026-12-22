import Foundation
import Testing
@testable import AgentBar

@Suite struct HollowRowTests {
    private func session(_ json: String) -> Session {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hollow-\(UUID().uuidString).json")
        try! json.data(using: .utf8)!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return Session(fileURL: url)!
    }

    @Test func aFinishedRowThatSaysNothingIsHidden() {
        let s = session(#"{"started":true,"agent":"antigravity","state":"done","entrypoint":"cli"}"#)
        #expect(SessionStore.isHollow(s))
    }

    @Test func aFolderOrAPromptIsEnoughToShow() {
        #expect(!SessionStore.isHollow(session(#"{"agent":"antigravity","state":"done","cwd":"/tmp/x"}"#)))
        #expect(!SessionStore.isHollow(session(#"{"agent":"antigravity","state":"done","prompt":"fix it"}"#)))
    }

    @Test func workingWaitingAndFailedRowsAlwaysShow() {
        for state in ["thinking", "tool", "permission", "question", "error", "idle"] {
            #expect(!SessionStore.isHollow(session(#"{"agent":"antigravity","state":"\#(state)"}"#)))
        }
    }
}
