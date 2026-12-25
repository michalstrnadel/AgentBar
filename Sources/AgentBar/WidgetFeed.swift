import Foundation

/// What the desktop and Notification Center widgets show, handed from the app to the
/// widget extension in one small file: `~/.agentbar/widget/widget.json`.
///
/// The extension is sandboxed and may read that one folder and nothing else under
/// `~/.agentbar` (`Scripts/widgets/AgentBarWidgets.entitlements`) — not `state.d`,
/// not the ledger, not the requests. So the app works everything out here and the
/// widget only draws it: no session files, no price table, no pace maths on the
/// other side of the sandbox.
///
/// This file is compiled into **both** binaries (`Sources/AgentBarWidgets` links to
/// it), so it may use Foundation and nothing else from the app.
///
/// A widget is a surface the person adds themselves, like the menu bar item, and it
/// answers nothing: the feed carries no request, no command and no way to reach one.
/// A tap opens an `agentbar://` link that only shows things (`URLCommands`).
struct WidgetFeed: Codable, Equatable {
    static let version = 1

    var v = WidgetFeed.version
    /// When the app last wrote it. The app rewrites it every few minutes even when
    /// nothing changed, so an old one means the app is not running.
    var ts: Date
    var agents = Agents()
    var providers: [Provider] = []
    /// Today's spend at API prices, every provider; nil until the cost ledger has
    /// read the logs once, and when nothing used today has a known price.
    var spendToday: Double?
    /// Some of today's tokens have no known price and are not in `spendToday`.
    var unpricedToday = false
    /// Today's tokens, when there is no dollar to show for them.
    var tokensToday: Int?

    /// "$12.40 today", "over $12.40 today" or "3.4M tokens today".
    var todayWords: String? {
        if let spendToday { return (unpricedToday ? "over " : "") + Self.dollars(spendToday) + " today" }
        guard let n = tokensToday else { return nil }
        return n.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) + " tokens today"
    }

    static func dollars(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.maximumFractionDigits = v >= 100 ? 0 : 2
        return f.string(from: NSNumber(value: v)) ?? String(format: "$%.2f", v)
    }

    struct Agents: Codable, Equatable {
        var waiting = 0
        var working = 0
        var total = 0
        /// The ones waiting on the person, most urgent first; at most `rowLimit`.
        var waitingRows: [Row] = []
        /// The ones working, most recently moved first; at most `rowLimit`.
        var workingRows: [Row] = []
    }

    struct Row: Codable, Equatable {
        /// The session's file name in `state.d`, for `agentbar://focus?session=`.
        var id: String
        var agent: String
        var project: String
        /// "needs approval", "asks a question", or what it is doing.
        var what: String
    }

    struct Provider: Codable, Equatable {
        var name: String
        var windows: [Window]
        /// The numbers are older than the provider's freshness guard.
        var stale = false
        var note: String?
    }

    struct Window: Codable, Equatable {
        var name: String
        /// Percent spent, 0…100.
        var used: Double
        var resetsAt: Date?
        /// Where an even pace would have it by now, percent; nil when unknown.
        var expected: Double?
        /// When it runs out at the pace so far, if that is before it resets.
        var runsOutAt: Date?
    }

    static let rowLimit = 4
    static let folder = "widget"
    static let fileName = "widget.json"
    /// Past this the widget says the numbers are old instead of passing them off as now.
    static let staleAfter: TimeInterval = 15 * 60

    /// `root` is AgentBar's state directory (`~/.agentbar`).
    static func url(root: URL) -> URL {
        root.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(fileName)
    }

    func isStale(now: Date = Date()) -> Bool { now.timeIntervalSince(ts) > Self.staleAfter }

    func encoded() -> Data? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return try? e.encode(self)
    }

    /// Nil for anything that is not a feed this build understands — a newer app's
    /// format included: the widget then asks for the app instead of guessing.
    static func decode(_ data: Data) -> WidgetFeed? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let feed = try? d.decode(WidgetFeed.self, from: data), feed.v == version else { return nil }
        return feed
    }
}
