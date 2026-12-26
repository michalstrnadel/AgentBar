import Foundation

/// Who is asked. Another in the tests.
protocol PullAsker {
    /// The hosts it is signed in to; empty when it is not there.
    func hosts() -> Set<String>
    /// Blocking. The branch's pull request, nil when there is none.
    func pull(of b: PullRemote.Branch, in place: PullRemote) -> Result<LinkPull?, PullRequests.Failure>
    /// Why this host cannot be asked, for a person.
    func missing(_ host: String) -> String
}
extension PullAsker {
    func missing(_ host: String) -> String { "GitHub's tool, gh, is signed out of \(host) on the Mac. Run gh auth login there" }
}

/// The pull request of each session's branch, asked of GitHub through the person's own `gh`.
/// It only looks. What a person may do about it is in `FixChecks` and `PullMerge`.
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
    /// One whose checks run or failed changes soon.
    static let soon: TimeInterval = 60, fresh: TimeInterval = 5 * 60, over: TimeInterval = 60 * 60, broken: TimeInterval = 15 * 60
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

    /// What GitHub says at this moment, for something about to be done with it.
    enum Heard {
        case pull(LinkPull, PullRemote), none, why(String)
    }
    /// Asks whatever is known, and remembers the answer. `then` on the queue all questions
    /// wait in, so what it does goes before the next of them.
    func now(_ id: String, cwd: String, then: @escaping (Heard) -> Void) {
        guard on() else { then(.why("Turn on pull requests on the Mac: Settings ▸ General")); return }
        work.async { [self] in
            guard var b = PullRemote.branch(in: cwd), let host = b.places.last?.host else { then(.none); return }
            let hosts = gh.hosts()
            b.places.removeAll { !hosts.contains($0.host) }
            guard !b.places.isEmpty else { then(.why(gh.missing(host))); return }
            for place in b.places {
                switch gh.pull(of: b, in: place) {
                case .failure: then(.why("GitHub did not answer. Try again")); return
                case .success(nil): continue
                case .success(let p?):
                    known[b] = Known(pull: p, until: clock().addingTimeInterval(Self.keeps(p)))
                    DispatchQueue.main.async { [self] in
                        guard on(), shown[id] != p else { return }
                        shown[id] = p
                        NotificationCenter.default.post(name: Self.didChange, object: nil)
                    }
                    then(.pull(p, place)); return
                }
            }
            then(.none)
        }
    }

    private static func keeps(_ p: LinkPull) -> TimeInterval {
        guard p.isOpen else { return over }
        return p.failing || (p.checks?.running ?? 0) > 0 || p.needs == GitHubCLI.unsure ? soon : fresh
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
        let all = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in s.sessions.indices {
            guard var p = shown[s.sessions[i].id] else { continue }
            for k in (p.checks?.bad ?? []).indices { p.checks?.bad[k].link = nil }
            if p.isOpen {
                p.mayMerge = PhoneHub.Prefs.merges
                p.fix = all[s.sessions[i].id].flatMap { FixItself.shared.link(for: $0, p) }
            }
            s.sessions[i].pull = p
        }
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
            case .success(let p?): return Known(pull: p, until: now.addingTimeInterval(Self.keeps(p)))
            case .success(nil): continue
            }
        }
        return Known(pull: nil, until: now.addingTimeInterval(Self.fresh))
    }
}

/// The person's own `gh`: arguments as a list, never a shell line. It is never handed a token
/// and never lets out one: AgentBar reads the names of the hosts it is signed in to, and what
/// it answers.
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

    func missing(_ host: String) -> String {
        tool() == nil ? "GitHub's tool, gh, is not on the Mac" : "GitHub's tool, gh, is signed out of \(host) on the Mac. Run gh auth login there"
    }

    static let fields = "number,state,isDraft,url,headRepositoryOwner,title,headRefOid,baseRefName,mergeable,mergeStateStatus,reviewDecision"

    /// Nil without the tool.
    func run(_ args: [String], timeout: TimeInterval? = nil) -> ComputerShell.Result? {
        guard let tool = tool() else { return nil }
        return ComputerShell.run(tool, args, environment: ComputerShell.environment([
            "HOME": home, "GH_CONFIG_DIR": config, "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
            "GH_TELEMETRY": "false", "DO_NOT_TRACK": "1", "NO_COLOR": "1", "GH_PAGER": "cat", "GIT_TERMINAL_PROMPT": "0",
        ]), limit: 1 << 20, timeout: timeout ?? self.timeout)
    }

    func pull(of b: PullRemote.Branch, in place: PullRemote) -> Result<LinkPull?, PullRequests.Failure> {
        func ask(_ fields: String) -> ComputerShell.Result? {
            run(["pr", "list", "--repo", place.full, "--head=" + b.name, "--state", "all", "--limit", "10", "--json", fields])
        }
        guard var r = ask(Self.fields + ",statusCheckRollup") else { return .failure(.init()) }
        // Some logins may see a pull request and not its checks.
        if !r.ok, !r.timedOut, r.err.contains("not accessible"), let bare = ask(Self.fields) { r = bare }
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
            case "OPEN": return open(o, LinkPull(number: n, state: o["isDraft"] as? Bool == true ? "draft" : "open", url: u))
            case "MERGED": return LinkPull(number: n, state: "merged", url: u, title: title(o))
            case "CLOSED": return LinkPull(number: n, state: "closed", url: u, title: title(o))
            default: return nil
            }
        }
        let live = pulls.filter { ["open", "draft"].contains($0.state) }
        return live + pulls.filter { !live.contains($0) }
    }

    private static func title(_ o: [String: Any]) -> String? {
        (o["title"] as? String).map { PhoneSnapshot.cut(PhoneSnapshot.plain($0), 160) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    static let unsure = "GitHub is still working out whether it can be merged"

    /// How an open one stands. Ready only when GitHub says so in every word it has for it.
    private static func open(_ o: [String: Any], _ bare: LinkPull) -> LinkPull {
        func s(_ k: String) -> String { o[k] as? String ?? "" }
        var p = bare
        p.title = title(o)
        p.checks = (o["statusCheckRollup"] as? [[String: Any]]).map(checks)
        p.failing = (p.checks?.failed ?? 0) > 0
        if isCommit(s("headRefOid")) { p.head = s("headRefOid") }
        // One that would be read as another is not named, and then not merged into either.
        if !s("baseRefName").isEmpty, s("baseRefName").count <= 200, PhoneSnapshot.plain(s("baseRefName")) == s("baseRefName") { p.base = s("baseRefName") }
        let base = p.base ?? "the main branch", how = s("mergeStateStatus")
        if s("mergeable") == "CONFLICTING" || how == "DIRTY" { p.needs = "It has conflicts with \(base)" }
        else if s("reviewDecision") == "CHANGES_REQUESTED" { p.needs = "Somebody asked for changes" }
        else if s("reviewDecision") == "REVIEW_REQUIRED" { p.needs = "It needs a review" }
        else if how == "BEHIND" { p.needs = "It has to catch up with \(base) first" }
        else if how == "BLOCKED" { p.needs = "The rules for \(base) are not met yet" }
        else if s("mergeable") != "MERGEABLE" || how.isEmpty || how == "UNKNOWN" { p.needs = unsure }
        else if p.checks == nil { p.needs = "GitHub does not show its checks to this Mac" }
        else if !["CLEAN", "HAS_HOOKS"].contains(how), p.state != "draft" { p.needs = "Not every check passed" }
        p.ready = p.needs == nil && p.state == "open" && p.head != nil && p.base != nil && p.checks.map { $0.failed == 0 && $0.running == 0 } == true
        return p
    }

    /// A whole commit id, never a flag or a name.
    static func isCommit(_ s: String) -> Bool { [40, 64].contains(s.count) && s.allSatisfy { $0.isASCII && $0.isHexDigit } }

    /// Each check by its last run.
    static func checks(_ all: [[String: Any]]) -> LinkChecks {
        enum How { case good, bad, runs, ended }
        var last: [String: (at: String, how: How, failed: LinkChecks.Failed)] = [:], order: [String] = []
        for c in all {
            func s(_ k: String) -> String { c[k] as? String ?? "" }
            let key = [s("workflowName"), s("name"), s("context")].joined(separator: "\n")
            let word = s("conclusion").isEmpty ? s("state").isEmpty ? s("status") : s("state") : s("conclusion"), how: How
            switch word {
            case "SUCCESS", "NEUTRAL", "SKIPPED": how = .good
            case "FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED": how = .bad
            case "CANCELLED", "STALE": how = .ended
            // Anything else is not over, a word nobody here knows included.
            default: how = .runs
            }
            // One that waits for its turn has begun in the year 1, and is the newest.
            let at = how == .runs && (s("startedAt").isEmpty || s("startedAt").hasPrefix("0001")) ? "9999" : s("startedAt")
            if last[key] == nil { order.append(key) } else if last[key]!.at > at { continue }
            let name = [s("workflowName"), s("name").isEmpty ? s("context") : s("name")].filter { !$0.isEmpty }.joined(separator: ", ")
            last[key] = (at, how, .init(name: PhoneSnapshot.cut(PhoneSnapshot.plain(name), 80), link: link(s("detailsUrl").isEmpty ? s("targetUrl") : s("detailsUrl"))))
        }
        func n(_ h: How) -> Int { last.values.count { $0.how == h } }
        return LinkChecks(total: last.count, running: n(.runs), failed: n(.bad), ended: n(.ended),
                          bad: Array(order.compactMap { last[$0] }.filter { $0.how == .bad }.map(\.failed).prefix(LinkChecks.most)))
    }

    /// A plain web address, or nothing.
    private static func link(_ s: String) -> String? {
        guard s.utf8.count <= 300, s.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && !"<>`~\"'\\".unicodeScalars.contains($0) }),
              let u = URLComponents(string: s), u.scheme == "https", u.host?.isEmpty == false, u.user == nil, u.password == nil else { return nil }
        return s
    }
}
