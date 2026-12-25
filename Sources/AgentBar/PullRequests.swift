import Foundation

/// Who is asked. Another in the tests.
protocol PullAsker {
    /// The hosts it is signed in to; empty when it is not there.
    func hosts() -> Set<String>
    /// Blocking. The branch's pull request, nil when there is none.
    func pull(of b: PullRemote.Branch, in place: PullRemote) -> Result<LinkPull?, PullRequests.Failure>
}

/// The pull request of each session's branch, asked of GitHub through the person's own `gh`.
/// It only looks: no merge, no comment, no fix.
///
/// It is network traffic, so it is off until switched on in Settings ▸ General. On, it asks
/// only while a row or a phone shows the session, only about a branch that is not the main
/// one, only a host `gh` is signed in to, one at a time in the background, and keeps the
/// answer for minutes. Without `gh`, or signed out, nothing is run at all. Main queue, but
/// for `work`.
final class PullRequests {
    /// Another in the tests.
    static var shared = PullRequests()
    static let didChange = Notification.Name("AgentBarPullRequestsDidChange")
    static let key = "pullRequests"
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key); if !newValue { shared.forget() } }
    }

    /// How long an answer is good: an open one changes, one that is over does not.
    static let fresh: TimeInterval = 5 * 60, over: TimeInterval = 60 * 60, broken: TimeInterval = 15 * 60
    /// Between two looks at which branch each session is on.
    static let apart: TimeInterval = 10
    /// Sessions looked at, and questions asked, in one go.
    static let most = 20, asks = 8

    private struct Known { var pull: LinkPull?; var until: Date }
    private var shown: [String: LinkPull] = [:]
    private var lookedAt = Date.distantPast
    /// Seen by the tests.
    private(set) var busy = false
    private var visit = 0
    private let work = DispatchQueue(label: "agentbar.pull-requests", qos: .utility)
    // Only on `work`.
    private var known: [PullRemote.Branch: Known] = [:]

    private let gh: PullAsker
    private let on: () -> Bool
    private let clock: () -> Date
    init(gh: PullAsker = GitHubCLI(), on: @escaping () -> Bool = { PullRequests.isOn }, clock: @escaping () -> Date = Date.init) {
        self.gh = gh; self.on = on; self.clock = clock
    }

    struct Failure: Error {}

    /// What is known of this session's branch. Never waits.
    func pull(for s: Session) -> LinkPull? { pull(for: s.id) }
    func pull(for id: String) -> LinkPull? { on() ? shown[id] : nil }

    /// Called by whoever draws these sessions now. Looks again when it is time to.
    func look(_ sessions: [Session]) {
        guard on() else { return }
        let now = clock()
        guard !busy, now.timeIntervalSince(lookedAt) >= Self.apart else { return }
        let all = sessions.filter { $0.entrypoint != "cloud" && !$0.cwd.isEmpty }.sorted { $0.ts > $1.ts }.prefix(Self.most).map { ($0.id, $0.cwd) }
        guard !all.isEmpty else { return }
        lookedAt = now; busy = true
        let mine = visit
        work.async { [self] in
            let found = answers(all, now)
            DispatchQueue.main.async { [self] in
                busy = false
                guard mine == visit, on() else { return }
                // One session's page asked about one; the others stay as they were.
                var next = shown
                for (id, _) in all { next[id] = found[id] }
                let changed = next != shown
                shown = next.count > 200 ? found : next
                if changed { NotificationCenter.default.post(name: Self.didChange, object: nil) }
            }
        }
    }

    func forget() {
        visit += 1
        shown = [:]; lookedAt = .distantPast
        work.async { [self] in known = [:] }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func annotate(_ s: inout LinkSnapshot, sessions: [Session]) {
        guard on() else { return }
        look(sessions)
        for i in s.sessions.indices { s.sessions[i].pull = shown[s.sessions[i].id] }
    }

    // MARK: - Asking

    private func answers(_ all: [(String, String)], _ now: Date) -> [String: LinkPull] {
        let hosts = gh.hosts()
        guard !hosts.isEmpty else { return [:] }
        known = known.filter { $0.value.until.timeIntervalSince(now) > -Self.over }
        var out: [String: LinkPull] = [:], asked = 0
        for (id, cwd) in all {
            guard var b = PullRemote.branch(in: cwd) else { continue }
            b.places.removeAll { !hosts.contains($0.host) }
            guard !b.places.isEmpty else { continue }
            if known[b].map({ $0.until <= now }) ?? true, asked < Self.asks {
                asked += 1
                known[b] = ask(b, now)
            }
            out[id] = known[b]?.pull
        }
        return out
    }

    private func ask(_ b: PullRemote.Branch, _ now: Date) -> Known {
        for place in b.places {
            switch gh.pull(of: b, in: place) {
            // What was known is better than nothing, for a while.
            case .failure: return Known(pull: known[b]?.pull, until: now.addingTimeInterval(Self.broken))
            case .success(let p?): return Known(pull: p, until: now.addingTimeInterval(["merged", "closed"].contains(p.state) ? Self.over : Self.fresh))
            case .success(nil): continue
            }
        }
        return Known(pull: nil, until: now.addingTimeInterval(Self.fresh))
    }
}

/// The person's own `gh`, asked one question. It is never handed a token and never lets out
/// one: AgentBar reads the names of the hosts it is signed in to, and what it answers.
struct GitHubCLI: PullAsker {
    var tool: () -> String? = { Launcher.resolve("gh") }
    var environment: [String: String] = ProcessInfo.processInfo.environment
    var home = NSHomeDirectory()
    var timeout: TimeInterval = 10

    private var config: String {
        if let d = environment["GH_CONFIG_DIR"], d.hasPrefix("/") { return d }
        if let d = environment["XDG_CONFIG_HOME"], d.hasPrefix("/") { return d + "/gh" }
        return home + "/.config/gh"
    }

    /// The names at the left edge of `hosts.yml`. The rest of that file is not looked at.
    func hosts() -> Set<String> {
        guard tool() != nil, let d = try? Data(contentsOf: URL(fileURLWithPath: config + "/hosts.yml")), d.count < 1 << 18 else { return [] }
        return Set(String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { l in
            guard let c = l.first, !c.isWhitespace, c != "#", l.hasSuffix(":") else { return nil }
            let h = l.dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
            return PullRemote.isHost(h) ? h : nil
        })
    }

    static let fields = "number,state,isDraft,url,headRepositoryOwner"

    func pull(of b: PullRemote.Branch, in place: PullRemote) -> Result<LinkPull?, PullRequests.Failure> {
        guard let tool = tool() else { return .failure(.init()) }
        func ask(_ fields: String) -> ComputerShell.Result {
            ComputerShell.run(tool, ["pr", "list", "--repo", place.full, "--head=" + b.name, "--state", "all", "--limit", "10", "--json", fields],
                              environment: ComputerShell.environment([
                                "HOME": home, "GH_CONFIG_DIR": config, "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
                                "GH_TELEMETRY": "false", "DO_NOT_TRACK": "1", "NO_COLOR": "1", "GH_PAGER": "cat", "GIT_TERMINAL_PROMPT": "0",
                              ]), limit: 1 << 20, timeout: timeout)
        }
        var r = ask(Self.fields + ",statusCheckRollup")
        // Some logins may see a pull request and not its checks.
        if !r.ok, !r.timedOut, r.err.contains("not accessible") { r = ask(Self.fields) }
        guard r.ok, !r.cut, let found = Self.read(r.out, b, place) else { return .failure(.init()) }
        return .success(found.first)
    }

    /// What it answered, the open one first, then the newest. Only of this branch's own
    /// owner: somebody else's fork may have a branch of the same name. Nil when it is not
    /// an answer.
    static func read(_ d: Data, _ b: PullRemote.Branch, _ place: PullRemote) -> [LinkPull]? {
        guard let all = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return nil }
        let pulls = all.compactMap { o -> LinkPull? in
            guard let n = o["number"] as? Int, let u = o["url"] as? String, LinkPull.page(u, number: n, host: place.host) != nil,
                  let owner = (o["headRepositoryOwner"] as? [String: Any])?["login"] as? String, owner.lowercased() == b.owner.lowercased() else { return nil }
            switch o["state"] as? String {
            case "OPEN": return LinkPull(number: n, state: o["isDraft"] as? Bool == true ? "draft" : "open", failing: failing(o["statusCheckRollup"]), url: u)
            case "MERGED": return LinkPull(number: n, state: "merged", url: u)
            case "CLOSED": return LinkPull(number: n, state: "closed", url: u)
            default: return nil
            }
        }
        let live = pulls.filter { ["open", "draft"].contains($0.state) }
        return live + pulls.filter { !live.contains($0) }
    }

    /// Whether any check failed, by its last run.
    static func failing(_ v: Any?) -> Bool {
        var last: [String: (at: String, bad: Bool)] = [:]
        for c in v as? [[String: Any]] ?? [] {
            func s(_ k: String) -> String { c[k] as? String ?? "" }
            let name = [s("workflowName"), s("name"), s("context")].joined(separator: "\n"), at = s("startedAt")
            let bad = ["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"].contains(s("conclusion").isEmpty ? s("state") : s("conclusion"))
            if last[name].map({ $0.at <= at }) ?? true { last[name] = (at, bad) }
        }
        return last.values.contains(where: \.bad)
    }
}
