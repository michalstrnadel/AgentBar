import Foundation

/// One change to how a running agent goes on. A closed set: the Mac looks a value up in what
/// the session itself offers, and nothing in it is ever text for a command line.
enum LinkControl: Codable, Equatable, Hashable {
    case effort(String)        // "high", one of `LinkControls.efforts`
    case model(String)         // "opus", an id among `LinkControls.models`
    case compact
    /// Takes back one that still waits for the turn to end.
    case cancel(Kind)

    enum Kind: String, Codable { case effort, model, compact }

    var kind: Kind {
        switch self {
        case .effort: return .effort
        case .model: return .model
        case .compact: return .compact
        case .cancel(let k): return k
        }
    }
}

/// What can be changed about one agent now, and what is true of it. Everything here is what
/// the session says, never what somebody tapped. Not there at all when nothing can be.
struct LinkControls: Codable, Equatable, Hashable {
    /// How the last one ended.
    struct End: Codable, Equatable, Hashable {
        /// The command's id.
        var id: String
        var what: LinkControl
        var ok: Bool
        /// Why not, in a person's words.
        var why: String?
        var ts: Double
        /// Tokens before and after a compaction.
        var before: Int?
        var after: Int?
    }

    /// The level it thinks at; nil while the session has not said.
    var effort: String?
    /// The levels its model has, the lightest first. Empty when they cannot be changed.
    var efforts: [String] = []
    /// Its id among `models`; nil when it is none of them.
    var model: String?
    var modelName = ""
    var models: [LinkModel] = []
    var compacts = false
    var compacting = false
    /// Waiting for the turn to end.
    var waits: [LinkControl] = []
    var last: End?
    /// The effort is set, and goes out with the next message. Nil once one has carried it.
    var soon: Bool?
    /// A line about what cannot be changed, or runs otherwise than it was set.
    var note: String?
    /// The conversation is nearly full (`ContextGauge`).
    var tight = false

    func offers(_ c: LinkControl) -> Bool {
        switch c {
        case .effort(let e): return efforts.contains(e)
        case .model(let m): return models.contains { $0.id == m }
        case .compact: return compacts && !compacting
        case .cancel(let k): return waits.contains { $0.kind == k }
        }
    }

    func waiting(_ k: LinkControl.Kind) -> LinkControl? { waits.first { $0.kind == k } }

    static func name(effort: String) -> String {
        effort == "xhigh" ? "Extra high" : effort.prefix(1).uppercased() + effort.dropFirst()
    }
}
