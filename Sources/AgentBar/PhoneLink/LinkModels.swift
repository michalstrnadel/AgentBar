import CryptoKit
import Foundation

/// What the Mac and the iPhone app say to each other. Compiled into both (the iOS
/// project lists this folder), so there is one definition of every message and no
/// second one to drift. Foundation and CryptoKit only.
///
/// The Mac decides everything: the phone draws a snapshot and sends commands, and a
/// command is a request the Mac checks again against what is true at that moment.
enum LinkProtocol {
    static let version = 1
    static let bonjourType = "_agentbar._tcp"
    /// Fixed, so an address typed once (Tailscale) keeps working across launches.
    static let port: UInt16 = 47_831

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        // Sorted, because a digest and a signature are taken over the bytes.
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    static func encode<T: Encodable>(_ v: T) -> Data { (try? encoder().encode(v)) ?? Data() }
    static func decode<T: Decodable>(_ t: T.Type, _ d: Data) -> T? { try? JSONDecoder().decode(t, from: d) }
}

// MARK: - The picture of the Mac

struct LinkSnapshot: Codable, Equatable {
    var ts: Double = 0
    var macName = ""
    var version = ""
    var sessions: [LinkSession] = []
    var asks: [LinkAsk] = []
    /// The line each edit of an ask begins on, by the ask's id; 0 where it is not known.
    /// Beside the asks and not in them: an ask's digest is over its fields, and a phone
    /// that does not know this one must still be able to say yes.
    var askLines: [String: [Int]]?
    var paused = false
    var pausedDetail = ""
    var awake = LinkAwake()
    var usage: [LinkUsage] = []
    var spendToday: Double?
    /// Whether the person let this phone type prompts (Settings ▸ iPhone App).
    var promptsAllowed = false
    /// Whether it may see and change what the agents remember.
    var memoryAllowed = false
    /// Whether this Mac can send notifications, and why not when it cannot.
    var push = LinkPushState()
    /// Whether nobody is at the Mac, for a phone that has to notify by itself.
    var away: Bool?
    /// Where a task can be started from the phone, and with which agents. Empty while
    /// prompts are off.
    var projects: [LinkProject] = []
    var starters: [LinkStarter] = []
    /// The background sessions AgentBar runs itself.
    var desks: [LinkDesk] = []
    /// What the agents have shown lately, newest first.
    var shows: [LinkShow] = []
    var shares: [LinkShare] = []
    var computers: [LinkComputer] = []
    /// Ways to reach this Mac when Bonjour cannot: its Tailscale address.
    var hosts: [String] = []
    /// The relay this Mac waits at, if the person set one.
    var relay: String?
    /// Whether this Mac also waits in the person's iCloud (`LinkMail`). Nil from an older Mac.
    var mail: Bool?
    /// Whether old conversations may be searched from here. Nil from a Mac that cannot.
    var oldTalks: Bool?
    /// Whether it takes a picture with a prompt and with a new task. Nil from an older Mac.
    var takesPhotos: Bool?
    /// What is lined up for the agents. Nil from a Mac that keeps no such list.
    var tasks: LinkTasks?
    /// Whether it adds up a year too. An older Mac would answer `wantDay("year")` with today.
    var givesYear: Bool?
    /// The years it has anything of, newest first, this one among them. With them it also adds
    /// up "year-2026" and "all". Nil from an older Mac.
    var years: [Int]?

    var waiting: [LinkSession] { sessions.filter(\.waits) }
    var working: [LinkSession] { sessions.filter(\.works) }

    /// The snapshot without its clock, to tell whether anything a person sees moved.
    var content: LinkSnapshot { var s = self; s.ts = 0; return s }
}

struct LinkSession: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var agent: String          // "claude"
    var agentName: String      // "Claude"
    var state: String          // Session.State.rawValue
    var label: String
    var project: String
    var branch: String?
    var startedAt: Double
    var ts: Double
    var prompt: String
    var recap: String
    var activity: [String]
    var model: String?
    var context: Int?
    var cost: Double?
    var todoDone: Int?
    var todoTotal: Int?
    /// The step of its plan it is on, in its own words. Nil when it says none, and from an older Mac.
    var step: String?
    var subagents: Int
    var collision: Bool
    var cloud: Bool
    /// What its mascot is seen doing (`ClawdScene`), worked out on the Mac.
    var scene = "walk"
    /// Its folder among the snapshot's projects, for a new session in the same place.
    var projectID: String?
    /// The desk it runs at, when AgentBar started it in the background.
    var desk: String?
    /// Nil when a prompt can be typed into it now; otherwise why not.
    var promptBlock: String?
    /// What can be changed about it while it runs (`LinkControls`); nil when nothing can.
    var controls: LinkControls?
    /// When stopping only this one would take effect ("Right away"); nil when it is not
    /// offered, and from an older Mac.
    var stop: String?
    /// Its branch's pull request, where the person lets the Mac ask (`PullRequests`).
    var pull: LinkPull?
    /// It goes round in circles (`StuckWatch` on the Mac); nil when it does not, and from an
    /// older Mac.
    var stuck: LinkStuck?

    var waits: Bool { state == "permission" || state == "question" }
    var works: Bool { state == "thinking" || state == "tool" }
    var failed: Bool { state == "error" }
}

/// What an agent is stuck on, in the words of the Mac's own row.
struct LinkStuck: Codable, Equatable, Hashable {
    /// The same for as long as it is the same trouble.
    var id: String
    var text: String           // "Same test failed 6 times"
}

struct LinkAsk: Codable, Equatable, Identifiable, Hashable {
    enum Kind: String, Codable { case command, edit, write, question, plan, other }
    struct Edit: Codable, Equatable, Hashable { var old: String; var new: String }
    struct Reach: Codable, Equatable, Hashable { var label: String; var severity: Int }
    struct Option: Codable, Equatable, Hashable { var label: String; var detail: String }
    struct Question: Codable, Equatable, Hashable {
        var text: String
        var header: String
        var options: [Option]
        var multi: Bool
    }

    /// The request file and which request it holds: a file name is reused.
    var file: String
    var identity: String
    var session: String
    var agentName: String
    var project: String
    var kind: Kind
    var title: String
    var intent: String
    var body: String
    var path: String
    var edits: [Edit]
    var questions: [Question]
    var reaches: [Reach]
    var ts: Double
    /// Empty when Allow may be given from here; otherwise why it is only on the Mac.
    var allowBlock: String

    var id: String { file + "|" + identity }
    var mayAllow: Bool { allowBlock.isEmpty }

    /// Exactly what was on the phone's screen. Allow carries it, and the Mac compares
    /// it with the request as it is then: a yes is a yes to what was read.
    var digest: Data { Data(SHA256.hash(data: LinkProtocol.encode(self))) }
}

struct LinkAwake: Codable, Equatable {
    var on = false
    var title = "Off"
    var detail = "The Mac sleeps as usual"
    var endsAt: Double?
    var from: Double?
    var choice: String?
}

struct LinkUsage: Codable, Equatable, Identifiable {
    struct Window: Codable, Equatable { var name: String; var used: Double; var resetsAt: Double? }
    var provider: String
    var windows: [Window]
    var note: String?
    var stale: Bool
    /// When it was true, said only once it is stale: a time that moves with every reading
    /// would make a new picture each minute.
    var asOf: Double?
    var id: String { provider }
}

/// A folder a task may be started in: one the Mac's launcher offers too. The phone
/// names it by an id the Mac gave out; a path never comes from the phone.
struct LinkProject: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var name: String
    var branch: String?
}

/// An agent the Mac can start.
struct LinkStarter: Codable, Equatable, Identifiable, Hashable {
    var id: String             // "claude"
    var name: String
    /// False when its command takes no prompt: it opens in the folder and waits.
    var takesPrompt: Bool
    /// The models it may be started with, as the Mac lists them. Nil where only its own
    /// choice is certain.
    var models: [LinkModel]?
}

/// A model an agent can be started with. The phone sends the id back, and the Mac looks it
/// up in its own list again.
struct LinkModel: Codable, Equatable, Identifiable, Hashable {
    var id: String             // "opus"
    var name: String
}

/// The conversation's tail, read from the session's own transcript on the Mac.
struct LinkTalk: Codable, Equatable {
    struct Line: Codable, Equatable, Identifiable, Hashable {
        enum Kind: String, Codable { case you, said, tool, output, failed }
        /// Stable across readings, so a list can animate what is new.
        var id: String
        var kind: Kind
        var text: String
        /// For `tool`: "Read", "Run", "Edit"…
        /// For `you`: `mid` when it was said while the agent was at work, and began no turn.
        var verb = ""
        var ts: Double?
        static let mid = "mid"
        /// What a command is for, in the agent's own words. Nil where it did not say, and from an older Mac.
        var note: String?
    }
    var session: String
    var lines: [Line] = []
    /// Why there is nothing to read, in a person's words.
    var missing: String?
    /// Where what was said before the first of `lines` ends: asked for with `LinkOldAsk`. 0 when
    /// they begin the conversation; nil where it cannot be had, or from an older Mac.
    var earlier: UInt64?
}

/// A recap, already added up by the Mac (`DayWrap`).
struct LinkDay: Codable, Equatable {
    struct Share: Codable, Equatable { var id: String; var name: String; var seconds: Double; var sessions: Int }
    var range: String
    var start: Double
    var end: Double
    var persona: String
    var personaReason: String
    var personaSymbol: String
    var sessions: Int
    var failed: Int
    var agentSeconds: Double
    var busySeconds: Double
    var prompts: Int
    var peak: Int
    var bins: [Double]
    var binAgents: [String]
    var agents: [Share]
    var projects: [Share]
    var longestTask: String
    var longestAgent: String
    var longestSeconds: Double
    var files: Int
    var added: Int
    var removed: Int
    var answered: Int
    var approvals: Int
    var denials: Int
    var byRules: Int
    var waited: Double
    var comebacks: Int
    var handsOff: Double
    var nightSeconds: Double
    var awakeSeconds: Double
    var cost: Double?
    /// How many of `sessions` that is the cost of. Nil from a Mac that does not say.
    var costSessions: Int?
    /// What the logs on the Mac say was used. Nil from an older Mac, and where nothing is known.
    var spend: LinkSpend?
    /// For a year: where the record begins, when it begins later than the year. For all: always.
    var since: Double?
    /// For a year: days with any work on them.
    var activeDays: Int?
    /// Before this the hours are only what old logs still knew; not before `end` where that is
    /// so of all of it. Nil where AgentBar counted them, and from an older Mac.
    var partlyUntil: Double?
    /// Of anything longer than a day: the days something happened on, oldest first. Nil from an
    /// older Mac. Empty days are left out.
    var cells: [LinkCell]?
}

/// One day in the calendar. What is nil was not measured, or was nought.
struct LinkCell: Codable, Equatable {
    /// "2026-11-04", the Mac's.
    var day: String
    var seconds: Double?
    var sessions: Int?
    var prompts: Int?
    var tokens: Int?
    /// As in `LinkSpend.Part`.
    var cost: Double?
    var commits: Int?
    /// What was worked on most.
    var project: String?
}

/// Tokens, and dollars at the API's list prices where the model has one: an estimate, never
/// what a plan bills. Whole cents, and every list adds up to the whole (`CostSummary`).
struct LinkSpend: Codable, Equatable {
    struct Part: Codable, Equatable {
        var name: String
        var tokens: Int
        /// Nil when no token of it has a known price.
        var cost: Double?
        /// Those of the tokens no known price covers, so not in `cost`.
        var unpriced: Int?
    }
    var all: Part
    var activeDays: Int
    /// One for each day of a week or a month, or month of a year, beside `LinkDay.bins`.
    var bins: [Part] = []
    var models: [Part] = []
    var projects: [Part] = []
    var agents: [Part] = []
    /// For a year: the first day the logs still told of, when that is later than its start.
    var since: Double?
}

struct LinkPoint: Codable, Equatable, Identifiable {
    var id: String
    var ts: Double
    var why: String
    var command: String
    var files: Int
    var added: Int
    var removed: Int
}

/// What a rewind would do, or did.
struct LinkRewind: Codable, Equatable {
    var ok: Bool
    var error: String?
    var restored: [String]
    var removed: [String]
    var refused: [String]
    var shared: [String]
    var notUndone: [String]
    var working: Int
    /// Over every file, not only the ones listed: a rewind is a yes to exactly this.
    var digest = Data()
}

// MARK: - Messages

/// Where a new session runs.
struct LinkStart: Codable, Equatable, Hashable {
    /// In the background, at a desk; otherwise in a terminal window on the Mac.
    var background = true
    /// In its own git worktree, so that it does not get in another agent's way.
    var lane = false
    /// One of the starter's `models`; nil leaves the choice to the agent.
    var model: String?
    /// A picture to go with the task, only for a Mac that `takesPhotos`.
    var photo: Data?
}

enum LinkAction: Codable, Equatable {
    case allow(file: String, identity: String, digest: Data)
    case deny(file: String, identity: String, note: String)
    /// `words`: what the person typed instead of an option, one per question, "" for none.
    case answer(file: String, identity: String, labels: [[String]], words: [String]? = nil)
    case stopAll
    case resume
    case keepAwake(choice: String)
    case keepAwakeOff
    case keepAwakeExtend
    case prompt(session: String, text: String)
    case rewind(session: String, point: String, digest: Data)
    /// A new session in one of the snapshot's projects.
    case start(agent: String, project: String, text: String, how: LinkStart)
    /// Typed at a desk: text, then a key. Only ever a desk AgentBar holds itself.
    case type(desk: String, text: String, key: LinkKey?)
    /// Ends a desk's session.
    case endDesk(desk: String)
    /// Opens the desk in a terminal window on the Mac.
    case showDesk(desk: String)
    /// Its effort, its model, or its conversation made shorter.
    case control(session: String, LinkControl)
    case saveMemory(id: String, text: String, base: Data)
    /// A public address for one local page, for so many minutes. Only the person's.
    /// `mails`: only these may open it, with a code sent to them; empty is anyone with the link.
    case share(port: Int, minutes: Int, mails: [String])
    case unshare(port: Int)
    case openComputer(project: String?)
    case closeComputer(id: String)
    case hand(computer: String, LinkHand)
    /// The person's marks on a picture an agent showed, back to the session that showed it:
    /// a prompt with a picture. The Mac finds the session by the show; none is named here.
    case mark(show: String, text: String, picture: Data)
    /// Ends this session's turn and touches no other. Lifted by writing to it.
    case stop(session: String)
    /// A prompt with the person's own picture. Only for a Mac that `takesPhotos`.
    case photo(session: String, text: String, picture: Data)
    /// Tells this session's agent which checks of its pull request failed. The Mac writes the
    /// words, from what GitHub says at that moment.
    case fixChecks(session: String)
    /// The same without a tap, for this session only and a few times at most (`FixItself`).
    case fixItself(session: String, on: Bool)
    /// Merges the pull request of this session's branch, if it still is what was seen.
    case merge(session: String, LinkMerge)
    /// A change to the tasks lined up for the agents. Only for a Mac that sends `tasks`.
    case task(LinkTaskChange)

    /// The ones that let something happen rather than stop it: they carry a
    /// signature made behind Face ID (`LinkSigning`). Deny, Stop and the cup do not,
    /// because a brake must not wait for a face. A Deny that also says what to do instead
    /// is an instruction, and is signed like one.
    var needsProof: Bool {
        switch self {
        case .allow, .answer, .resume, .prompt, .rewind, .start, .type, .saveMemory, .share, .openComputer, .hand, .mark, .photo, .fixChecks, .merge: return true
        case .deny(_, _, let note): return !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .fixItself(_, let on): return on
        // Taking one back is a brake.
        case .control(_, let c): if case .cancel = c { return false } else { return true }
        case .task(let c): return c.needsProof
        case .stopAll, .keepAwake, .keepAwakeOff, .keepAwakeExtend, .endDesk, .showDesk, .unshare, .closeComputer, .stop: return false
        }
    }
}

struct LinkCommand: Codable, Equatable {
    var id: String
    /// The action's bytes as they were signed.
    var body: Data
    var proof: Data?

    var action: LinkAction? { LinkProtocol.decode(LinkAction.self, body) }
}

enum PhoneMessage: Codable, Equatable {
    case pair(name: String, device: String, signingKey: Data)
    case command(LinkCommand)
    case wantDay(range: String)
    /// How the limits went and what used them. Answered with `usage`; an older Mac is silent.
    case wantUsage
    case wantPoints(session: String)
    case wantRewindPreview(session: String, point: String)
    /// Answered with `talk` now and whenever it grows, until another session (or nil) is asked for.
    case wantTalk(session: String?)
    /// Answered with `screen` now and whenever it changes; nil stops.
    case wantScreen(desk: String?)
    case wantMemories
    case wantMemory(id: String)
    case wantLog(before: Double?)
    case wantMac
    case fetch(LinkFetch)
    case wantPicture(id: String)
    /// Frames of its screen while it is looked at; nil stops. `seen` lets the next one go.
    case wantComputer(id: String?)
    case seen(computer: String, seq: Int)
    /// Answered with `trail` now and whenever it moves; nil stops. An older Mac skips it.
    case wantTrail(computer: String?)
    /// The person's keyboard is up for it: its agent waits. Said every few seconds. It only
    /// holds something back, so it is not signed.
    case holds(computer: String)
    /// Where and about what this phone wants to be notified. Kept with the pairing.
    case push(LinkPushWish)
    /// The person asked for a test notification.
    case testPush
    /// This phone can be sent only what moved (`LinkChanges`). Said again when it has lost
    /// its place, and answered with a whole picture. An older Mac skips the word.
    case takesChanges
    case ping
    /// What this session's turn changed: answered once with `changed`. An older Mac is silent.
    case wantChanged(session: String)
    /// The lines of one file on that list, answered with `changedFile`.
    case wantChangedFile(session: String, path: String)
    /// Old conversations with these words in them, answered with `found` as they turn up; nil
    /// stops looking, and so do other words. An older Mac skips both of these.
    case wantFound(words: String?)
    case wantOldTalk(LinkOldAsk)
    /// Something is asked for that the mailbox is too slow for: answered with `live`. Only
    /// ever sent through the mailbox, to a Mac that said `mail`.
    case wantLive
    /// What this session has published and written, answered with `works`. An older Mac is silent.
    case wantWorks(session: String)
    /// The person left before all of a document had come: the rest stays on the Mac.
    case dropPicture(id: String)
    /// What happened since then, when this phone last looked. Answered with `since`; an older
    /// Mac skips it.
    case wantSince(Double)
    /// What keeps the Mac busy: answered with `machine` as `wantMac` is with `mac`. `since` is
    /// the newest minute of `course` the phone has. Only for a Mac whose `mac` has `details`.
    case wantMachine(since: Double?)
}

enum MacMessage: Codable, Equatable {
    case paired(mac: String, name: String)
    case refused(reason: String)
    case snapshot(LinkSnapshot)
    /// To the snapshot, the screen or the talk sent before it on this connection. Only
    /// after `takesChanges`.
    case changes(LinkChanges)
    case screenChange(LinkScreenChange)
    case talkChange(LinkTalkChange)
    case day(LinkDay)
    case usage(LinkUsageDetail)
    case points(session: String, points: [LinkPoint])
    case rewindPreview(session: String, point: String, outcome: LinkRewind)
    case talk(LinkTalk)
    case screen(LinkScreen)
    case memories([LinkMemory])
    case memory(LinkMemoryText)
    case log(LinkLog)
    case mac(LinkMac)
    case fetched(LinkFetched)
    case picture(LinkPicture)
    case frame(LinkFrame)
    /// Only after `wantTrail`.
    case trail(LinkTrail)
    case result(id: String, ok: Bool, text: String)
    case pong
    case changed(LinkChanged)
    case changedFile(LinkChangedFile)
    /// Only after they were asked for.
    case found(LinkFound)
    case oldTalk(LinkOldTalk)
    case live(LinkLive)
    case works(LinkWorks)
    case since(LinkSince)
    /// Only after `wantMachine`.
    case machine(LinkMachine)
    /// The requests the island opened for on this phone, in place of a notification. Sent when
    /// it connects, because nothing on the phone ran then that could have kept them.
    case rang([LinkPushNote])
}
