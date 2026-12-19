import Foundation

/// Which running sessions the launcher offers to jump to, for what has been typed.
///
/// No prefix and no mode: the same line that would start a task filters the live
/// sessions as it is typed, by project, agent, branch and the last prompt. Every
/// word typed has to match one of them; the better the field it matched, the higher
/// the session. With nothing typed, the sessions waiting on you come first, then
/// the ones working, newest first — the order the island uses.
///
/// Matching decides what is listed, never what Return does: Return starts the task
/// unless a session was picked with the arrow keys (`LauncherPanel`), so a prompt
/// that happens to mention a project never turns into a jump.
enum SessionSwitch {
    struct Candidate: Equatable {
        let id: String
        let project: String
        let agent: String
        let branch: String
        let prompt: String
        /// `Session.priority`: waiting on you > working > finished.
        let priority: Int
        let ts: TimeInterval

        init(id: String, project: String, agent: String, branch: String = "",
             prompt: String = "", priority: Int = 0, ts: TimeInterval = 0) {
            self.id = id; self.project = project; self.agent = agent; self.branch = branch
            self.prompt = prompt; self.priority = priority; self.ts = ts
        }

        /// `branch` is read from disk, so the caller reads it once and hands it in.
        init(_ s: Session, branch: String?) {
            self.init(id: s.id, project: s.project.isEmpty ? (s.cwd as NSString).lastPathComponent : s.project,
                      agent: s.agent.name, branch: branch ?? "", prompt: s.prompt,
                      priority: s.priority, ts: s.ts)
        }
    }

    static let limit = 6

    /// The sessions to list, best first, at most `limit`.
    static func filter(_ candidates: [Candidate], query: String, limit: Int = limit) -> [Candidate] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        let scored = candidates.compactMap { c in score(c, words).map { (c, $0) } }
        return scored.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.priority != b.0.priority { return a.0.priority > b.0.priority }
            return a.0.ts > b.0.ts
        }.prefix(limit).map(\.0)
    }

    /// Nil when some word matches nothing. A word counts once, for the best field
    /// it is in: the project's start, the project, the branch or the agent, then
    /// the prompt.
    static func score(_ c: Candidate, _ words: [String]) -> Int? {
        let project = fold(c.project), branch = fold(c.branch), agent = fold(c.agent), prompt = fold(c.prompt)
        var total = 0
        for w in words {
            let best: Int
            if project.hasPrefix(w) { best = 40 }
            else if project.contains(w) { best = 30 }
            else if branch.contains(w) || agent.hasPrefix(w) { best = 20 }
            else if agent.contains(w) { best = 15 }
            else if prompt.contains(w) { best = 10 }
            else { return nil }
            total += best
        }
        return total
    }

    /// Case and accents do not matter: "cafe" finds "Café".
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The selection after an arrow key: `nil` is the field itself (a new task),
    /// `0..<count` a listed session. Down from the field enters the list, up from
    /// its top leaves it, and it never wraps past either end.
    static func step(_ selected: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let next = (selected ?? -1) + delta
        if next < 0 { return nil }
        return min(next, count - 1)
    }
}
