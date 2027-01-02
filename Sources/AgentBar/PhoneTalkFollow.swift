import Foundation

/// Keeps the conversation one phone has open up to date: a look at the transcript every second
/// and a half, which reads only what was added (`TalkWindow`). Ends with the connection.
final class PhoneTalkFollow {
    let session: String
    private let find: () -> Session?
    private let send: (LinkTalk) -> Void
    private let locate: (Session) -> URL?
    /// Whether older pages may be asked for.
    private let older: () -> Bool
    private var timer: Timer?
    private var last: LinkTalk?
    private var busy = false
    private let queue = DispatchQueue(label: "agentbar.phone-talk", qos: .userInitiated)
    // Only on `queue`.
    private var url: URL?
    private var lookedAt = Date.distantPast
    private var window: TalkWindow?

    static func transcript(_ s: Session) -> URL? {
        guard s.agentID == "codex" else { return WeightReader.transcript(sessionId: s.id, cwd: s.cwd) }
        let id = s.id.hasPrefix("codex-") ? String(s.id.dropFirst(6)) : s.id
        return id.isEmpty ? nil : WeightReader.rollout(id: id)
    }

    init(session: String, find: @escaping () -> Session?, locate: @escaping (Session) -> URL? = PhoneTalkFollow.transcript,
         older: @escaping () -> Bool = { PhoneFind.allowed() }, send: @escaping (LinkTalk) -> Void) {
        self.session = session; self.find = find; self.locate = locate; self.older = older; self.send = send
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
                self.tell(lines.map { LinkTalk(session: s.id, lines: $0.lines, earlier: $0.earlier) } ?? PhoneTalk.little(s, why: "Its conversation is not on disk yet"))
            }
        }
    }

    private func tell(_ t: LinkTalk) {
        guard t != last else { return }
        last = t
        send(t)
    }

    private func lines(_ s: Session) -> (lines: [LinkTalk.Line], earlier: UInt64?)? {
        if url == nil || !FileManager.default.fileExists(atPath: url!.path) {
            // Finding a rollout walks a tree of folders.
            guard Date().timeIntervalSince(lookedAt) > 15 else { return nil }
            lookedAt = Date(); window = nil
            url = locate(s)
        }
        guard let url else { return nil }
        // Written anew, it is read anew.
        if window?.grew(url) != true { window = TalkWindow(url, codex: s.agentID == "codex") }
        guard let window else { return nil }
        // Older pages are read like any old conversation, behind the same switch.
        return (window.lines, older() ? window.earlier : nil)
    }
}

/// The end of a conversation that is still being written: read backwards once until enough was
/// said in it, and from then on only what was added. Only on its follower's queue.
final class TalkWindow {
    /// So much said is a page of its own; and how far back it looks for it.
    static let enough = 24, farthest: UInt64 = 24 << 20, step: UInt64 = 1 << 20

    private(set) var lines: [LinkTalk.Line] = []
    /// As `LinkTalk.earlier`.
    private(set) var earlier: UInt64 = 0
    /// Up to here every whole line has been read.
    private var end: UInt64 = 0
    private var commands: Set<String> = []
    private let isCodex: Bool

    init?(_ url: URL, codex: Bool) {
        isCodex = codex
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return nil }
        var rows: [PhoneTalk.Row] = [], said = 0, from = size
        // The last line may be half written.
        var head = Data(), first = true
        while from > 0, said < Self.enough, size - from < Self.farthest {
            let lo = from > Self.step ? from - Self.step : 0
            guard (try? h.seek(toOffset: lo)) != nil, let part = try? h.read(upToCount: Int(from - lo)), !part.isEmpty else { break }
            var d = part + head
            if first {
                guard let nl = d.lastIndex(of: 10) else { head = d; from = lo; continue }
                end = lo + UInt64(nl - d.startIndex) + 1
                d = d[...nl]; first = false
            }
            // What stands before the first line's end began further back.
            var start = d.startIndex, at = lo
            if lo > 0 {
                guard let nl = d.firstIndex(of: 10) else { head = Data(d); from = lo; continue }
                start = nl + 1; at = lo + UInt64(start - d.startIndex)
                head = Data(d[d.startIndex ..< start])
            }
            let new = Self.rows(d[start...], at: at)
            said += new.count { Self.speaks($0) }
            rows = new + rows
            from = lo
        }
        lines = read(rows)
        // In front of the first row that was read whole.
        keep(more: from > 0)
    }

    /// Reads on. False when it is not the file it was.
    func grew(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), size >= end else { return false }
        guard size > end, (try? h.seek(toOffset: end)) != nil, let d = try? h.readToEnd(), let nl = d.lastIndex(of: 10) else { return true }
        let new = read(Self.rows(d[...nl], at: end))
        end += UInt64(nl - d.startIndex) + 1
        guard !new.isEmpty else { return true }
        lines += new
        keep(more: earlier > 0)
        return true
    }

    private func read(_ rows: [PhoneTalk.Row]) -> [LinkTalk.Line] { isCodex ? PhoneTalk.codex(rows) : PhoneTalk.claude(rows, .init(), &commands) }

    private func keep(more: Bool) {
        let all = lines
        lines = PhoneTalk.tail(all)
        let cut = lines.first.map { $0.id != all.first?.id } ?? false
        // A row that was cut in two goes with what is before.
        if cut, let p = lines.first.flatMap(PhoneTalk.place), let i = all.firstIndex(where: { $0.id == lines.first!.id }), i > 0, PhoneTalk.place(all[i - 1]) == p,
           let next = lines.firstIndex(where: { PhoneTalk.place($0) != p }) { lines.removeFirst(next) }
        earlier = more || cut ? lines.first.flatMap(PhoneTalk.place) ?? 0 : 0
    }

    /// Something said, as far as its first bytes tell: what a tool gave back comes as the person's.
    private static func speaks(_ r: PhoneTalk.Row) -> Bool {
        let head = r.text.prefix(4_096)
        return head.contains("\"type\":\"text\"") || head.contains("\"queued_command\"") || head.contains("\"output_text\"") || head.contains("\"input_text\"")
    }

    static func rows(_ d: Data, at from: UInt64) -> [PhoneTalk.Row] {
        var out: [PhoneTalk.Row] = [], start = d.startIndex
        while start < d.endIndex, let nl = d[start...].firstIndex(of: 10) {
            if nl > start, PhoneTalk.counts(d[start ..< nl]) { out.append(.init(at: from + UInt64(start - d.startIndex), text: Substring(String(decoding: d[start ..< nl], as: UTF8.self)))) }
            start = nl + 1
        }
        return out
    }
}
