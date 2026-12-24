import AppKit
import Testing
@testable import AgentBar

/// Marks on a shown picture, on their way back as a prompt. Nothing is delivered for real.
@MainActor @Suite(.serialized) struct ShowMarksTests {
    private final class Bench {
        let folder = temporaryFolder("marks").appendingPathComponent("marks", isDirectory: true)
        var sessions: [Session] = []
        var block: [String?] = []
        var taken = true
        var sent: [(text: String, session: String)] = [], facts: [[String: Any]] = []
        var file: URL? { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first }
        func send(_ text: String = "Make this larger", picture: Data, show: String = "show") async -> (Bool, String) {
            await withCheckedContinuation { k in
                ShowMarks.send(show: show, text: text, picture: picture, id: "c1", folder: folder, sessions: { self.sessions }, owner: { $0 == "show" ? "s1" : nil },
                               block: { _ in self.block.isEmpty ? nil : self.block.removeFirst() },
                               deliver: { self.sent.append(($0, $1)); $3(self.taken) }, record: { f, _ in self.facts.append(f) }) { k.resume(returning: ($0, $1)) }
            }
        }
    }
    private func bench() throws -> Bench {
        let b = Bench(), url = temporaryFolder("row").appendingPathComponent("s1.json")
        try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": "done", "project": "webshop", "cwd": "/w", "pid": 0, "ts": 1_000, "started": true]).write(to: url)
        b.sessions = [try #require(Session(fileURL: url))]
        return b
    }
    private func picture() throws -> Data {
        let r = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(r.representation(using: .jpeg, properties: [:]))
    }

    @Test func thePictureIsKeptForThisUserAndNamedInThePrompt() async throws {
        let b = try bench()
        #expect(await b.send(picture: try picture()).0)
        let f = try #require(b.file), sent = try #require(b.sent.first)
        let named = sent.text.components(separatedBy: "The picture with my marks: ")
        #expect(sent.session == "s1" && named.first == "Make this larger\n\n")
        // One of the two goes through /var, which is a link.
        #expect(named.last.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == f.resolvingSymlinksInPath().path)
        func mode(_ u: URL) throws -> Int { try #require(FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int) }
        #expect(try mode(f) == 0o600 && mode(b.folder) == 0o700)
        #expect(b.facts.first?["kind"] as? String == "prompt")
        // Marks alone say something too.
        #expect(await b.send("  ", picture: try picture()).0)
        #expect(b.sent.last?.text.contains("I marked something") == true)
    }

    @Test func whatIsRefusedLeavesNothing() async throws {
        let b = try bench(), p = try picture()
        #expect(await b.send(picture: p, show: "other") == (false, "The session that showed it has ended"))
        #expect(await b.send(picture: Data(count: ShowMarks.limit + 1)) == (false, "The picture is too large"))
        #expect(await b.send(picture: Data("#!/bin/sh".utf8)).0 == false)
        #expect(await b.send("!ls", picture: p).0 == false)
        #expect(await b.send("/clear", picture: p).0 == false)
        #expect(await b.send(String(repeating: "a", count: PhonePrompts.limit), picture: p) == (false, "Too long for one message"))
        b.block = ["Stopped"]
        #expect(await b.send(picture: p) == (false, "Stopped"))
        // Stopped while the picture was being drawn.
        b.block = [nil, "Stopped"]
        #expect(await b.send(picture: p) == (false, "Stopped"))
        #expect(b.sent.isEmpty && b.facts.isEmpty && b.file == nil)
        b.taken = false
        #expect(await b.send(picture: p).0 == false)
        #expect(b.facts.isEmpty && b.file == nil)
    }

    @Test func oldOnesGoAndOthersFilesStay() throws {
        let dir = temporaryFolder("marks")
        func put(_ name: String, _ age: TimeInterval) throws -> URL {
            let u = dir.appendingPathComponent(name)
            try Data([1]).write(to: u)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
            return u
        }
        let mine = try (0 ..< 42).map { try put(ShowStore.newID() + ".jpg", Double($0) * 60) }
        let old = try put(ShowStore.newID() + ".png", 8 * 86_400), other = try put("notes.jpg", 90 * 86_400)
        ShowMarks.prune(dir)
        let there = mine.map { FileManager.default.fileExists(atPath: $0.path) }
        #expect(there.prefix(40).allSatisfy { $0 } && !there[40] && !there[41])
        #expect(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: other.path))
    }
}
