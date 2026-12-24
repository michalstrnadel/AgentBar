import Foundation
import Testing
@testable import AgentBar

/// A home made up for each test: nothing here looks at a real one.
private final class Home {
    let url: URL
    let backups: URL
    let store = AgentMemoryStore()

    init() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        url = AgentMemoryStore.resolve(u)!
        backups = url.appendingPathComponent(".agentbar/memory-backups")
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func at(_ p: String) -> URL { url.appendingPathComponent(p) }

    @discardableResult func write(_ p: String, _ s: String) throws -> URL {
        let u = at(p)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: u)
        return u
    }

    func link(_ p: String, to target: String) throws {
        let u = at(p)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: u.path, withDestinationPath: target.hasPrefix("/") ? target : at(target).path)
    }

    func places(_ environment: [String: String] = [:]) -> AgentMemoryPlaces {
        var p = AgentMemoryPlaces(home: url, environment: environment)
        p.policy = at("policy/CLAUDE.md")
        return p
    }

    func list(_ projects: [String] = [], _ environment: [String: String] = [:]) -> [LinkMemory] {
        store.list(places(environment), projects: projects.map { .init(name: "", cwd: at($0).path) })
    }

    func save(_ m: LinkMemory, _ text: String, base: Data? = nil) -> AgentMemoryStore.Saved {
        store.save(m.id, text: text, base: base ?? store.text(m.id, home: url).digest, home: url, backups: backups)
    }
}

@Suite struct AgentMemoryListTests {
    @Test func oneFileUnderSeveralNamesIsOneMemory() throws {
        let h = try Home()
        try h.write("Projects/shared/PERSONAL.md", "# How I work\n\nBe brief and direct with me, always.\n")
        try h.link(".claude/CLAUDE.md", to: "Projects/shared/PERSONAL.md")
        try h.link(".codex/AGENTS.md", to: "Projects/shared/PERSONAL.md")
        try h.link(".gemini/GEMINI.md", to: "Projects/shared/PERSONAL.md")
        let all = h.list()
        try #require(all.count == 1)
        #expect(all[0].agents == ["claude", "codex", "gemini"])
        #expect(all[0].title == "How I work")
        #expect(all[0].summary == "Be brief and direct with me, always.")
        #expect(all[0].place == "~/.claude/CLAUDE.md")
        #expect(all[0].project == nil && all[0].locked == nil)
    }

    @Test func everyConfigFolderCounts() throws {
        let h = try Home()
        try h.write(".claude/CLAUDE.md", "# One")
        try h.write("elsewhere/CLAUDE.md", "# Two")
        try h.write("elsewhere/rules/deep/style.md", "Use tabs in every file you write.")
        try h.write("policy/CLAUDE.md", "# Company")
        let all = h.list([], ["CLAUDE_CONFIG_DIR": h.at("elsewhere").path])
        #expect(Set(all.map(\.title)) == ["One", "Two", "Style", "Company"])
        #expect(all.first { $0.title == "Company" }?.locked == AgentMemoryPlaces.managed)
    }

    @Test func aProjectHasItsFilesAndClaudesNotes() throws {
        let h = try Home()
        try FileManager.default.createDirectory(at: h.at("Code/shop/.git"), withIntermediateDirectories: true)
        for d in [".codex", ".cursor", ".copilot"] { try FileManager.default.createDirectory(at: h.at(d), withIntermediateDirectories: true) }
        try h.write("Code/shop/CLAUDE.md", "# Shop\nSee [the notes](docs/x.md) and @AGENTS.md first.")
        try h.write("Code/shop/AGENTS.md", "Build with make, never by hand.")
        try h.write("Code/shop/.cursor/rules/ui.mdc", "---\ndescription: Buttons are 44 points\n---\nx")
        try h.write("Code/shop/.github/copilot-instructions.md", "Answer in Czech when asked in Czech.")
        let notes = ".claude/projects/" + WeightReader.slugify(h.at("Code/shop").path) + "/memory/"
        try h.write(notes + "MEMORY.md", "- [Taste](feedback_taste.md) \u{2014} flat\n- [Gone](gone.md)")
        try h.write(notes + "feedback_taste.md", "---\nname: feedback_taste\ndescription: \"No glows\"\ntype: feedback\n---\nFlat. See [[money]].")
        try h.write(notes + "money.md", "---\nname: money\ndescription: Prices are with tax\n---\n")
        // The agent stands in a subfolder: still the same project.
        try FileManager.default.createDirectory(at: h.at("Code/shop/web"), withIntermediateDirectories: true)
        let all = h.list(["Code/shop/web", "Code/shop"])
        func m(_ t: String) throws -> LinkMemory { try #require(all.first { $0.title == t }) }
        #expect(all.count == 7)
        #expect(all.allSatisfy { $0.project == "shop" })
        #expect(try m("Shop").agents == ["claude", "copilot"])
        // Claude has its own file here, so AGENTS.md is the others'.
        #expect(try m("AGENTS.md").agents == ["codex", "cursor", "copilot"])
        #expect(try m("Shop").links == [m("AGENTS.md").id])
        #expect(try m("Ui").summary == "Buttons are 44 points")
        let index = try m("Memory index"), taste = try m("Feedback taste")
        #expect(index.kind == .index && index.links == [taste.id])
        #expect(taste.kind == .memory && taste.summary == "No glows")
        #expect(taste.links == [try m("Money").id])
    }

    @Test func worktreesShareTheirRepository() throws {
        let h = try Home()
        try FileManager.default.createDirectory(at: h.at("Code/shop/.git/worktrees/lane"), withIntermediateDirectories: true)
        try h.write("Code/shop/CLAUDE.md", "# Shop")
        try h.write("Lanes/lane/CLAUDE.md", "# Shop")
        try h.write("Lanes/lane/.git", "gitdir: \(h.at("Code/shop/.git/worktrees/lane").path)\n")
        #expect(h.list(["Lanes/lane", "Code/shop"]).map(\.place) == ["~/Code/shop/CLAUDE.md"])
    }

    @Test func claudeReadsAgentsOnlyWithoutItsOwnFile() throws {
        let h = try Home()
        try FileManager.default.createDirectory(at: h.at(".claude"), withIntermediateDirectories: true)
        try h.write("a/AGENTS.md", "# A")
        #expect(h.list(["a"]).first?.agents == ["claude"])
        try h.write("CLAUDE.md", "# Home")
        let all = h.list(["a"])
        #expect(all.first { $0.title == "Home" }?.project == nil)
        // Nobody here reads it now, so it says who it is for.
        #expect(all.first { $0.title == "A" }?.agents == ["codex", "cursor", "copilot", "antigravity", "qwen", "opencode"])
    }

    @Test func aLinkOutOfItsProjectShowsNotesOnly() throws {
        let h = try Home()
        try h.write(".ssh/id_rsa", "-----BEGIN" + " OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----")
        try h.write(".ssh/notes.md", "hidden")
        try h.write("other/shared.md", "# Shared")
        try h.write("other/data.txt", "x")
        try h.link("p/CLAUDE.md", to: ".ssh/id_rsa")
        try h.link("p/CLAUDE.local.md", to: ".ssh/notes.md")
        try h.link("p/AGENTS.md", to: "other/shared.md")
        try h.link("p/GEMINI.md", to: "/etc/hosts")
        try h.link("p/QWEN.md", to: "other/data.txt")
        let all = h.list(["p"])
        #expect(all.map(\.title) == ["Shared"])
        #expect(all.first?.locked == "It is a link out of its project")
        // The same in a folder agents write their notes to.
        try h.link(".claude/projects/\(WeightReader.slugify(h.at("p").path))/memory/key.md", to: ".ssh/id_rsa")
        #expect(h.list(["p"]).count == 1)
    }

    @Test func whatIsNotPlainTextIsLocked() throws {
        let h = try Home()
        try h.write(".codex/memories/MEMORY.md", "# Made by Codex")
        try h.write(".codex/memories_1.sqlite", "SQLite format 3")
        let u = try h.write(".claude/CLAUDE.md", "x")
        try Data([0xff, 0xfe, 0x00, 0x41]).write(to: u)
        try h.write(".gemini/GEMINI.md", String(repeating: "long enough\n", count: 20_000))
        #expect(mkfifo(h.at(".gemini/AGENTS.md").path, 0o600) == 0)
        let all = h.list()
        func lock(_ p: String) -> String? { all.first { $0.place == p }?.locked }
        #expect(lock("~/.codex/memories/MEMORY.md") == AgentMemoryPlaces.generated)
        #expect(lock("~/.codex/memories_1.sqlite") == "A database only Codex can read")
        #expect(lock("~/.claude/CLAUDE.md") == "It is not plain text")
        #expect(lock("~/.gemini/GEMINI.md") == "It is too long to change from here")
        #expect(all.count == 4)
        let long = try #require(all.first { $0.place == "~/.gemini/GEMINI.md" })
        #expect(h.store.text(long.id, home: h.url).text.utf8.count == AgentMemoryStore.limit)
        let db = try #require(all.first { $0.place.hasSuffix("sqlite") })
        #expect(h.store.text(db.id, home: h.url).missing != nil)
    }

    @Test func aChangeIsSeenAndAnUnknownIdReadsNothing() throws {
        let h = try Home()
        try h.write(".claude/CLAUDE.md", "# Before")
        #expect(h.list().first?.title == "Before")
        try h.write(".claude/CLAUDE.md", "# After it")
        let m = try #require(h.list().first)
        #expect(m.title == "After it")
        #expect(h.store.text(h.at(".claude/CLAUDE.md").path, home: h.url).missing != nil)
        try FileManager.default.removeItem(at: h.at(".claude/CLAUDE.md"))
        #expect(h.store.text(m.id, home: h.url).missing == "It is not there any more")
    }

    @Test func tooManyDropTheOldestNotes() {
        func m(_ i: Int, _ k: LinkMemory.Kind) -> LinkMemory {
            LinkMemory(id: "\(k)\(i)", agents: [], kind: k, title: "", summary: "", project: "p", place: "", changedAt: Double(i), bytes: 0)
        }
        let all = AgentMemoryStore.trimmed((0..<500).map { m($0, .memory) } + [m(0, .instructions)])
        #expect(all.count == 400)
        #expect(all.first?.kind == .instructions && all[1].id == "memory499" && all.last?.id == "memory101")
    }
}

@Suite struct AgentMemorySaveTests {
    @Test func aSaveFollowsTheLinkAndKeepsWhatWas() throws {
        let h = try Home()
        let real = try h.write("notes/me.md", "# Old\n")
        chmod(real.path, 0o640)
        try h.link(".claude/CLAUDE.md", to: "notes/me.md")
        let m = try #require(h.list().first)
        #expect(h.save(m, "# New\n") == .saved(place: "~/.claude/CLAUDE.md", top: ""))
        #expect(try String(contentsOf: real, encoding: .utf8) == "# New\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: h.at(".claude/CLAUDE.md").path) == real.path)
        #expect(AgentMemoryStore.stat(real)?.mode == 0o640)
        let kept = try FileManager.default.contentsOfDirectory(atPath: h.backups.path)
        try #require(kept.count == 1)
        let copy = h.backups.appendingPathComponent(kept[0])
        #expect(try String(contentsOf: copy, encoding: .utf8) == "# Old\n")
        #expect(AgentMemoryStore.stat(copy)?.mode == 0o600 && AgentMemoryStore.stat(h.backups)?.mode == 0o700)
        // Nothing half-written stays beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: h.at("notes").path) == ["me.md"])
        #expect(h.save(m, "# New\n") == .same)
    }

    @Test func onlyWhatWasReadIsReplaced() throws {
        let h = try Home()
        try h.write(".claude/CLAUDE.md", "# Old")
        let m = try #require(h.list().first), read = h.store.text(m.id, home: h.url).digest
        try h.write(".claude/CLAUDE.md", "# An agent was here")
        #expect(h.save(m, "# Mine", base: read) == .no("It changed on the Mac since you read it"))
        #expect(try String(contentsOf: h.at(".claude/CLAUDE.md"), encoding: .utf8) == "# An agent was here")
        #expect(!FileManager.default.fileExists(atPath: h.backups.path))
    }

    @Test func aLinkTurnedElsewhereIsNotFollowed() throws {
        let h = try Home()
        try h.write("a.md", "same"); try h.write(".zshrc", "same")
        try h.link(".claude/CLAUDE.md", to: "a.md")
        let m = try #require(h.list().first), read = h.store.text(m.id, home: h.url).digest
        try FileManager.default.removeItem(at: h.at(".claude/CLAUDE.md"))
        try h.link(".claude/CLAUDE.md", to: ".zshrc")
        #expect(h.save(m, "evil", base: read) == .no("It moved since you read it"))
        #expect(h.store.text(m.id, home: h.url).missing != nil)
        #expect(try String(contentsOf: h.at(".zshrc"), encoding: .utf8) == "same")
    }

    @Test func lockedStaysLockedWhateverThePhoneSends() throws {
        let h = try Home()
        try h.write(".codex/memories/MEMORY.md", "made")
        try h.write(".claude/CLAUDE.md", "The deploy token is gh" + "p_abcdefghijklmnopqrstuvwxyz0123")
        try h.write(".gemini/GEMINI.md", "fine"); chmod(h.at(".gemini/GEMINI.md").path, 0o444)
        let all = h.list()
        #expect(all.count == 3 && all.allSatisfy { $0.locked != nil })
        for m in all { guard case .no = h.save(m, "changed") else { Issue.record("saved \(m.place)"); continue } }
        let t = try #require(all.first { $0.agents.contains("claude") })
        #expect(!t.summary.contains("ghp_"))
        #expect(h.store.text(t.id, home: h.url).text == "The deploy token is \(SecretMask.cover)")
        #expect(h.save(t, "x") == .no("It holds something that looks like a secret"))
        #expect(h.save(LinkMemory(id: "../../etc", agents: [], kind: .memory, title: "", summary: "", place: "", changedAt: 0, bytes: 0), "x", base: Data())
            == .no("It is not on this Mac's list any more"))
    }

    @Test func textOnlyAndNotTooLong() throws {
        let h = try Home()
        try h.write(".claude/CLAUDE.md", "x")
        let m = try #require(h.list().first)
        #expect(h.save(m, "a\u{0}b") == .no("It holds a character that is not text"))
        #expect(h.save(m, String(repeating: "a", count: AgentMemoryStore.limit + 1)) == .no("It is too long to send from here"))
        #expect(h.save(m, "česky\r\nřádek\t🙂") == .saved(place: "~/.claude/CLAUDE.md", top: ""))
    }

    @Test func backupsAreBounded() throws {
        let h = try Home()
        for i in 0..<70 { #expect(AgentMemoryStore.keep(Data("\(i)".utf8), id: "0123456789", name: "a.md", in: h.backups, now: Date(timeIntervalSince1970: Double(i)))) }
        let all = try FileManager.default.contentsOfDirectory(atPath: h.backups.path).sorted()
        #expect(all.count == 60)
        #expect(try String(contentsOf: h.backups.appendingPathComponent(all[0]), encoding: .utf8) == "10")
    }

    /// The longest file there may be still fits the frame the Mac takes.
    @Test func theLongestSaveFitsAFrame() throws {
        let text = String(repeating: "\"\n", count: AgentMemoryStore.limit / 2)
        let body = LinkProtocol.encode(LinkAction.saveMemory(id: String(repeating: "a", count: 24), text: text, base: Data(count: 32)))
        let frame = LinkProtocol.encode(PhoneMessage.command(LinkCommand(id: UUID().uuidString, body: body, proof: Data(count: 72))))
        #expect(frame.count < 1024 * 1024 - 64)
        #expect(LinkAction.saveMemory(id: "", text: "", base: Data()).needsProof)
    }

    @Test func theLedgerNamesTheFileAndNotItsText() throws {
        let r = try #require(EventsIngest.row(["kind": "memory", "file": "~/.claude/CLAUDE.md", "top": "", "change": "edited", "via": "phone"], id: "event:phone-1"))
        #expect(r.display == "Memory changed from the iPhone: ~/.claude/CLAUDE.md")
        #expect(PhoneLog.event(r, rules: [:])?.kind == .memory)
    }
}

@Suite struct SecretMaskTests {
    /// Made up, and in two pieces so that nothing scanning this file takes them for real.
    private static let cut = ""
    static let keys: [String] = ["AKIA\(cut)ABCDEFGHIJKLMNOP", "sk-\(cut)ant-api03-abcdefghijk1234567", "password = hunter22", "API_KEY=\"abc123def456\"",
                      "https://me:s3cretpw@host/x", "Authorization: Bearer abcdef0123456789abcdef", "token: `a1b2c3d4e5`",
                      "https://hooks.slack\(cut).com/services/T0AAAA/B0BBBB/abcDEF123", "heslo: Kocka123",
                      "-----BEGIN\(cut) RSA PRIVATE KEY-----\nMII\n-----END RSA PRIVATE KEY-----", "dGhpc0lz\(cut)QVZlcnlTZWNyZXRUb2tlbjEyMzQ1Njc4OTA"]

    @Test(arguments: keys)
    func hides(_ s: String) { #expect(SecretMask.holds("before \(s) after"), "\(s)") }

    @Test(arguments: ["token: see the docs", "Password: ask Michal", "secret=$MY_SECRET", "API_KEY=<your key>", "tokens are counted",
                      "password: op://vault/item1/password", "commit 6d92999aabbccddeeff00112233445566778899a",
                      "Sources/AgentBar/IslandController+Conductor/SomethingLonger", "https://github.com/a/b", "Bearer tokens expire",
                      "token=process.env.GITHUB_TOKEN1", "sk-something-with-words-only", "secrets: `.env`, `~/.ssh`"])
    func leaves(_ s: String) { #expect(SecretMask.mask(s) == s) }

    /// This repository's own instructions are ordinary prose about tokens and secrets.
    @Test func ordinaryInstructionsStayEditable() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for f in ["CLAUDE.md", "SECURITY.md", "README.md", "CONTRIBUTING.md", "docs/protocol.md", "docs/testing.md"] {
            let s = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
            let a = s.components(separatedBy: "\n"), b = SecretMask.mask(s).components(separatedBy: "\n")
            #expect(a == b, "\(f): \(zip(a, b).filter { $0 != $1 }.map(\.0))")
        }
    }
}
