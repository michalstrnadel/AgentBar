import Foundation
import Testing
@testable import AgentBar

/// The Session page's value, built from the engine's JSON and the ledger's rows.
@Suite struct SessionDetailTests {
    private func row(_ json: String) -> DecisionLedger.Record { DecisionLedger.Record(jsonLine: json)! }

    private let subject = SessionDetail.Subject(id: "s1", agent: "claude", project: "agentbar", cwd: "/p",
                                                startedAt: 1_000, costUsd: 1.5, isLive: true)

    private var engine: [String: Any] {
        [
            "protected": true, "top": "/p",
            "points": [
                ["id": "bbbb", "ts": 1_300_000, "reason": "pre-shell", "session": "s1", "agent": "claude",
                 "cmd": "rm -rf build", "files": 1, "added": 0, "removed": 4],
                ["id": "aaaa", "ts": 1_100_000, "reason": "turn", "session": "s2", "agent": "codex"],
            ],
            "turn": ["sinceTs": 1_200_000,
                     "files": [["path": "src/a.swift", "status": "M", "added": 10, "removed": 2],
                               ["path": "img.png", "status": "A", "added": 0, "removed": 0, "binary": true]],
                     "total": ["files": 5, "added": 30, "removed": 4]],
            "overall": ["sinceTs": 1_000_000, "files": [], "total": ["files": 9, "added": 80, "removed": 12]],
            "tape": [
                ["ts": 1_150_000, "session": "s1", "cmd": "ls", "external": []],
                ["ts": 1_250_000, "session": "s1", "cmd": "git push origin main",
                 "external": ["Pushed to a remote: revert or force-push there by hand."]],
                ["ts": 1_290_000, "session": "s1", "cmd": "rm -rf build", "risky": true, "protected": false,
                 "why": "budget", "external": []],
                ["ts": 1_295_000, "session": "s1", "cmd": "sed -i s/a/b/ f", "risky": true, "protected": true,
                 "external": []],
            ],
        ]
    }

    @Test func changesComeFileByFileWithTotalsThatCountEveryFile() {
        let d = SessionDetail.make(subject: subject, engine: engine, ledger: [])
        #expect(d.isProtected)
        #expect(d.turn?.files.map(\.path) == ["src/a.swift", "img.png"])
        #expect(d.turn?.files.last?.binary == true)
        #expect(d.turn?.total == 5)
        #expect(d.turn?.hidden == 3)
        #expect(d.turn.map(SessionDetail.stat) == "+30 −4 · 5 files")
        #expect(d.overall?.total == 9)
        #expect(d.turn?.since == Date(timeIntervalSince1970: 1_200))
    }

    @Test func pointsAreTheProjectsAndOwnPointsAreThisSessions() {
        let d = SessionDetail.make(subject: subject, engine: engine, ledger: [])
        #expect(d.points.count == 2)
        #expect(d.ownPoints.map(\.id) == ["bbbb"])
    }

    @Test func commandsAreNewestFirstAndTheFarReachingOnesAreFlagged() {
        let d = SessionDetail.make(subject: subject, engine: engine, ledger: [])
        #expect(d.commands.map(\.text) == ["sed -i s/a/b/ f", "rm -rf build", "git push origin main", "ls"])
        // A push no rewind undoes, and a risky command that ran without a point.
        #expect(d.flaggedCommands.map(\.text) == ["rm -rf build", "git push origin main"])
        #expect(d.commands[1].why == "budget")
    }

    @Test func theCommandListIsCapped() {
        let d = SessionDetail.make(subject: subject, engine: engine, ledger: [], commandLimit: 2)
        #expect(d.commands.map(\.text) == ["sed -i s/a/b/ f", "rm -rf build"])
    }

    @Test func approvalsAreThisSessionsAndRulesAreCountedApart() {
        let ledger = [
            row(#"{"ts":1100,"sessionId":"s1","shape":"bash:npm","decision":"allow","via":"app"}"#),
            row(#"{"ts":1200,"sessionId":"s1","shape":"bash:rm","decision":"deny","via":"rule","rule":"no-rm"}"#),
            row(#"{"ts":1250,"sessionId":"s1","shape":"bash:git","decision":"watch","via":"rule","would":"allow"}"#),
            row(#"{"ts":1300,"sessionId":"other","shape":"bash:ls","decision":"allow","via":"app"}"#),
        ]
        let d = SessionDetail.make(subject: subject, engine: nil, ledger: ledger)
        #expect(d.approvals.count == 3)
        #expect(d.approvals.first?.ts == 1250)
        #expect(d.byRules == 1)
        #expect(d.byYou == 1)
    }

    @Test func tripsNamingItRewindsOfItsProjectAndStopsWhileItWasOpen() {
        let ledger = [
            row(#"{"ts":1200,"shape":"trip","decision":"trip","event":"trip","detail":"{\"session\":\"s1\",\"wire\":\"loop\",\"count\":8,\"what\":\"npm test\"}"}"#),
            row(#"{"ts":1210,"shape":"trip","decision":"trip","event":"trip","detail":"{\"session\":\"s9\",\"wire\":\"canary\"}"}"#),
            row(#"{"ts":1220,"shape":"stop","decision":"stop","event":"stop","via":"app"}"#),
            row(#"{"ts":900,"shape":"stop","decision":"stop","event":"stop","via":"app"}"#),
            row(#"{"ts":1230,"shape":"rewind","decision":"rewind","event":"rewind","cwd":"/p","display":"Rewound to aaaa · 2 files","detail":"{\"top\":\"/p\"}"}"#),
            row(#"{"ts":1240,"shape":"rewind","decision":"rewind","event":"rewind","cwd":"/q","detail":"{\"top\":\"/q\"}"}"#),
        ]
        let d = SessionDetail.make(subject: subject, engine: engine, ledger: ledger)
        #expect(d.events.map(\.kind) == ["rewind", "stop", "trip"])
        #expect(d.events.last?.text == "Loop: the same command ran 8 times in a row — npm test")
        #expect(d.events.first?.text == "Rewound to aaaa · 2 files")
    }

    @Test func outsideGitThePageSaysSo() {
        let d = SessionDetail.make(subject: subject, engine: ["protected": false, "reason": "not-git", "tape": []],
                                   ledger: [])
        #expect(!d.isProtected)
        #expect(d.turn == nil)
        #expect(d.lines.contains("Not a git project here, so no rewind points or tape."))
    }

    @Test func noAnswerFromTheEngineIsNotCalledNotGit() {
        #expect(SessionDetail.make(subject: subject, engine: nil, ledger: []).engineMissing)
        let cloud = SessionDetail.Subject(id: "c", agent: "devin")
        #expect(!SessionDetail.make(subject: cloud, engine: nil, ledger: []).engineMissing)
    }

    @Test func aHistoryLineBecomesASubject() throws {
        let r = try #require(HistoryStore.Record(jsonLine:
            #"{"agent":"codex","sessionId":"x","project":"p","cwd":"/p","startedAt":10,"endedAt":20,"state":"done","costUsd":0.25}"#))
        let s = SessionDetail.Subject(r)
        #expect(s.id == "x" && s.endedAt == 20 && s.costUsd == 0.25 && !s.isLive)
    }

    @Test func tripSentences() {
        #expect(SessionDetail.tripSentence(["wire": "canary", "what": "~/.aws/credentials"])
                == "Canary: a decoy secret showed up in a tool's output (~/.aws/credentials)")
        #expect(SessionDetail.tripSentence(["wire": "policy:protect", "what": ".env"]) == "Policy: a write to .env was refused")
        #expect(SessionDetail.tripSentence([:]) == "Tripped")
    }
}
