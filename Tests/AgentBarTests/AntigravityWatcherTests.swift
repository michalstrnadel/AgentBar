import Foundation
import Testing
@testable import AgentBar

/// Background commands and subagents in Antigravity's append-only transcript keep
/// the session working across intermediate model replies until completion arrives.
@Suite struct AntigravityWatcherTests {
    @Test func runningBackgroundTaskStaysActiveAcrossYieldReply() {
        let entries: [[String: Any]] = [
            [
                "source": "MODEL",
                "type": "GENERIC",
                "status": "RUNNING",
                "content": "Created At: 2026-12-19T00:21:10+08:00\nTool is running as a background task with task id: conv-1/task-60\nTask Description: xcodebuild test",
            ],
            [
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "content": "Tests are running in the background.",
            ],
        ]
        #expect(AntigravityWatcher.activeBackgroundTasks(in: entries) == ["conv-1/task-60"])
        #expect(AntigravityWatcher.isFinalResponse(entries.last))
    }

    @Test func stillRunningNotificationDoesNotClearActiveTask() {
        let entries: [[String: Any]] = [
            [
                "source": "MODEL",
                "type": "GENERIC",
                "status": "RUNNING",
                "content": "Tool is running as a background task with task id: conv-1/task-60",
            ],
            [
                "source": "SYSTEM",
                "type": "SYSTEM_MESSAGE",
                "status": "DONE",
                "content": "sender=conv-1/task-60 Task id \"conv-1/task-60\" is still running after 60s.",
            ],
        ]
        #expect(AntigravityWatcher.activeBackgroundTasks(in: entries) == ["conv-1/task-60"])
    }

    @Test func finishedSystemMessageClearsActiveTask() {
        let entries: [[String: Any]] = [
            [
                "source": "MODEL",
                "type": "GENERIC",
                "status": "RUNNING",
                "content": "Tool is running as a background task with task id: conv-1/task-60",
            ],
            [
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "content": "Waiting for tests...",
            ],
            [
                "source": "SYSTEM",
                "type": "SYSTEM_MESSAGE",
                "status": "DONE",
                "content": "[Message] sender=conv-1/task-60 content=Task id \"conv-1/task-60\" finished with result:\nCommand exited with code 0.",
            ],
            [
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "content": "All tests passed.",
            ],
        ]
        #expect(AntigravityWatcher.activeBackgroundTasks(in: entries).isEmpty)
        #expect(AntigravityWatcher.isFinalResponse(entries.last))
    }

    @Test func multipleTasksStayActiveUntilAllComplete() {
        let entries: [[String: Any]] = [
            [
                "source": "MODEL",
                "type": "GENERIC",
                "status": "RUNNING",
                "content": "Tool is running as a background task with task id: conv-1/task-1",
            ],
            [
                "source": "MODEL",
                "type": "GENERIC",
                "status": "RUNNING",
                "content": "Tool is running as a background task with task id: conv-1/task-2",
            ],
            [
                "source": "SYSTEM",
                "type": "SYSTEM_MESSAGE",
                "status": "DONE",
                "content": "Task id \"conv-1/task-1\" finished with result: ok",
            ],
        ]
        #expect(AntigravityWatcher.activeBackgroundTasks(in: entries) == ["conv-1/task-2"])

        let afterKill = entries + [[
            "source": "MODEL",
            "type": "GENERIC",
            "status": "DONE",
            "content": "Killed background task conv-1/task-2.",
        ]]
        #expect(AntigravityWatcher.activeBackgroundTasks(in: afterKill).isEmpty)
    }

    @Test func timerPastDueLeavesEvenWithFractionalTimestamp() {
        let started = "2026-12-19T10:00:00.123Z"
        let entries: [[String: Any]] = [[
            "source": "MODEL",
            "type": "GENERIC",
            "status": "RUNNING",
            "created_at": started,
            "content": "Tool is running as a background task with task id: conv-1/timer-1\nTask Description: Timer: 1m, Prompt: check the build",
        ]]
        let base = ISO8601DateFormatter().date(from: "2026-12-19T10:00:00Z")!
        #expect(AntigravityWatcher.activeBackgroundTasks(in: entries, now: base.addingTimeInterval(90)) == ["conv-1/timer-1"])
        #expect(AntigravityWatcher.activeBackgroundTasks(in: entries, now: base.addingTimeInterval(125)).isEmpty)
    }

    @Test func recentEntriesSurvivesMidUTF8TailSplit() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentbar-antigravity-utf8-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("transcript_full.jsonl")
        let tailLine = #"{"source":"MODEL","type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: conv-utf8/task-9"}"# + "\n"
        let tailBytes = Data(tailLine.utf8).count
        // Place a 3-byte UTF-8 character across the exact (size - 131_072) boundary.
        let prefix = #"{"source":"USER_EXPLICIT","content":""#
        let suffix = "\"}\n"
        let repeatedChinese = String(repeating: "中", count: 50_000) // 150,000 bytes
        var raw = Data((prefix + repeatedChinese + suffix).utf8)
        // Adjust padding so (totalSize - 131_072) lands inside a 3-byte Chinese character.
        let targetCut = raw.count + tailBytes - 131_072
        if targetCut > 0, targetCut < raw.count, (raw[targetCut] & 0xC0) != 0x80 {
            raw.insert(UInt8(ascii: "a"), at: prefix.utf8.count)
        }
        raw.append(Data(tailLine.utf8))
        try raw.write(to: file)

        let entries = AntigravityWatcher.recentEntries(file)
        #expect(AntigravityWatcher.activeBackgroundTasks(in: entries) == ["conv-utf8/task-9"])
    }
}
