import CryptoKit
import Foundation
import Testing
@testable import AgentBar

/// New tasks from the iPhone, and the hub around them. No terminal opens here: the hand
/// that would open one is a closure.
@Suite struct PhoneStartTests {
    private let dir: URL
    private let anywhere: (String) -> String? = { "/opt/agents/" + $0 }

    init() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agentbar-start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func session(_ id: String, folder: String, entry: String = "cli") throws -> Session {
        let cwd = dir.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(id + ".json")
        try JSONSerialization.data(withJSONObject: ["agent": "claude", "sessionId": id, "state": "done", "started": true, "ts": 1, "pid": 1,
                                                    "project": folder, "cwd": cwd.path, "entrypoint": entry]).write(to: url)
        return try #require(Session(fileURL: url))
    }

    @Test func everyLocalSessionsFolderIsOfferedByAnIdOnly() throws {
        let all = try (0 ..< 15).map { try session("s\($0)", folder: "repo\($0)") } + [session("c", folder: "cloudy", entry: "cloud")]
        let folders = PhoneStart.folders(sessions: all, history: [])
        #expect(folders.map(\.name) == (0 ..< 15).map { "repo\($0)" })
        var snap = LinkSnapshot()
        snap.sessions = all.map { PhoneSnapshot.session($0, promptBlock: nil) }
        PhoneSnapshot.offer(.init(folders: folders, agents: [Agent.byID("claude")]), sessions: all, into: &snap)
        #expect(snap.sessions.prefix(15).allSatisfy { s in snap.projects.contains { $0.id == s.projectID } })
        #expect(snap.sessions.last?.projectID == nil)
        #expect(!String(decoding: LinkProtocol.encode(snap.projects), as: UTF8.self).contains(dir.path))
    }

    @Test func aTaskIsPlannedFromTheIdItself() throws {
        let s = try session("s", folder: "it's here"), id = PhoneStart.id(s.cwd)
        let p = try PhoneStart.plan(agent: "claude", project: id, text: "--dangerous", sessions: [s], using: anywhere).get()
        #expect(p.argv == ["/opt/agents/claude", " --dangerous"] && p.cwd == s.cwd && p.said == "Claude started in it's here")
        let given = try PhoneStart.plan(agent: "copilot", project: id, text: "do it", sessions: [s], using: anywhere).get()
        #expect(given.argv == ["/opt/agents/copilot", "--interactive=do it"] && given.said.contains("started"))
        for (agent, project) in [("claude", s.cwd), ("claude", "nope"), ("nobody", id), ("antigravity", id)] {
            #expect(throws: PhoneStart.Refusal.self) { try PhoneStart.plan(agent: agent, project: project, text: "", sessions: [s], using: anywhere).get() }
        }
        try FileManager.default.removeItem(atPath: s.cwd)
        #expect(throws: PhoneStart.Refusal.self) { try PhoneStart.plan(agent: "claude", project: id, text: "", sessions: [s], using: anywhere).get() }
    }

    @Test func theTextIsATaskAndNotACommand() {
        #expect(PhoneStart.clean("  ") == "" && PhoneStart.clean("a\tb") == "a    b")
        for bad in ["!ls", "/clear", "a\u{1b}[2J"] { #expect(PhoneStart.clean(bad) == nil) }
    }

    /// Longer than a starting shell's line buffer, it goes through a file that leaves nothing behind.
    @Test func aLongTaskReachesTheShellWhole() throws {
        #expect(Launcher.typed("ls")?.line == "ls")
        let text = String(repeating: "it's ", count: 400) + "$HOME"
        let typed = try #require(Launcher.typed("printf %s " + Launcher.quote(text))), file = try #require(typed.file)
        #expect(typed.line.utf8.count < 900)
        #expect((try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int) == 0o600)
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", typed.line]
        p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(String(decoding: out, as: UTF8.self) == text)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test func aTerminalThatTakesNoCommandIsKnown() {
        #expect(TerminalApp.known.filter { !Launcher.takesCommand($0) }.map(\.name) == ["Warp"])
    }

    @Test @MainActor func startingSaysWhereAndOneAtATime() async throws {
        guard let agent = Launcher.launchableAgents().first else { return }   // a runner without any agent
        let s = try session("s", folder: "repo"), start = PhoneStart()
        var handed: [[String]] = [], said: [String] = []
        start.hand = { argv, _, _ in handed.append(argv); return .success(", in a new Fake window") }
        start.start(agent: agent.id, project: PhoneStart.id(s.cwd), text: "go", sessions: [s]) { _, t, _ in said.append(t) }
        start.start(agent: agent.id, project: PhoneStart.id(s.cwd), text: "go", sessions: [s]) { _, t, _ in said.append(t) }
        for _ in 0 ..< 100 where said.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(said.first == "One is still starting" && said.last?.hasSuffix("in repo, in a new Fake window") == true && handed.count == 1)
    }

    @Test func theLedgerSaysATaskWasStarted() throws {
        let r = try #require(EventsIngest.row(["kind": "prompt", "started": "claude", "session": "", "text": "Fix it", "via": "phone"], id: "event:x"))
        #expect(r.display == "Task started from the iPhone: Fix it")
        let plain = try #require(EventsIngest.row(["kind": "prompt", "session": "s", "text": "Fix it", "via": "phone"], id: "event:y"))
        #expect(plain.display == "Prompt from the iPhone: Fix it")
    }
}
