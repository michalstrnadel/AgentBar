import Foundation

/// What runs a one-use computer on this Mac. AgentBar installs none of them.
/// Everything here may take a while and blocks: never on the main queue.
protocol ComputerEngine {
    var id: String { get }
    /// "OrbStack", "Apple container".
    var name: String { get }
    /// Looked up without starting anything.
    var standing: ComputerStanding { get }
    /// Starts an engine that is installed and asleep, where that opens no window.
    func wake() -> Bool
    func has(image: String) -> Bool
    func build(_ recipe: ComputerRecipe, line: @escaping (String) -> Void, stop: @escaping () -> Bool) throws
    /// Our own images other than `keep`; nobody else's.
    func drop(imagesBut keep: String?)
    /// Starts it, with its network fenced before anything of the project or the web is
    /// in it. Throws rather than hand over one that is not.
    func start(_ spec: ComputerSpec) throws -> ComputerLine
    func exec(_ name: String, _ argv: [String], feed: ComputerShell.Feed, into: FileHandle?, limit: Int, timeout: TimeInterval) -> ComputerShell.Result
    /// Gone, running or not. True once it is.
    func remove(_ name: String) -> Bool
    func leftovers(owner: String) -> [String]
    /// `remove`, by a process nobody waits for: AgentBar is quitting.
    func letGo(_ name: String)
}

extension ComputerEngine { func letGo(_ name: String) {} }

enum ComputerStanding: Equatable {
    case ready
    /// Installed, not running, and AgentBar can start it quietly.
    case asleep
    /// Installed, and this is why it cannot be used now.
    case blocked(String)
}

struct ComputerTrouble: Error, Equatable {
    var text: String
    /// The person was at the screen, and an agent's hand was held back for them.
    var person = false
    init(_ t: String, person p: Bool = false) { text = t; person = p }
}

/// One computer, as every engine is asked for it.
struct ComputerSpec: Equatable {
    static let label = "com.agentbar.computer"
    static let ownerLabel = "com.agentbar.owner"
    static let recipeLabel = "com.agentbar.recipe"

    var name: String
    var image: String
    /// Whose it is (`owner(home:)`): a second AgentBar's are not ours to sweep.
    var owner: String
    /// Networks this Mac is on, besides the private ranges that are always kept out.
    var nets: [String]
    var cpus = 2
    var memory = "3g"
    var processes = 512

    /// This state folder, without saying in a label where it is.
    static func owner(home: URL = AgentBarHome.root()) -> String {
        ComputerRecipe.hex(Data(home.standardizedFileURL.path.utf8), 12)
    }

    static func name(_ id: String) -> String { "agentbar-computer-" + id }
}

/// Which engines this Mac has. Apple's first: each of its computers is a virtual machine.
enum ComputerEngines {
    static func installed(home: String = NSHomeDirectory(), exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                          open: @escaping (String) -> Bool = ComputerDocker.answers) -> [ComputerEngine] {
        var found: [ComputerEngine] = []
        if #available(macOS 26, *), let tool = ["/usr/local/bin/container", "/opt/homebrew/bin/container"].first(where: exists) {
            found.append(ComputerApple(tool: tool))
        }
        if let d = ComputerDocker.find(home: home, exists: exists, open: open) { found.append(d) }
        return found
    }

    /// The person's pick when they made one, otherwise the first that can run now, then
    /// the first that could.
    static func pick(_ all: [ComputerEngine], chosen: String?) -> ComputerEngine? {
        if let chosen, let e = all.first(where: { $0.id == chosen }) { return e }
        let standing = all.map { ($0, $0.standing) }
        return standing.first { $0.1 == .ready }?.0 ?? standing.first { $0.1 == .asleep }?.0 ?? all.first
    }
}
