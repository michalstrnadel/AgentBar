import CryptoKit
import Foundation

/// Starting an agent on this Mac from the paired iPhone, in a terminal window: a new
/// session in one of the folders the launcher offers. (In the background it is a desk.)
///
/// The phone names a folder by an id this Mac gave out and never by a path, and the id
/// is looked up again when it comes back. Everything goes through `Launcher`, so the
/// text meets a shell in one place; nothing is typed as keystrokes, and nothing goes on
/// the clipboard, which would be a half-started task nobody is there to finish.
/// Main queue, but for the part that waits on a terminal.
final class PhoneStart {
    struct Folder: Equatable { var id: String; var name: String; var branch: String?; var cwd: String }
    struct Offer: Equatable {
        var folders: [Folder] = []
        var agents: [Agent] = []

        static func == (a: Offer, b: Offer) -> Bool { a.folders == b.folders && a.agents.map(\.id) == b.agents.map(\.id) }
    }

    static let shared = PhoneStart()
    /// Folders beyond the ones with a session in them.
    static let limit = 12

    /// What the snapshot shows, worked out off the main queue: it is file I/O.
    private(set) var offer = Offer()
    private var made = Date.distantPast
    private var madeFor: [String] = []
    private var making = false
    private var starting = false

    /// Hands a command to a terminal and says which one took it. Replaced by a fake in
    /// tests; a sandbox copy never opens one.
    var hand: (_ argv: [String], _ cwd: String, _ sessions: [Session]) -> Result<String, Refusal> = PhoneStart.inTerminal
    struct Refusal: Error, Equatable { var why: String }

    // MARK: - What is offered

    static func id(_ cwd: String) -> String {
        SHA256.hash(data: Data("agentbar.folder|\(cwd)".utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// Local sessions' folders first and all of them, so that every session on the phone
    /// can have a new one beside it; then where work was lately.
    static func folders(sessions: [Session], history: [HistoryStore.Record], limit: Int = PhoneStart.limit) -> [Folder] {
        let local = sessions.filter { $0.started && $0.entrypoint != "cloud" }
        let live = Set(local.map(\.cwd)).count
        return Launcher.recentProjects(sessions: local, history: history, limit: max(limit, live)).map { p, cwd in
            Folder(id: id(cwd), name: PhoneSnapshot.cut(PhoneSnapshot.plain(p), 80), branch: Session.gitBranch(in: cwd), cwd: cwd)
        }
    }

    static func make(sessions: [Session], history: [HistoryStore.Record]) -> Offer {
        Offer(folders: folders(sessions: sessions, history: history), agents: Launcher.launchableAgents())
    }

    /// Again when a session appeared in another folder, and every minute.
    func refresh(sessions: [Session], then changed: @escaping () -> Void) {
        let cwds = sessions.map(\.cwd)
        guard !making, cwds != madeFor || Date().timeIntervalSince(made) > 60 else { return }
        making = true
        DispatchQueue.global(qos: .utility).async {
            let next = Self.make(sessions: sessions, history: HistoryStore.cached())
            DispatchQueue.main.async { [self] in
                making = false; made = Date(); madeFor = cwds
                guard next != offer else { return }
                offer = next
                changed()
            }
        }
    }

    // MARK: - Starting

    /// What it may be told to do, or nil. Empty is fine: the agent opens and waits.
    static func clean(_ raw: String) -> String? {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        // A tab typed into a shell asks it to complete a file name.
        return PhonePrompts.clean(raw)?.replacingOccurrences(of: "\t", with: "    ")
    }

    /// `done` on the main queue: whether, what to say, and the folder for the ledger.
    func start(agent: String, project: String, text raw: String, model: String? = nil, sessions: [Session],
               done: @escaping (Bool, String, _ cwd: String) -> Void) {
        guard let text = Self.clean(raw) else { done(false, "A task cannot start with ! or /", ""); return }
        // A second tap while macOS asks about the first must not open a second window.
        guard !starting else { done(false, "One is still starting", ""); return }
        starting = true
        let hand = self.hand
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.plan(agent: agent, project: project, text: text, model: model, sessions: sessions)
                .flatMap { p in hand(p.argv, p.cwd, sessions).map { (p.said + $0, p.cwd) } }
            DispatchQueue.main.async { [self] in
                starting = false
                switch result {
                case .success(let (said, cwd)): done(true, said, cwd)
                case .failure(let r): done(false, r.why, "")
                }
            }
        }
    }

    /// Looked up now, not in what the phone was shown: a folder may be gone since. And
    /// further back than was shown, because a newer one may have pushed it off the list.
    static func plan(agent: String, project: String, text: String, model: String? = nil, sessions: [Session],
                     using find: (String) -> String? = { Launcher.resolve($0) }) -> Result<(argv: [String], cwd: String, said: String), Refusal> {
        guard let f = folders(sessions: sessions, history: HistoryStore.cached(), limit: 200).first(where: { $0.id == project })
        else { return .failure(.init(why: "That folder is not there any more")) }
        guard AgentModels.arguments(model, for: agent) != nil else { return .failure(.init(why: AgentModels.unknown)) }
        guard let a = Agent.all.first(where: { $0.id == agent }),
              let argv = Launcher.argv(for: .init(agent: a, cwd: f.cwd, prompt: text, model: model), using: find)
        else { return .failure(.init(why: "The Mac has no command for that agent")) }
        let waits = !text.isEmpty && !a.takesPrompt
        return .success((argv, f.cwd, "\(a.name) \(waits ? "waits for its task" : "started") in \(f.name)"))
    }

    /// The person's own terminal, or Terminal when that one takes no command (Warp) or
    /// did not take this one. Says which, when it is not the one they would look in.
    static func inTerminal(_ argv: [String], cwd: String, sessions: [Session]) -> Result<String, Refusal> {
        guard !AgentBarHome.isSandbox else { return .failure(.init(why: "This is a sandbox copy of AgentBar. It starts nothing")) }
        let mine = TerminalApp.preferred(sessions: sessions), apple = TerminalApp.known[0]
        let takes = Launcher.takesCommand(mine)
        if takes, Launcher.hand(argv, cwd: cwd, to: mine) { return .success(", in a new \(mine.name) window") }
        if mine.bundleID != apple.bundleID, Launcher.hand(argv, cwd: cwd, to: apple) {
            return .success(takes ? ", in Terminal, because \(mine.name) did not take it" : ", in Terminal, because \(mine.name) cannot be handed a command")
        }
        return .failure(.init(why: "The Mac did not let AgentBar open \(takes ? mine.name : apple.name). "
                              + "Allow it there: System Settings, Privacy & Security, Automation"))
    }
}
