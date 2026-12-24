import CryptoKit
import Foundation

/// One push as Apple takes it: where to, what kind, and a payload in which nothing says
/// what happened (`LinkPushSeal`). Pure; `PushRoute` sends it.
struct ApplePush: Equatable {
    /// `background` wakes the app to take a banner back.
    enum Kind: String { case alert, background, liveactivity, widgets }

    static let bundle = "com.michalstrnadel.agentbar.phone"

    var kind: Kind
    var token: String
    var environment: String
    var payload: Data
    var priority = 10
    var expires: Date
    var collapse: String?

    var topic: String {
        switch kind {
        case .alert, .background: return Self.bundle
        case .liveactivity, .widgets: return Self.bundle + ".push-type." + kind.rawValue
        }
    }

    // MARK: - Payloads

    /// What may be done from the banner itself.
    enum Category: String {
        /// Deny from here; Allow once the app has shown it whole.
        case ask
        /// Deny from here; Allow only on the Mac.
        case askFar = "ask-far"
        /// To read, or to answer in the app.
        case news
    }

    static func alert(_ note: LinkPushNote, category: Category, thread: String, key: Data) -> Data? {
        guard let sealed = LinkPushSeal.seal(note, key: key) else { return nil }
        // Through a Focus only what waits for an answer. A tripwire has stopped things by itself.
        let urgent = note.kind == .waits
        var aps: [String: Any] = [
            "alert": ["title": "AgentBar", "body": LinkPushSeal.cover], "mutable-content": 1, "badge": note.waiting,
            "category": category.rawValue, "thread-id": hashed(thread, key: key),
            "interruption-level": urgent ? "time-sensitive" : "active",
        ]
        if urgent || note.kind == .alarm || note.kind == .failed { aps["sound"] = "default" }
        return json(["aps": aps, LinkPushSeal.field: sealed])
    }

    /// Says nothing out loud; `note.gone` names what to take back.
    static func quiet(_ note: LinkPushNote, key: Data) -> Data? {
        LinkPushSeal.seal(note, key: key).flatMap { json(["aps": ["content-available": 1], LinkPushSeal.field: $0]) }
    }

    enum ActivityEvent: String { case start, update, end }

    /// iOS reads the state itself, so it cannot be sealed: it holds counts and times.
    static func activity(_ event: ActivityEvent, _ state: FleetState, now: Date, stale: Date) -> Data? {
        guard let content = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) else { return nil }
        var aps: [String: Any] = ["timestamp": Int(now.timeIntervalSince1970), "event": event.rawValue, "content-state": content]
        switch event {
        case .start:
            aps["attributes-type"] = "FleetAttributes"
            aps["attributes"] = [String: Any]()
            aps["alert"] = ["title": "AgentBar", "body": LinkPushSeal.cover]
            aps["input-push-token"] = 1
            fallthrough
        case .update:
            aps["stale-date"] = Int(stale.timeIntervalSince1970)
            aps["relevance-score"] = state.waiting > 0 ? 100 : 50
        case .end: aps["dismissal-date"] = Int(now.timeIntervalSince1970) + 300
        }
        return json(["aps": aps])
    }

    static let widgetsChanged = json(["aps": ["content-changed": true]]) ?? Data()

    /// The same for the same thing, and a stranger to Apple: keyed with the phone's own key.
    static func hashed(_ s: String, key: Data) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: key)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func json(_ o: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) }
}

/// Exactly `FleetAttributes.ContentState` in the iPhone app, field for field.
/// ActivityKit decodes it with a plain `JSONDecoder`, for which a date is seconds since
/// 2001: so it is encoded with a plain `JSONEncoder` and never with Unix time, unlike the
/// dates beside it in `aps`.
struct FleetState: Codable, Equatable {
    var working: Int
    var waiting: Int
    var paused: Bool
    var waitingSince: Date?
    var awakeUntil: Date?
    /// The mascots on the lock screen: ids of agents, who waits first. Four have room.
    var crew: [String]?
    var asOf: Date

    var busy: Bool { working + waiting > 0 }
    /// Whether a person would see no difference but the clock.
    func reads(like o: FleetState) -> Bool { var a = self; a.asOf = o.asOf; return a == o }

    static func make(sessions: [Session], requests: [ApprovalRequest], paused: Bool, awakeUntil: Date?, now: Date) -> FleetState {
        let live = sessions.filter(\.started), waiting = live.filter(\.state.waitsOnHuman).count
        return FleetState(working: live.filter(\.state.isWorking).count, waiting: waiting, paused: paused,
                          waitingSince: waiting > 0 ? requests.map(\.ts).min().map { Date(timeIntervalSince1970: $0) } : nil,
                          awakeUntil: awakeUntil,
                          crew: Array((live.filter(\.state.waitsOnHuman) + live.filter(\.state.isWorking)).map(\.agentID).prefix(4)), asOf: now)
    }
}
