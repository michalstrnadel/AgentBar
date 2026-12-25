import AppKit
import ImageIO
import Testing
@testable import AgentBar

/// A person's own picture with a prompt and with a new task. Nothing is delivered or started.
@MainActor @Suite(.serialized) struct PromptPhotoTests {
    private let folder = temporaryFolder("photos").appendingPathComponent("marks", isDirectory: true)
    private var kept: [URL] { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }

    /// With a place in it, as a camera writes one.
    private func picture() throws -> Data {
        let r = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let out = NSMutableData(), d = try #require(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(d, try #require(r.cgImage), [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 50.08, kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
        #expect(CGImageDestinationFinalize(d))
        return out as Data
    }
    private func start(_ text: String = "Do it like this", agent: String = "claude", picture: Data, allowed: Bool = true, paused: Bool = false, takes: Bool = true) async -> (Bool, String, [String]) {
        var went: [String] = []
        let r = await withCheckedContinuation { k in
            PromptPhoto.start(agent: agent, text: text, picture: picture, folder: folder, allowed: allowed, paused: paused,
                              go: { went.append($0); $1(takes, takes ? "Started" : "That folder is not there any more") }) { k.resume(returning: ($0, $1)) }
        }
        return (r.0, r.1, went)
    }

    @Test func aTaskNamesThePictureAndNothingOfThePlaceIsKept() async throws {
        let p = try picture()
        #expect(String(describing: CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithData(p as CFData, nil)), 0, nil)).contains("GPS"))
        let r = await start(picture: p)
        let file = try #require(kept.first)
        #expect(r.0 && r.2.first?.hasPrefix("Do it like this\n\nThe picture: ") == true && r.2.first?.hasSuffix(file.lastPathComponent) == true)
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o600)
        let props = String(describing: CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithURL(file as CFURL, nil)), 0, nil))
        #expect(!props.contains("GPS"))
        // A picture alone says something too.
        #expect(await start("  ", picture: p).2.first?.contains("Look at this picture") == true)
    }

    @Test func whatIsRefusedStartsNothingAndLeavesNothing() async throws {
        let p = try picture()
        #expect(await start(picture: p, allowed: false).1 == DeskHub.notAllowed)
        #expect(await start(picture: p, paused: true).1 == DeskHub.stopped)
        #expect(await start(picture: Data(count: ShowMarks.limit + 1)).1 == "The picture is too large")
        #expect(await start("!ls", picture: p).1 == "A task cannot start with ! or /")
        #expect(await start(String(repeating: "a", count: PhonePrompts.limit), picture: p).1 == "Too long for one message")
        for r in [await start(picture: Data("#!/bin/sh".utf8)), await start(agent: "antigravity", picture: p), await start(agent: "nobody", picture: p)] { #expect(!r.0 && r.2.isEmpty) }
        // Kept and named, and gone again when the start did not happen.
        let r = await start(picture: p, takes: false)
        #expect(!r.0 && r.2.count == 1)
        #expect(kept.isEmpty)
    }

    /// The same road as marks, with the session named and other words.
    @Test func aPromptGoesToTheSessionItNames() async throws {
        let url = temporaryFolder("row").appendingPathComponent("s1.json")
        try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": "done", "project": "webshop", "cwd": "/w", "pid": 0, "ts": 1_000, "started": true]).write(to: url)
        let s = try #require(Session(fileURL: url)), p = try picture()
        var sent: [(String, String)] = []
        func send(_ id: String) async -> (Bool, String) {
            await withCheckedContinuation { k in
                ShowMarks.send(show: id, text: "Fix this", picture: p, id: "c", folder: folder, words: PromptPhoto.words, ended: "That session has ended", sessions: { [s] }, owner: { $0 },
                               block: { _ in nil }, deliver: { sent.append(($0, $1)); $3(true) }, record: { _, _ in }) { k.resume(returning: ($0, $1)) }
            }
        }
        #expect(await send("s2") == (false, "That session has ended"))
        #expect(await send("s1").0)
        #expect(sent.count == 1 && sent[0].1 == "s1" && sent[0].0.hasPrefix("Fix this\n\nThe picture: "))
    }
}

/// Which model a new task starts with.
@Suite struct AgentModelsTests {
    private let anywhere: (String) -> String? = { "/opt/agents/" + $0 }
    private func argv(_ agent: String, _ model: String?, _ prompt: String = "go") -> [String]? {
        Launcher.argv(for: .init(agent: Agent.byID(agent), cwd: "/tmp", prompt: prompt, model: model), using: anywhere)
    }

    @Test func onlyWhatIsOnTheListReachesTheCommand() {
        #expect(argv("claude", "opus") == ["/opt/agents/claude", "--model", "opus", "go"])
        #expect(argv("gemini", "flash-lite", "") == ["/opt/agents/gemini", "--model", "flash-lite"])
        #expect(argv("claude", nil) == ["/opt/agents/claude", "go"])
        for bad in ["", "gpt-6", "opus --dangerously-skip-permissions", "--dangerously-skip-permissions", "Opus", "pro", "opus\n"] { #expect(argv("claude", bad) == nil) }
        // An agent without a list takes none, whatever it is called.
        #expect(argv("codex", "opus") == nil && argv("codex", nil) != nil)
        for (agent, l) in AgentModels.offered { #expect(Agent.byID(agent).cli != nil && !l.isEmpty && l.allSatisfy { !$0.id.hasPrefix("-") }) }
    }

    @Test func aStartWithAnUnknownModelIsRefused() async {
        let r = PhoneStart.plan(agent: "claude", project: "nowhere", text: "go", model: "x", sessions: [], using: anywhere)
        if case .success = r { Issue.record("started") }
        let said = await withCheckedContinuation { k in
            DeskHub.perform(.start(agent: "claude", project: "x", text: "go", how: .init(model: "x")), id: "1", sessions: [], prompts: true, paused: false, record: { _, _ in }) { k.resume(returning: ($0, $1)) }
        }
        #expect(said == (false, AgentModels.unknown))
    }

    @Test func thePhoneIsToldWhichThereAre() {
        var s = LinkSnapshot()
        PhoneSnapshot.offer(.init(folders: [], agents: [Agent.byID("claude"), Agent.byID("codex")]), sessions: [], into: &s)
        #expect(s.starters[0].models?.map(\.id) == ["opus", "sonnet", "haiku", "fable"] && s.starters[1].models == nil)
    }

    /// Neither side knows the new words: an older phone's task still starts, and what an older
    /// Mac says still reads.
    @Test func olderOnesStillTalk() throws {
        let old = Data(#"{"start":{"agent":"claude","how":{"background":true,"lane":false},"project":"p","text":"go"}}"#.utf8)
        #expect(LinkProtocol.decode(LinkAction.self, old) == .start(agent: "claude", project: "p", text: "go", how: LinkStart()))
        // Left out, not null, so that nothing new is on the wire unless it is used.
        #expect(LinkProtocol.encode(LinkAction.start(agent: "claude", project: "p", text: "go", how: LinkStart())) == old)
        #expect(LinkProtocol.decode(LinkStarter.self, Data(#"{"id":"claude","name":"Claude","takesPrompt":true}"#.utf8))?.models == nil)
        struct OldStarter: Codable { var id: String; var name: String; var takesPrompt: Bool }
        #expect(LinkProtocol.decode(OldStarter.self, LinkProtocol.encode(LinkStarter(id: "claude", name: "Claude", takesPrompt: true, models: AgentModels.offered["claude"])))?.id == "claude")
        #expect(LinkSnapshot().takesPhotos == nil && !String(decoding: LinkProtocol.encode(LinkSnapshot()), as: UTF8.self).contains("takesPhotos"))
        #expect(LinkAction.photo(session: "s", text: "", picture: Data()).needsProof)
        // The largest of each fits a frame from the phone.
        let big = Data(count: ShowMarks.limit), words = String(repeating: "é", count: PhonePrompts.limit)
        for a in [LinkAction.photo(session: "s", text: words, picture: big), .start(agent: "claude", project: "p", text: words, how: LinkStart(photo: big))] {
            #expect(LinkProtocol.encode(PhoneMessage.command(.init(id: "x", body: LinkProtocol.encode(a), proof: Data(count: 72)))).count < 1024 * 1024 - 64)
        }
    }
}
