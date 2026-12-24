import Foundation

/// Keeps the conversation one phone has open up to date: a look at the transcript's
/// size every second and a half, a read only when it changed. Ends with the connection.
final class PhoneTalkFollow {
    let session: String
    private let find: () -> Session?
    private let send: (LinkTalk) -> Void
    private let locate: (Session) -> URL?
    private var timer: Timer?
    private var last: LinkTalk?
    private var busy = false
    private let queue = DispatchQueue(label: "agentbar.phone-talk", qos: .userInitiated)
    // Only on `queue`.
    private var url: URL?
    private var lookedAt = Date.distantPast
    private var size: UInt64?
    private var read: [LinkTalk.Line] = []

    static func transcript(_ s: Session) -> URL? {
        guard s.agentID == "codex" else { return WeightReader.transcript(sessionId: s.id, cwd: s.cwd) }
        let id = s.id.hasPrefix("codex-") ? String(s.id.dropFirst(6)) : s.id
        return id.isEmpty ? nil : WeightReader.rollout(id: id)
    }

    init(session: String, find: @escaping () -> Session?, locate: @escaping (Session) -> URL? = PhoneTalkFollow.transcript,
         send: @escaping (LinkTalk) -> Void) {
        self.session = session; self.find = find; self.locate = locate; self.send = send
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.look() }
        look()
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func look() {
        guard !busy else { return }
        guard let s = find() else {
            // It ended while being read: what was said stays on the phone.
            if last == nil { tell(LinkTalk(session: session, missing: "That session has ended")) }
            return
        }
        if s.entrypoint == "cloud" { tell(PhoneTalk.little(s, why: "It runs in the cloud, so AgentBar can show only its last words")); return }
        guard s.agentID == "claude" || s.agentID == "codex" else {
            tell(PhoneTalk.little(s, why: "AgentBar can show only \(s.agent.name)'s last words")); return
        }
        busy = true
        queue.async { [weak self] in
            guard let self else { return }
            let lines = self.lines(s)
            DispatchQueue.main.async {
                self.busy = false
                guard self.timer != nil else { return }
                self.tell(lines.map { LinkTalk(session: s.id, lines: $0) } ?? PhoneTalk.little(s, why: "Its conversation is not on disk yet"))
            }
        }
    }

    private func tell(_ t: LinkTalk) {
        guard t != last else { return }
        last = t
        send(t)
    }

    private func lines(_ s: Session) -> [LinkTalk.Line]? {
        if url == nil || !FileManager.default.fileExists(atPath: url!.path) {
            // Finding a rollout walks a tree of folders.
            guard Date().timeIntervalSince(lookedAt) > 15 else { return nil }
            lookedAt = Date(); size = nil
            url = locate(s)
        }
        guard let url, let now = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64 else { return nil }
        if now == size { return read }
        size = now
        // One huge result can fill a small window, so look further back when little came.
        for bytes in [384 * 1024, 4 * 1024 * 1024] {
            let rows = PhoneTalk.rows(url, bytes: bytes)
            read = PhoneTalk.tail(s.agentID == "claude" ? PhoneTalk.claude(rows) : PhoneTalk.codex(rows))
            if read.count >= 20 || now <= UInt64(bytes) { break }
        }
        return read
    }
}
