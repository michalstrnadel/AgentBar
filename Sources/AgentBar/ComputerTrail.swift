import Foundation

/// What was done on one computer: who, what in plain words, when, and a small picture when
/// the screen had changed. In memory, bounded, and gone with the computer. What was typed is
/// never in it, and no picture is taken for it; a later one shows what the screen showed.
/// Main queue only.
final class ComputerTrail {
    static let most = 60, mostFiles = 20
    /// Of one kind by the same hand, this close together, they are one step.
    static let together: TimeInterval = 10
    private static let merging: Set<String> = ["scroll", "type", "key"]

    let computer: String
    private(set) var steps: [LinkStep] = []
    private(set) var files: [LinkHanded] = []
    private(set) var pictures: [Int: Data] = [:]
    private var n = 0

    init(_ computer: String) { self.computer = computer }

    var link: LinkTrail { LinkTrail(computer: computer, steps: steps, files: files) }

    func did(_ kind: LinkStep.Kind, _ what: String, yours: Bool, at ts: Double) {
        if let l = steps.last, Self.merging.contains(l.kind), l.kind == kind.rawValue, l.what == what, l.yours == yours, ts - l.ts < Self.together {
            steps[steps.count - 1].ts = ts
            return
        }
        n += 1
        steps.append(LinkStep(id: n, ts: ts, yours: yours, kind: kind.rawValue, what: PhoneSnapshot.cut(PhoneSnapshot.plain(what), 80), picture: nil))
        while steps.count > Self.most { if let p = steps.removeFirst().picture { pictures[p] = nil } }
    }

    /// The screen after the last step. A second look at the same step takes the first one's place.
    func show(_ jpeg: Data) {
        guard let l = steps.last else { return }
        if let p = l.picture { pictures[p] = nil }
        n += 1
        pictures[n] = jpeg
        steps[steps.count - 1].picture = n
    }

    func handed(_ f: LinkHanded) {
        files.append(f)
        if files.count > Self.mostFiles { files.removeFirst() }
    }

    // MARK: - In words

    /// What a key is called; a letter could be one of a password's.
    static func pressed(_ key: String) -> String {
        let named = ["enter": "Return", "return": "Return", "escape": "Escape", "esc": "Escape", "tab": "Tab", "alt+left": "Back", "alt+right": "Forward", "ctrl+r": "Reload", "f5": "Reload"]
        return named[key.lowercased()].map { "Pressed " + $0 } ?? someKey
    }
    private static let someKey = "Pressed a key"
    /// Letters, in one go or one by one.
    static func isText(_ kind: String, _ what: String) -> Bool { kind == LinkStep.Kind.type.rawValue || what == someKey }

    /// Only whose page it is: an address can hold a key to it.
    static func opened(_ url: String) -> String {
        guard let u = URLComponents(string: url), let h = u.host else { return "Opened a page" }
        return "Opened " + h + (u.port.map { ":\($0)" } ?? "")
    }
}

/// The phones that look at a trail get it now and whenever it moves. Main queue only.
final class ComputerTrails {
    static let shared = ComputerTrails()
    private struct Watch { weak var viewer: ComputerViewer?; var computer: String }
    var trail: (String) -> LinkTrail? = { Computers.shared.one($0)?.trail.link }
    private var watches: [Watch] = []
    private var due: Set<String> = []

    func want(_ id: String?, by v: ComputerViewer) {
        watches.removeAll { $0.viewer == nil || $0.viewer === v }
        guard let id else { return }
        watches.append(Watch(viewer: v, computer: id))
        if let t = trail(id) { v.show(t) }
    }

    /// Several steps a second are one message.
    func moved(_ id: String) {
        guard watches.contains(where: { $0.computer == id }), due.insert(id).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.due.remove(id) != nil, let t = self.trail(id) else { return }
            for w in self.watches where w.computer == id { w.viewer?.show(t) }
        }
    }
}

extension Computers {
    /// Something was done; the screen is looked at once it had time to follow, and once more
    /// for a page that took longer.
    func did(_ one: One, _ kind: LinkStep.Kind, _ what: String, yours: Bool) {
        one.trail.did(kind, what, yours: yours, at: now().timeIntervalSince1970)
        ComputerTrails.shared.moved(one.link.id)
        one.late?.cancel()
        // Nobody needs a picture of what was typed.
        guard !ComputerTrail.isText(kind.rawValue, what) else { return }
        let late = DispatchWorkItem { [weak self, weak one] in if let one { self?.glance(one) } }
        one.late = late
        DispatchQueue.main.asyncAfter(deadline: .now() + settles.late, execute: late)
        guard !one.soon else { return }
        one.soon = true
        DispatchQueue.main.asyncAfter(deadline: .now() + settles.soon) { [weak self, weak one] in
            guard let one else { return }
            one.soon = false
            self?.glance(one)
        }
    }

    private func glance(_ one: One) {
        // Typed since, or right now: the picture would be of that.
        guard one.typing == 0, one.link.state == .ready, let line = one.line, let step = one.trail.steps.last, !ComputerTrail.isText(step.kind, step.what) else { return }
        // One that was not used is not what the next is compared with.
        line.ask("glance", one.dropped ? ["again": true] : [:], wait: 10) { [weak one] r in
            DispatchQueue.main.async {
                // No picture: nothing on the screen has changed.
                guard let one, case .success(let a) = r, let p = a.picture, p.starts(with: [0xFF, 0xD8, 0xFF]), p.count < 400_000 else { return }
                one.dropped = one.typing > 0 || one.trail.steps.last?.id != step.id
                guard !one.dropped else { return }
                one.trail.show(p)
                ComputerTrails.shared.moved(one.link.id)
            }
        }
    }

    /// A file came out: listed for the phone, and found there by its number also after the
    /// computer is gone. Only these, and only until AgentBar quits.
    func handedOut(_ one: One, _ file: URL, bytes: Int) {
        handedCount += 1
        let id = LinkTrail.fileID(one.link.id, handedCount)
        handed.append((id, file))
        if handed.count > 100 { handed.removeFirst() }
        one.trail.handed(LinkHanded(id: id, name: PhoneSnapshot.cut(file.lastPathComponent, 120), bytes: bytes))
        did(one, .get, "Took out " + PhoneSnapshot.cut(file.lastPathComponent, 60), yours: false)
    }

    /// A step's picture or a file that was handed out, by the id the phone was given. The id
    /// picks from memory and never becomes a path.
    func pieces(of id: String, done: @escaping ([LinkPicture]) -> Void) {
        func no(_ why: String) { done([LinkPicture(id: String(id.prefix(64)), chunk: nil, done: true, error: why)]) }
        if let u = handed.first(where: { $0.id == id })?.file {
            DispatchQueue.global(qos: .userInitiated).async {
                let d = OwnFile.read(u, limit: LinkHanded.most)
                DispatchQueue.main.async { d.map { $0.isEmpty ? no("That file is empty") : done(ShowStore.pieces(id, $0)) } ?? no("That file is not on the Mac any more, or is too large") }
            }
            return
        }
        for one in all {
            if let p = one.trail.pictures.first(where: { LinkTrail.pictureID(one.link.id, $0.key) == id })?.value { done(ShowStore.pieces(id, p)); return }
        }
        no("That is gone")
    }
}
