import Foundation

/// Somebody looking at a computer's screen.
protocol ComputerViewer: AnyObject {
    func send(_ m: MacMessage)
    /// The newest trail; one that has not left yet is replaced.
    func show(_ t: LinkTrail)
}
extension ComputerViewer { func show(_ t: LinkTrail) { send(.trail(t)) } }

/// The pictures of a screen, only while it is looked at and only when it changed. One
/// picture is on its way at a time: the next waits until the phone says it has seen the
/// last, so a slow road gets fewer and smaller ones instead of a queue of old ones.
/// Main queue only.
final class ComputerLooks {
    static let shared = ComputerLooks()
    static let apart: TimeInterval = 0.1
    static let chunk = 48 * 1024

    /// How large and how good, by how long the last ones took to be seen.
    struct Pace: Equatable {
        static let steps: [(width: Int, quality: Int)] = [(1280, 72), (960, 62), (640, 52)]
        private(set) var step = 0
        private var quick = 0
        mutating func took(_ s: TimeInterval) {
            if s > 0.9 { step = min(step + 2, Self.steps.count - 1); quick = 0 }
            else if s > 0.35 { step = min(step + 1, Self.steps.count - 1); quick = 0 }
            else if s < 0.15 { quick += 1; if quick >= 4, step > 0 { step -= 1; quick = 0 } }
            else { quick = 0 }
        }
    }

    private final class Look {
        weak var viewer: ComputerViewer?
        let computer: String
        var fresh = true       // has seen nothing yet
        var waits: (seq: Int, since: Date)?
        var pace = Pace()
        init(_ v: ComputerViewer, _ c: String) { viewer = v; computer = c }
    }

    var line: (String) -> ComputerLine? = { id in
        Computers.shared.one(id).flatMap { $0.link.state == .ready ? $0.line : nil }
    }
    var opened: (String) -> Void = { id in Computers.shared.one(id).map(Computers.shared.use) }
    private var looks: [Look] = []
    private var asked: [String: Int] = [:]
    private var last: [String: Date] = [:]
    private var seq = 0

    func want(_ id: String?, by v: ComputerViewer) {
        let had = looks.first { $0.viewer === v }?.computer
        looks.removeAll { $0.viewer === v || $0.viewer == nil }
        if let id { looks.append(Look(v, id)); opened(id); asked[id] = nil; pump(id) }
        if let had, had != id, !looks.contains(where: { $0.computer == had }) { hush(had) }
    }

    func seen(_ id: String, _ n: Int, by v: ComputerViewer) {
        guard let l = looks.first(where: { $0.viewer === v && $0.computer == id }), let w = l.waits, w.seq == n else { return }
        l.pace.took(Date().timeIntervalSince(w.since))
        l.waits = nil
        pump(id)
    }

    /// The computer is going.
    func over(_ id: String) { looks.removeAll { $0.computer == id }; asked[id] = nil; last[id] = nil }

    private func hush(_ id: String) { asked[id] = nil; last[id] = nil; line(id)?.tell("hush", [:]) }

    private func pump(_ id: String) {
        looks.removeAll { $0.viewer == nil }
        let here = looks.filter { $0.computer == id }
        guard !here.isEmpty else { hush(id); return }
        guard asked[id] == nil, let line = line(id) else { return }
        let ready = here.filter { $0.waits == nil }
        guard !ready.isEmpty else { return }
        seq += 1
        let n = seq
        asked[id] = n
        let fresh = ready.contains(where: \.fresh)
        let wait = fresh ? 0 : max(0, Self.apart - Date().timeIntervalSince(last[id] ?? .distantPast))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.asked[id] == n else { return }
            let step = Pace.steps[ready.map(\.pace.step).max() ?? 0]
            line.ask("look", ["width": step.width, "quality": step.quality, "now": fresh], wait: .infinity) { r in
                DispatchQueue.main.async {
                    guard self.asked[id] == n else { return }
                    self.asked[id] = nil
                    guard case .success(let a) = r, let p = a.picture, p.starts(with: [0xFF, 0xD8, 0xFF]) else { return }
                    self.last[id] = Date()
                    self.show(p, id, n)
                    self.pump(id)
                }
            }
        }
    }

    private func show(_ jpeg: Data, _ id: String, _ n: Int) {
        let pieces = Self.pieces(jpeg, id, n)
        for l in looks where l.computer == id && l.waits == nil {
            l.fresh = false
            l.waits = (n, Date())
            for p in pieces { l.viewer?.send(.frame(p)) }
        }
    }

    static func pieces(_ d: Data, _ id: String, _ n: Int) -> [LinkFrame] {
        stride(from: 0, to: d.count, by: chunk).map {
            LinkFrame(computer: id, seq: n, chunk: Data(d[(d.startIndex + $0)..<min(d.startIndex + $0 + chunk, d.endIndex)]), last: $0 + chunk >= d.count)
        }
    }
}
