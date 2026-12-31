import Foundation

/// When a failed turn stops being news.
///
/// A row in `error` leads every surface in red, and nothing but its own next turn
/// takes it out of that state. So a session left open after one bad turn kept
/// "failed" on the menu bar for days. Here it goes quiet instead: the row stays and
/// says in grey what happened, and nothing leads with it.
///
/// - A used-up plan limit was never a breakage: quiet from the start.
/// - Any other failure is news for `news`, or until a session is opened in the same
///   folder after it: whoever did that has seen it and moved on.
///
/// Only what is drawn changes. The history, the day and the away report go on
/// counting it as failed (`Session.failed`).
enum OldFailure {
    static let news: TimeInterval = 10 * 60
    static let earlier = "Failed earlier"

    static func settle(_ sessions: [Session], now: TimeInterval = Date().timeIntervalSince1970) -> [Session] {
        sessions.map { s in
            guard s.state == .error, s.hitLimit || now - s.ts >= news || movedOn(from: s, in: sessions) else { return s }
            var q = s
            q.failure = s.label
            q.state = .idle
            q.decayed = true
            if s.hitLimit { q.label = s.label.isEmpty ? "Usage limit reached" : s.label }
            else { q.label = s.label.isEmpty ? earlier : "\(earlier): \(s.label)" }
            return q
        }
    }

    /// `startedAt` and not `ts`: a session that was already at work beside it says
    /// nothing about whether anybody saw the failure.
    private static func movedOn(from s: Session, in all: [Session]) -> Bool {
        s.ts > 0 && !s.cwd.isEmpty && all.contains {
            $0.id != s.id && $0.agentID == s.agentID && $0.cwd == s.cwd && $0.startedAt > s.ts && $0.state != .error
        }
    }
}
