import Foundation

/// What happened since the person last looked, in at most three sentences: what is done,
/// what went wrong, what waits for them. The Mac puts the facts together from what it has
/// (`SinceFacts`, over the same `AwayReport` as **While You Were Away…**), and both say them
/// with the words below. No model is asked and nothing leaves the Mac but to the phone.
struct LinkSince: Codable, Equatable {
    enum Part: String, Codable, CaseIterable { case done, wrong, waits }

    /// One agent's work in that time.
    struct Item: Codable, Equatable, Hashable, Identifiable {
        /// The session.
        var id: String
        var part: Part
        /// What it was about, short; empty when nobody knows.
        var task: String
        var agent: String
        var agentName: String
        var project: String
        var at: Double
        /// The rest of a sentence about it: "all 48 tests passed", "stopped with an error".
        var fact: String?
        var files: Int?
        /// Where its conversation can be read once the session is gone.
        var old: LinkOldHit?

        /// How it is named in a sentence.
        var name: String { !task.isEmpty ? "“\(task)”" : project.isEmpty ? agentName : "\(agentName) in \(project)" }
    }

    var since: Double
    var until: Double
    var items: [Item] = []
    /// How many in all; `items` may be fewer.
    var done = 0
    var wrong = 0
    var waits = 0
    /// Files changed by those that are done.
    var files = 0

    /// Shorter than this nobody was away.
    static let gap: TimeInterval = 10 * 60
    /// Named up to here, counted from there on.
    static let named = 2
    /// Two names longer than this together make a sentence nobody reads at a glance.
    static let nameable = 60

    var isEmpty: Bool { done + wrong + waits == 0 }
    func of(_ p: Part) -> [Item] { items.filter { $0.part == p } }
    func count(_ p: Part) -> Int { switch p { case .done: return done; case .wrong: return wrong; case .waits: return waits } }

    struct Sentence: Equatable, Identifiable {
        var part: Part
        var text: String
        var id: Part { part }
    }

    /// `names: false` for a picture that leaves the Mac.
    func sentences(names: Bool = true) -> [Sentence] {
        Part.allCases.compactMap { p in
            let n = count(p), all = of(p)
            guard n > 0 else { return nil }
            let text: String
            if names, n <= Self.named, all.count == n, n == 1 || all[0].name.count + all[1].name.count <= Self.nameable {
                text = n == 1 ? Self.one(all[0]) : "\(all[0].name) and \(all[1].name) \(Self.both(p, all))."
            } else { text = many(p, n) }
            return Sentence(part: p, text: text)
        }
    }

    private static func one(_ i: Item) -> String {
        switch i.part {
        case .done: return "\(i.name) is done\(i.fact.map { ", " + $0 } ?? "")."
        case .wrong: return "\(i.name) \(i.fact ?? "went wrong")."
        case .waits: return "\(i.name) \(i.fact ?? "waits for you")."
        }
    }
    private static func both(_ p: Part, _ i: [Item]) -> String {
        switch p {
        case .done: return "are done"
        case .wrong: return i[0].fact != nil && i[0].fact == i[1].fact ? "both \(i[0].fact!)" : "went wrong"
        case .waits: return "wait for you"
        }
    }
    private func many(_ p: Part, _ n: Int) -> String {
        switch p {
        case .done: return "\(Self.number(n)) \(n == 1 ? "task is" : "tasks are") done\(files > 0 ? ", \(Self.number(files)) \(files == 1 ? "file" : "files") changed" : "")."
        case .wrong: return "\(n) \(n == 1 ? "task" : "tasks") went wrong."
        case .waits: return "\(n) \(n == 1 ? "agent waits" : "agents wait") for you."
        }
    }

    private static func number(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "en_US"))) }

    /// As it stands now: an agent that got its answer waits no longer, and one that got out of
    /// its circle, or was started again after it failed, is no longer trouble.
    /// Who failed and is gone from the list stays: nobody took care of it.
    func now(_ sessions: [LinkSession]) -> LinkSince {
        let live = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var s = self
        s.items.removeAll { i in
            switch i.part {
            case .done: return false
            case .waits: return live[i.id]?.waits != true
            case .wrong: return live[i.id].map { $0.works && $0.stuck == nil } ?? false
            }
        }
        // Those that were not listed are only known by their number.
        s.wrong -= of(.wrong).count - s.of(.wrong).count
        s.waits -= of(.waits).count - s.of(.waits).count
        return s
    }

    func without(_ parts: Set<Part>) -> LinkSince {
        var s = self
        s.items.removeAll { parts.contains($0.part) }
        if parts.contains(.done) { s.done = 0; s.files = 0 }
        if parts.contains(.wrong) { s.wrong = 0 }
        if parts.contains(.waits) { s.waits = 0 }
        return s
    }
}
