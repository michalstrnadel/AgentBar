import Foundation
import Testing
@testable import AgentBar

/// The real thing for `Scripts/computer-test.sh`: the app's own computers and the door
/// for `agentbar computer`, with a real engine and no window. Off in an ordinary run,
/// and only in a state folder of its own.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["AGENTBAR_COMPUTER_TEST"] == "1" && AgentBarHome.isSandbox))
struct ComputerLiveTests {
    /// A phone on a fast road: sees every picture at once.
    private final class Phone: ComputerViewer {
        var times: [Double] = [], bytes = 0, size = 0
        func send(_ m: MacMessage) {
            guard case .frame(let f) = m else { return }
            size += f.chunk.count
            guard f.last else { return }
            times.append(Date().timeIntervalSince1970); bytes = size; size = 0
            DispatchQueue.main.async { ComputerLooks.shared.seen(f.computer, f.seq, by: self) }
        }
    }

    @Test @MainActor func holdTheDoor() async throws {
        let env = ProcessInfo.processInfo.environment, c = Computers.shared, d = ComputerDoor.shared
        let state = AgentBarHome.url("state.d", isDirectory: true)
        let sessions: () -> [Session] = {
            ((try? FileManager.default.contentsOfDirectory(at: state, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }.compactMap { Session(fileURL: $0) }
        }
        AgentActions.currentSessions = sessions
        AgentPortsCache.shared.sessions = sessions
        AgentPortsCache.shared.start()
        c.allowed = { true }
        c.chosen = { env["AGENTBAR_COMPUTER_ENGINE"] }
        c.recipe = { ComputerRecipe(folder: URL(fileURLWithPath: env["AGENTBAR_COMPUTER_RECIPE"]!)) }
        d.agents = { true }
        c.start()
        d.start()
        let phone = Phone(), done = AgentBarHome.url("test-done"), look = AgentBarHome.url("test-look"), looked = AgentBarHome.url("test-looked")
        let touch = AgentBarHome.url("test-touch"), trail = AgentBarHome.url("test-trail")
        let end = Date().addingTimeInterval(1800)
        while Date() < end, !FileManager.default.fileExists(atPath: done.path) {
            try await Task.sleep(for: .milliseconds(100))
            // The person's finger, and then what a phone would be shown of it all.
            if let id = try? String(contentsOf: touch, encoding: .utf8) {
                try? FileManager.default.removeItem(at: touch)
                c.byPerson(id, .tap(x: 1100, y: 600, double: false)) { _ in }
            }
            if let id = try? String(contentsOf: trail, encoding: .utf8) {
                try? FileManager.default.removeItem(at: trail)
                let t = c.one(id)?.trail
                let line = (t?.steps ?? []).map { "\($0.yours ? "you" : "agent"): \($0.what)\($0.picture == nil ? "" : " [picture]")" }.joined(separator: "; ")
                    + " | largest \((t?.pictures.values.map(\.count).max() ?? 0) / 1000) kB"
                try? Data(line.utf8).write(to: AgentBarHome.url("test-trailed"), options: .atomic)
                try? t?.pictures.max { $0.key < $1.key }?.value.write(to: AgentBarHome.url("test-trail.jpg"))
            }
            if let id = try? String(contentsOf: look, encoding: .utf8) {
                ComputerLooks.shared.want(id.isEmpty ? nil : id, by: phone)
                try? FileManager.default.removeItem(at: look)
                if id.isEmpty {
                    let gaps = zip(phone.times, phone.times.dropFirst()).map { $1 - $0 }.sorted()
                    let line = gaps.isEmpty ? "\(phone.times.count) pictures" : String(format: "%d pictures in %.1f s, one every %.0f ms (median), the last %d kB",
                        phone.times.count, phone.times.last! - phone.times[0], gaps[gaps.count / 2] * 1000, phone.bytes / 1000)
                    try? Data(line.utf8).write(to: looked, options: .atomic)
                    phone.times = []
                }
            }
        }
        c.closeAll("the test ended")
        for _ in 0..<300 where !c.all.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(c.all.isEmpty)
    }
}
