import Foundation

/// The moment a usage limit starts over, as its provider states it (`UsageCenter`), and
/// whether it really did. Never a guess: no stated time, no waiting for it.
struct TaskRefill: Codable, Equatable {
    var window: String
    var resetsAt: Double

    /// A window counts as used up from here.
    static let full = 99.5
    /// Someone who waits for a refill near the end of a window means that window.
    static let tight = 90.0
    /// Two readings of one window name its end a few seconds apart.
    static let same: Double = 30 * 60
    /// How long after its time a newer reading is waited for.
    static let patience: Double = 10 * 60

    enum State: Equatable {
        case waits
        /// Its time has passed, and no newer reading has said what came of it.
        case unproven
        case refilled
    }

    /// Windows of the whole account, or of the model the task asks for.
    private static func windows(_ r: UsageCenter.Reading, model: String?, now: Date) -> [UsageWindow] {
        r.windows.filter { w in
            !w.expired(now: now) && (!["Opus", "Sonnet"].contains(w.name) || model.map { w.name.lowercased().hasPrefix($0) } == true)
        }
    }

    private static func reading(_ agent: String, _ all: [UsageCenter.Reading]) -> UsageCenter.Reading? {
        UsageCenter.provider(forAgent: agent).flatMap { p in all.first { $0.provider == p } }
    }

    /// What "when the limit refills" means now: the last of the windows that are nearly
    /// used up, or else the one that starts over soonest.
    static func next(for agent: String, model: String?, _ readings: [UsageCenter.Reading], now: Date) -> TaskRefill? {
        guard let r = reading(agent, readings) else { return nil }
        let known = windows(r, model: model, now: now).filter { $0.resetsAt != nil }
        let w = known.filter { $0.usedPercent >= tight }.max { $0.resetsAt! < $1.resetsAt! }
            ?? known.min { ($0.duration ?? .infinity, $0.resetsAt!) < ($1.duration ?? .infinity, $1.resetsAt!) }
        return w.map { TaskRefill(window: $0.name, resetsAt: $0.resetsAt!.timeIntervalSince1970) }
    }

    /// Whether some window is used up now.
    static func isUsedUp(_ agent: String, model: String?, _ readings: [UsageCenter.Reading], now: Date) -> Bool {
        // An old figure with no end to it would hold everything for ever.
        reading(agent, readings).map { r in
            windows(r, model: model, now: now).contains { $0.usedPercent >= full && ($0.resetsAt != nil || !r.isStale(now: now)) }
        } ?? false
    }

    /// Looks again. The provider may move the end while it is still ahead, and what it says
    /// after that end decides.
    mutating func look(_ agent: String, _ readings: [UsageCenter.Reading], now: Date) -> State {
        let r = Self.reading(agent, readings), w = r?.windows.first { $0.name == window }
        let end = w?.resetsAt?.timeIntervalSince1970
        if let end, end > resetsAt + Self.same { return .refilled }   // the next window has begun
        if let end, end > now.timeIntervalSince1970 { resetsAt = end }
        guard now.timeIntervalSince1970 >= resetsAt else { return .waits }
        // Read after that end, and nothing of the old window left in it.
        if let at = r?.asOf?.timeIntervalSince1970, at > resetsAt, end == nil || w!.usedPercent < Self.tight { return .refilled }
        return .unproven
    }
}
