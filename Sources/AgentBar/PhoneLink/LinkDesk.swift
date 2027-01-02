import CryptoKit
import Foundation

// The Mac as the agents' own server, seen from the phone: sessions that run in the
// background there, what each agent remembers, what happened, and how the machine is.

// MARK: - The desk: background sessions

/// A session AgentBar itself started in the background, in a terminal nobody has to keep
/// open. AgentBar holds its keyboard, so it can be typed to whatever agent it is.
struct LinkDesk: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var agent: String
    var agentName: String
    var project: String
    /// Its own copy of the project (a git worktree), when it was started in one.
    var lane: String?
    var startedAt: Double
    /// Nil while it runs.
    var exited: Int?
    /// The session row it turned into, once its hooks reported one.
    var session: String?
    /// The last readable line on its screen.
    var glimpse: String
}

/// What is on a desk's screen: rows of text with colours, already worked out on the Mac.
struct LinkScreen: Codable, Equatable {
    struct Run: Codable, Equatable, Hashable {
        var t: String
        /// 0xRRGGBB; nil is the default ink or no ground.
        var f: Int?
        var b: Int?
        /// 1 bold, 2 dim, 4 italic, 8 underlined, 16 inverse.
        var s: Int?
    }
    var desk: String
    var cols: Int
    var rows: Int
    /// The rows above the screen that still exist, newest last, then the screen itself.
    var lines: [[Run]]
    /// How many of `lines` are above the screen.
    var above: Int
    var cursorRow: Int?
    var cursorCol: Int?
    var title = ""
}

/// The keys a phone keyboard does not have. Anything else is text.
enum LinkKey: String, Codable, CaseIterable { case enter, escape, tab, up, down, left, right, interrupt, backspace }

// MARK: - Memory

/// One file an agent reads to know you or a project: CLAUDE.md, AGENTS.md, a memory note.
struct LinkMemory: Codable, Equatable, Identifiable, Hashable {
    enum Kind: String, Codable { case instructions, memory, index }
    var id: String
    /// The agents that read it: "claude", "codex"…
    var agents: [String]
    var kind: Kind
    var title: String
    /// One line on what is in it.
    var summary: String
    /// Nil for what holds everywhere.
    var project: String?
    /// "~/.claude/CLAUDE.md", for the person to recognise.
    var place: String
    var changedAt: Double
    var bytes: Int
    /// Why it can only be read here, or nil when it can be changed.
    var locked: String?
    /// The memories its text links to, by id.
    var links: [String] = []
}

struct LinkMemoryText: Codable, Equatable {
    var id: String
    var text: String
    /// Of the bytes on disk: a change is a change to exactly this.
    var digest: Data
    var missing: String?
    static func digest(of d: Data) -> Data { Data(SHA256.hash(data: d)) }
}

// MARK: - What happened

struct LinkEvent: Codable, Equatable, Identifiable, Hashable {
    enum Kind: String, Codable { case finished, failed, allowed, denied, answered, rule, stopped, resumed, rewound, prompt, started, alarm, awake, memory }
    var id: String
    var ts: Double
    var kind: Kind
    var title: String
    var detail: String
    var agent: String?
    var project: String?
    /// "phone", "app", "terminal", a rule's name: who decided.
    var by: String?
    var seconds: Double?
}

/// A stretch of the log, newest first. `more` is where the next page starts, nil at the end.
struct LinkLog: Codable, Equatable {
    var before: Double?
    var events: [LinkEvent]
    var more: Double?
}

// MARK: - The machine

struct LinkMac: Codable, Equatable {
    struct Port: Codable, Equatable, Identifiable, Hashable {
        var port: Int
        var session: String
        var project: String
        /// What the page calls itself, if it answered.
        var title: String?
        var id: Int { port }
    }
    var cpu: Double?           // 0…100
    var memory: Double?        // 0…100, in use
    var diskFree: Double?      // bytes
    var diskSize: Double?
    var battery: Double?       // 0…100
    var charging = false
    var hot = false
    var uptime: Double?
    /// The dev servers the agents have running.
    var ports: [Port] = []
    /// Whether the phone may look at them (`fetch`); the person's switch on the Mac.
    var previewAllowed = false
    /// Why a page cannot be shared with others from here, or nil when it can.
    var shareBlock: String? = "This Mac cannot share pages yet"
    /// Why a page can only be shared with anyone who has the link, or nil.
    var mailBlock: String?
    var computers = LinkComputers()
    // The rest is nil from an older Mac.
    var cores: Int?
    /// Of `cpu`, what macOS itself takes.
    var system: Double?
    var memoryUsed: Double?    // bytes
    var memorySize: Double?
    var pressure: LinkMachine.Memory.Pressure?
    /// Bytes a second over its own network ports.
    var netIn: Double?
    var netOut: Double?
    /// To empty on the battery, to full on the cable.
    var batterySeconds: Double?
    /// Whether it answers `wantMachine`; nil from an older Mac, which does not know the word.
    var details: Bool?
}

/// What keeps the Mac busy, and how it bears up, for the page that says so. `cpu` is a share
/// of the whole Mac, 0 to 100 however many cores it has, and `agents`, `apps`, `more` and
/// `rest` add up to it. Names of programs only, never what they were started with. What
/// macOS does not tell an ordinary app is left out.
struct LinkMachine: Codable, Equatable {
    struct Taker: Codable, Equatable, Identifiable {
        var id: String
        /// The session it leads to; nil for an app, or where several share one process.
        var session: String?
        var name: String
        var agent: String?
        var cpu: Double
        /// Bytes, as Activity Monitor counts them; compressed and swapped ones are in it.
        var memory: Double?
        /// The programs that used the most of it, the most first.
        var parts: [Part]?
        /// How many it stands for, when that is more than one.
        var count: Int?
    }
    struct Part: Codable, Equatable { var name: String; var cpu: Double }
    /// How busy it was on average over the minute that ended at `t`.
    struct Moment: Codable, Equatable { var t: Double; var cpu: Double }
    struct Memory: Codable, Equatable {
        enum Pressure: String, Codable { case normal, high, critical }
        var size: Double
        var used: Double
        var compressed: Double?
        var swap: Double?
        var pressure: Pressure?
    }
    struct Power: Codable, Equatable {
        /// To empty on the battery, to full on the cable; nil while macOS works it out.
        var seconds: Double?
        var charging = false
        var onBattery = false
        /// Of the charger.
        var watts: Double?
        var cycles: Int?
        /// Low Power Mode.
        var saving = false
    }
    enum Heat: String, Codable { case normal, warm, hot, critical }

    var ts: Double
    var cores: Int?
    var cpu: Double?
    var agents: [Taker] = []
    var apps: [Taker] = []
    /// The apps left off the list, together.
    var more: Taker?
    /// macOS itself, other users, and what had ended before it could be seen.
    var rest: Double?
    /// The minutes since the one the phone has, oldest first.
    var course: [Moment] = []
    var memory: Memory?
    /// What the rewind backups take of the disk, and when that was counted.
    var backups: Double?
    var backupsAt: Double?
    var power: Power?
    var heat: Heat?
}

/// One page or file from a dev server on the Mac, carried over the link.
struct LinkFetch: Codable, Equatable {
    var id: String
    var port: Int
    var method: String
    /// Path and query. Never a host: it is always this Mac's own loopback.
    var path: String
    var headers: [String: String]
    var body: Data?
}

/// Comes in pieces: the first has the status and headers, the last says `done`.
struct LinkFetched: Codable, Equatable {
    var id: String
    var status: Int?
    var headers: [String: String]?
    var chunk: Data?
    var done: Bool
    var error: String?
}

// MARK: - Shown and shared

/// Something an agent put before the person: `agentbar show result.png`, or a page it
/// serves, drawn by a browser on the Mac that nobody sees.
struct LinkShow: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var ts: Double
    /// The agent's own words. Never a command, never a link to follow.
    var title: String
    var note: String
    var agent: String?
    var session: String?
    var project: String?
    var width: Int
    var height: Int
    /// The page it is a picture of; it can be opened live while it is still served.
    var port: Int?
}

/// A picture in pieces, in order; the last says `done`.
struct LinkPicture: Codable, Equatable {
    var id: String
    var chunk: Data?
    var done: Bool
    var error: String?
}

/// A page on this Mac that others can open for a while.
struct LinkShare: Codable, Equatable, Identifiable, Hashable {
    var port: Int
    /// Empty while the way out is being opened.
    var url: String
    var until: Double
    /// How many addresses may open it; nil when anyone with the link may.
    var people: Int?
    /// How often the page was opened, and when last. A count, never by whom.
    var opened: Int?
    var lastOpened: Double?
    var id: Int { port }
}

// MARK: - A computer for one use

/// A small Linux computer with a screen and a browser, run on this Mac for one piece of
/// work and gone after it. It holds a copy of a project and none of the person's keys.
struct LinkComputer: Codable, Equatable, Identifiable, Hashable {
    enum State: String, Codable { case preparing, ready, closing, failed }
    var id: String
    var state: State
    /// What is happening while it prepares, or why it failed.
    var note: String
    var agent: String?
    var session: String?
    var project: String?
    var startedAt: Double
    /// When it goes by itself; moves on while it is used.
    var endsAt: Double
    var width: Int
    var height: Int
    /// The page or window in front.
    var title = ""
    /// What its agent does with it right now ("Clicking"), nil when it does nothing.
    var doing: String?
    /// The person has the screen now, and its agent waits ("Waiting" in `doing`) until they
    /// have been quiet for a moment. Nil from a Mac that does not know.
    var yours: Bool?
}

/// Whether this Mac can have them.
struct LinkComputers: Codable, Equatable {
    /// "Apple container", "OrbStack"; nil when nothing is installed.
    var engine: String?
    var allowed = false
    /// Why not, or nil when one can be opened now.
    var block: String? = "This Mac cannot open virtual computers yet"
}

/// The person's hand on its screen. Points are in its own pixels.
enum LinkHand: Codable, Equatable {
    case tap(x: Int, y: Int, double: Bool)
    case drag(x: Int, y: Int, toX: Int, toY: Int)
    case scroll(x: Int, y: Int, dy: Int)
    case text(String)
    case key(LinkKey)
    /// http(s) only; "localhost:3000" is the Mac's own page, if it is served by an agent.
    case open(url: String)
    case page(LinkPageMove)
}

/// The three buttons beside a browser's address.
enum LinkPageMove: String, Codable { case back, forward, reload }

/// One picture of a computer's screen: a JPEG in pieces, in order.
struct LinkFrame: Codable, Equatable {
    var computer: String
    var seq: Int
    var chunk: Data
    var last: Bool
}
