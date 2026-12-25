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
    /// `rings` opens the island and sounds, for a request that has no notification.
    static func activity(_ event: ActivityEvent, _ state: FleetState, rings: Bool = false, now: Date, stale: Date) -> Data? {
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
            if event == .update, rings { aps["alert"] = ["title": "AgentBar", "body": LinkPushSeal.cover, "sound": "default"] }
        // It has said "All finished" for a while by then.
        case .end: aps["dismissal-date"] = Int(now.timeIntervalSince1970) + 60
        }
        return json(["aps": aps])
    }

    static let widgetsChanged = json(["aps": ["content-changed": true]]) ?? Data()

    static func hashed(_ s: String, key: Data) -> String { LinkPushSeal.hashed(s, key: key) }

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
    /// The request that has waited longest: `LinkPushSeal.hashed`, so it differs for each phone.
    var ask: String?
    /// What it wants, a `LinkAsk.Kind`.
    var wants: String?
    var limit: Int?
    var limitBy: String?
    var asOf: Date

    var busy: Bool { working + waiting > 0 }
    /// Whether a person would see no difference but the clock.
    func reads(like o: FleetState) -> Bool { var a = self; a.asOf = o.asOf; return a == o }

    static func make(sessions: [Session], requests: [ApprovalRequest], paused: Bool, awakeUntil: Date?, now: Date) -> FleetState {
        let live = sessions.filter(\.started), waits = live.filter(\.state.waitsOnHuman)
        let first = waits.isEmpty ? nil : requests.min { $0.ts < $1.ts }
        // Whose request is named stands first.
        let crew = waits.filter { $0.id == first?.sessionId } + waits.filter { $0.id != first?.sessionId } + live.filter(\.state.isWorking)
        return FleetState(working: live.filter(\.state.isWorking).count, waiting: waits.count, paused: paused,
                          waitingSince: first.map { Date(timeIntervalSince1970: $0.ts) }, awakeUntil: awakeUntil,
                          crew: crew.map { plain($0.agentID) }.prefix(4).map { $0 }, wants: first.map { PhoneSnapshot.ask($0, project: "").kind.rawValue }, asOf: now)
    }

    /// An agent's id as it may be read on the way. A bridge can make up any it likes; one that
    /// is not a short plain word goes as nobody's.
    static func plain(_ id: String) -> String {
        id.count <= 24 && !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") } ? id : "other"
    }

    /// For one phone: which request, by a hash only that phone can match.
    func naming(_ id: String?, key: Data) -> FleetState {
        var s = self
        s.ask = waiting > 0 ? id.map { LinkPushSeal.hashed($0, key: key) } : nil
        return s
    }

    /// The fullest limit, once it is nearly used up. By "Provider|window", as `limitEvents` keeps them.
    func warning(_ limits: [String: Double]) -> FleetState {
        guard let w = limits.max(by: { $0.value < $1.value }), w.value >= 90 else { return self }
        var s = self
        s.limit = Int(min(100, w.value)); s.limitBy = Self.plain(String(w.key.prefix { $0 != "|" }).lowercased())
        return s
    }
}
