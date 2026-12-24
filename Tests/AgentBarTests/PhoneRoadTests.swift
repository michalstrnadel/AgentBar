import Foundation
import Testing
@testable import AgentBar

/// Large things on a slow line: a request that waits on the person has to get past them.
@Suite struct PhoneRoadTests {
    @Test func picturesWaitForTheLineAndForEachOther() {
        var line = 0, sent: [LinkPicture] = [], loads: [String] = []
        let p = PhonePictures(backlog: { line }, send: { line += 100_000; sent.append($0) }, load: { id, done in
            loads.append(id)
            done((0 ..< 4).map { LinkPicture(id: id, chunk: Data([UInt8($0)]), done: $0 == 3, error: nil) })
        })
        p.want("a"); p.want("b"); p.want("b")
        #expect(sent.count == 1 && loads == ["a"])
        for _ in 0 ..< 20 { line = 0; p.drained() }
        #expect(sent.map(\.id) == ["a", "a", "a", "a", "b", "b", "b", "b"])
        // One that asks and never reads costs one picture.
        line = 1_000_000; loads = []; sent = []
        for i in 0 ..< 50 { p.want("x\(i)") }
        #expect(loads.count == 1 && sent.allSatisfy { $0.error != nil })
    }

    @Test func aDifferenceKnowsWhatItIsADifferenceTo() throws {
        func ask(_ id: String) -> LinkSnapshot { var s = LinkSnapshot(); s.macName = id; return s }
        var a = ask("one"), b = ask("two"), c = ask("two")
        a.ts = 1; b.ts = 2; c.ts = 3
        // The phone could not read b, and gets the difference from b to c.
        #expect(try #require(LinkChanges(from: b, to: c)).applied(to: a) == nil)
    }

    /// The folder above is moved away and made anew: the watch has to find the new one.
    @Test @MainActor func aWatchFollowsThePathAndNotTheOldFolder() async throws {
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-watch-\(UUID().uuidString)")
        let home = top.appendingPathComponent("home"), dir = home.appendingPathComponent("in")
        defer { try? FileManager.default.removeItem(at: top) }
        var told = 0
        let make: (URL) -> Bool = { (try? FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)) != nil }
        let w = FolderWatch(dir, anyway: 0.2, make: make) { told += 1 }
        try FileManager.default.moveItem(at: home, to: top.appendingPathComponent("old"))
        #expect(make(dir))
        try await Task.sleep(for: .seconds(1))
        let new = FileManager.default.fileExists(atPath: dir.path)
        #expect(new && w.isThere)
    }
}
