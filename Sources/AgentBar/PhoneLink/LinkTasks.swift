import Foundation

/// The tasks lined up for the agents, on the wire. The Mac keeps them and hands them over
/// (`TaskQueue`); the phone shows them and asks for a change. A Mac that keeps none sends
/// no list at all, and then a phone offers nothing of this.
struct LinkTasks: Codable, Equatable {
    var list: [LinkTask] = []
    /// The Mac may fall asleep before the next one with a time of its own is due. Said, never mended:
    /// the cup is the person's.
    var mayDoze: Bool?
    /// Why nothing at all is handed over now, in a person's words. Empty when it is.
    var held = ""
    /// `held` ends with the person saying so (`LinkTaskChange.goOn`).
    var asks: Bool?
    /// By agent ("claude"): when its usage limit starts over, in Unix time. One that is not
    /// here cannot be waited for, because nothing says when that is.
    var refills: [String: Double] = [:]

    var open: [LinkTask] { list.filter { !$0.state.isOver } }
    var waiting: [LinkTask] { list.filter { $0.state == .waiting } }
    func after(_ session: String) -> [LinkTask] { waiting.filter { $0.follows == session } }
}

/// When a task may begin.
enum LinkTaskWhen: Equatable, Hashable {
    /// When what runs before it is over: the turn of the session it follows, or the work
    /// in its folder.
    case next
    /// A moment, not a time on a clock's face: it stays the same moment in another zone.
    case at(Double)
    /// When the agent's usage limit has started over.
    case refill
    /// From a newer version than this one. Never handed over.
    case unknown
}

extension LinkTaskWhen: Codable {
    private enum Key: String, CodingKey { case kind, at }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "next": self = .next
        case "refill": self = .refill
        case "at": self = (try? c.decode(Double.self, forKey: .at)).map { .at($0) } ?? .unknown
        default: self = .unknown
        }
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Key.self)
        switch self {
        case .next: try c.encode("next", forKey: .kind)
        case .refill: try c.encode("refill", forKey: .kind)
        case .at(let t): try c.encode("at", forKey: .kind); try c.encode(t, forKey: .at)
        case .unknown: try c.encode("unknown", forKey: .kind)
        }
    }
}

struct LinkTask: Codable, Equatable, Identifiable, Hashable {
    enum State: String, Codable {
        case waiting
        /// Being handed over at this moment: too late to take back.
        case handing
        case working
        /// It works on this one, and waits for an answer.
        case needsYou
        case done
        case failed
        /// AgentBar was gone while it handed this over, and nothing says whether it arrived.
        case unsure
        /// From a newer version.
        case unknown

        init(from d: Decoder) throws { self = State(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
        var isOver: Bool { self == .done }
        /// Whether what stands behind it waits until the person says what now.
        var holds: Bool { self == .failed || self == .unsure }
    }

    var id: String
    /// Whole while it waits, so it can be edited; its beginning after that.
    var text: String
    var agent: String
    var agentName: String
    /// The folder's id as in `LinkSnapshot.projects`, and its name.
    var project: String
    var projectName: String
    /// The session it goes into; nil for one that starts a session of its own.
    var follows: String?
    var model: String?
    var lane: Bool
    var hasPhoto: Bool?
    var when: LinkTaskWhen
    var state: State
    /// What it waits for, or what went wrong, in a person's words.
    var why: String
    var addedAt: Double
    var startedAt: Double?
    var endedAt: Double?
    /// The session that worked on it, while the Mac still knows it.
    var session: String?
    /// What the agent said at the end.
    var result: String?
    var branch: String?
    /// Counts the edits: a change to an older one is refused.
    var rev: Int
}

/// What the person wrote. The Mac names the task.
struct LinkTaskDraft: Codable, Equatable {
    var text: String
    var agent: String
    var project: String
    var follows: String?
    var model: String?
    var lane = false
    var when: LinkTaskWhen = .next
    var photo: Data?
    /// The phone's own name for it, so that one sent twice over a bad line is one task.
    var ref: String?
}

/// One change to the list.
enum LinkTaskChange: Codable, Equatable {
    case add(LinkTaskDraft)
    /// `photo` in the draft is ignored: the picture stays what it was.
    case edit(id: String, rev: Int, LinkTaskDraft)
    /// In front of another one, or last.
    case move(id: String, before: String?)
    /// Once more, after a failure or when nobody knows whether it arrived.
    case again(id: String)
    /// Leaves a failed one be, and lets the ones behind it go on. Without one: lets the
    /// list go on after so many were started with nobody there.
    case goOn(id: String?)
    case takeBack(id: String)
    /// Takes the finished ones off the list.
    case clear

    /// Everything that puts words before an agent, or lets some go there sooner.
    var needsProof: Bool {
        switch self {
        case .add, .edit, .move, .again, .goOn: return true
        case .takeBack, .clear: return false
        }
    }
}
