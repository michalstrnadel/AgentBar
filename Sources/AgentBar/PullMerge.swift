import Foundation

extension PhoneHub.Prefs {
    private static let mergesKey = "phoneAppMerges"
    /// Its own switch in Settings ▸ iPhone App ▸ Advanced. A sandbox under test does not switch it on.
    static var merges: Bool {
        get { enabled && UserDefaults.standard.bool(forKey: mergesKey) }
        set { UserDefaults.standard.set(newValue, forKey: mergesKey) }
    }
}

/// Who can merge as well. Another in the tests.
protocol PullMerger: PullAsker {
    /// "squash", "merge" or "rebase": what the repository allows, its own choice first. Blocking.
    func method(in place: PullRemote) -> String?
    /// Blocking.
    func merge(_ number: Int, in place: PullRemote, method: String, head: String) -> ComputerShell.Result?
}

/// Merges one pull request, on the person's held tap behind Face ID on the paired iPhone, and
/// on nothing else: no link, rule, agent, notification or timer leads here.
///
/// Exactly what they saw, or nothing: the same pull request, last commit and branch it goes
/// into, looked up again now, and GitHub is told that commit too, so one pushed in between is
/// refused there. Never past a rule (`--admin`), never later by itself (`--auto`), and no
/// branch is deleted. The person's own `gh` does it; the phone never holds a token.
final class PullMerge {
    static let shared = PullMerge()

    private let gh: PullMerger
    private let pulls: () -> PullRequests
    private let on: () -> Bool
    private let paused: () -> Bool
    private let record: ([String: Any], String) -> Void
    private var busy = false

    init(gh: PullMerger = GitHubCLI(), pulls: @escaping () -> PullRequests = { .shared }, on: @escaping () -> Bool = { PhoneHub.Prefs.merges },
         paused: @escaping () -> Bool = { PauseSwitch.shared.isPaused }, record: @escaping ([String: Any], String) -> Void = { PhoneHub.record($0, id: $1) }) {
        self.gh = gh; self.pulls = pulls; self.on = on; self.paused = paused; self.record = record
    }

    static let off = "Turn on merging on the Mac: Settings ▸ iPhone App ▸ Advanced"
    static let changed = "It changed since you looked. Look again"

    /// Why not, or nil when it is what was seen and GitHub would take it.
    static func refusal(_ seen: LinkMerge, _ now: LinkPull) -> String? {
        guard now.number == seen.number, now.url == seen.url else { return changed }
        switch now.state {
        case "merged": return "It is merged already"
        case "closed": return "It was closed"
        case "draft": return "It is still a draft"
        case "open": break
        default: return changed
        }
        guard let head = now.head, GitHubCLI.isCommit(head), head == seen.head, let base = now.base, base == seen.base else { return changed }
        guard let c = now.checks else { return "GitHub does not show its checks to this Mac" }
        if c.failed > 0 { return "Its checks fail" }
        if c.running > 0 { return "Its checks still run" }
        return now.ready == true ? nil : now.needs ?? "GitHub does not say that it can be merged"
    }

    /// `done` on the main queue.
    func merge(_ seen: LinkMerge, session: String, among sessions: [Session], id: String, done: @escaping (Bool, String) -> Void) {
        guard on() else { done(false, Self.off); return }
        guard !paused() else { done(false, "Everything is stopped. Resume first"); return }
        guard let s = sessions.first(where: { $0.id == session && $0.entrypoint != "cloud" && !$0.cwd.isEmpty }) else { done(false, "That session has ended"); return }
        guard !busy else { done(false, "One is being merged already"); return }
        busy = true
        func end(_ ok: Bool, _ text: String) { DispatchQueue.main.async { self.busy = false; done(ok, text) } }
        let pulls = pulls()
        pulls.now(s.id, cwd: s.cwd) { [self] heard in
            guard case .pull(let now, let place) = heard else {
                if case .why(let why) = heard { end(false, why) } else { end(false, Self.changed) }
                return
            }
            if let why = Self.refusal(seen, now) { end(false, why); return }
            guard let method = gh.method(in: place) else { end(false, "GitHub did not say how this repository is merged"); return }
            // Switched off or stopped while GitHub was asked.
            guard DispatchQueue.main.sync(execute: { on() && !paused() }) else { end(false, "Stopped before it was merged"); return }
            let r = gh.merge(seen.number, in: place, method: method, head: seen.head)
            // What became of it is GitHub's to say, not the tool's.
            pulls.now(s.id, cwd: s.cwd) { [self] after in
                var state = ""
                if case .pull(let p, _) = after, p.url == seen.url { state = p.state }
                let merged = state == "merged", doubt = r?.timedOut == true || r?.ok == true
                if merged || doubt {
                    record(["kind": "merge", "pull": seen.url, "number": seen.number, "commit": seen.head, "base": seen.base, "method": method,
                            "session": s.id, "top": s.cwd, "outcome": merged ? "merged" : "unknown"], id)
                }
                if merged { end(true, "Merged into \(seen.base)") }
                else if r?.ok == true { end(true, "GitHub took it. It is merged when its turn comes") }
                else if doubt { end(false, "GitHub did not answer in time. Look at it there before you try again") }
                else { end(false, "GitHub refused: " + PhoneSnapshot.cut(SecretMask.mask(PhoneSnapshot.plain(r?.complaint ?? "no reason given")), 200)) }
            }
        }
    }
}

extension GitHubCLI: PullMerger {
    func method(in place: PullRemote) -> String? {
        guard let r = run(["repo", "view", place.full, "--json", "squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed,viewerDefaultMergeMethod"]), r.ok,
              let o = try? JSONSerialization.jsonObject(with: r.out) as? [String: Any] else { return nil }
        let may = [("squash", "squashMergeAllowed"), ("merge", "mergeCommitAllowed"), ("rebase", "rebaseMergeAllowed")].filter { o[$0.1] as? Bool == true }.map(\.0)
        let usual = (o["viewerDefaultMergeMethod"] as? String)?.lowercased() ?? ""
        return may.contains(usual) ? usual : may.first
    }

    func merge(_ number: Int, in place: PullRemote, method: String, head: String) -> ComputerShell.Result? {
        guard number > 0, Self.isCommit(head), ["squash", "merge", "rebase"].contains(method) else { return nil }
        return run(["pr", "merge", "\(number)", "--repo", place.full, "--" + method, "--match-head-commit", head], timeout: 40)
    }
}
