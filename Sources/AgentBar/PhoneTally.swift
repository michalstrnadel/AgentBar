import Foundation

/// What went to and from the phones since AgentBar started: sums, in memory, for the one
/// line in Diagnostics. Read from any thread.
enum PhoneTally {
    struct Sum: Equatable { var connected = 0, connections = 0, sent = 0, received = 0, messages = 0 }
    private static let lock = NSLock()
    private static var sum = Sum()
    private static func change(_ f: (inout Sum) -> Void) { lock.lock(); f(&sum); lock.unlock() }

    static var now: Sum { lock.lock(); defer { lock.unlock() }; return sum }
    static func count(sent: Int = 0, received: Int = 0) { change { $0.sent += sent; $0.received += received; $0.messages += 1 } }
    static func connected(_ n: Int, new: Bool = false) { change { $0.connected = n; if new { $0.connections += 1 } } }

    /// No name, no address: how much, and whether anybody is there.
    static func check(enabled: Bool = PhoneHub.Prefs.enabled, _ s: Sum = now) -> Diagnostics.Check {
        let title = "The iPhone app"
        guard enabled else { return .init(id: "phone.line", title: title, status: .skipped, detail: "Switched off.") }
        func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
        let here = s.connected == 0 ? "No iPhone is connected" : s.connected == 1 ? "1 iPhone is connected" : "\(s.connected) iPhones are connected"
        let moved = s.messages == 0 ? "" : " Since AgentBar started: \(size(s.sent)) sent, \(size(s.received)) received, \(s.connections) connection\(s.connections == 1 ? "" : "s")."
        return .init(id: "phone.line", title: title, status: .ok, detail: here + "." + moved)
    }
}
