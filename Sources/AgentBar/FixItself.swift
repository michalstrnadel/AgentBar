import Foundation

/// "Fix failing checks by itself": the one prompt AgentBar writes and sends without a tap, and only
/// because the person switched it on for that session, on their iPhone, behind Face ID.
///
/// - Off for every session until then. Kept in memory only, so no file, link, rule or agent
///   can switch it on, and it is off again when AgentBar starts, the session ends or is
///   stopped, or prompts from the iPhone are switched off.
/// - At most three times for one pull request and never twice for one commit, whoever asked
///   first. Counted from the ledger, so switching it off and on does not begin anew.
/// - Written down before it is sent. What cannot be written down is not sent.
/// - Only to a session whose turn is over, once every check has ended, with what GitHub said
///   that very moment. Never while everything is stopped.
///
/// What it says is `FixChecks.words`, nothing else. Main queue, but for `past` and `write`.
final class FixItself {
    static let shared = FixItself()
    static let most = 3

    struct Try: Equatable { var commit: String; var itself: Bool }

    /// What it asks of the rest of the app; another one in the tests.
    struct World {
        var sessions: () -> [Session] = { PhoneHub.shared.sessions() }
        var pulls: () -> PullRequests = { .shared }
        var prompts: () -> Bool = { PhoneHub.Prefs.prompts }
        var paused: () -> Bool = { PauseSwitch.shared.isPaused }
        var block: (Session) -> String? = { PhonePrompts.block(for: $0) }
        var sending: (String) -> Bool = { PhonePrompts.sending.contains($0) }
        var stopped: (String) -> Bool = { StopOne.read($0) != nil }
        var send: (_ text: String, _ session: String, _ id: String, _ done: @escaping (Bool) -> Void) -> Void = { PhonePrompts.send($0, to: $1, id: $2, done: $3) }
        /// Both may block, so never on the main queue.
        var past: () -> [String: [Try]] = { FixItself.past(DecisionLedger.events()) }
        var write: (_ fact: [String: Any], _ id: String) -> Bool = { f, id in EventsIngest.row(f, id: id).map { DecisionLedger.append([$0]) } ?? false }
    }

    private let world: World
    private(set) var on: Set<String> = []
    /// By the pull request's address.
    private var tries: [String: [Try]] = [:]
    private var notes: [String: String] = [:]
    private var firing: Set<String> = []
    private var loaded = false
    private var timer: Timer?

    init(world: World = World()) {
        self.world = world
        // At once, not at the next look: a stop is lifted by the person's next words.
        NotificationCenter.default.addObserver(forName: StopOne.didChange, object: nil, queue: .main) { [weak self] _ in self?.sift() }
    }

    // MARK: - The switch

    func set(_ want: Bool, _ id: String, among sessions: [Session], via: String = "phone", done: @escaping (Bool, String) -> Void) {
        guard want else {
            let s = sessions.first { $0.id == id }
            if on.contains(id) { off(id, s, via: via) }
            done(true, "It waits for you again"); return
        }
        guard world.prompts() else { done(false, DeskHub.notAllowed); return }
        guard let s = sessions.first(where: { $0.id == id }) else { done(false, "That session has ended"); return }
        if let why = world.block(s) { done(false, why); return }
        guard !world.stopped(id) else { done(false, "This session is stopped. Write to it first"); return }
        guard world.pulls().pull(for: s)?.isOpen == true else { done(false, "There is no open pull request here"); return }
        load()
        on.insert(id); notes[id] = nil
        log(s, "on", via)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
            timer?.tolerance = 3
        }
        done(true, "\(s.agent.name) fixes failing checks by itself, \(Self.most) times at most")
        tick()
    }

    private func off(_ id: String, _ s: Session?, note: String? = nil, via: String = "auto") {
        on.remove(id); notes[id] = note
        if let s { log(s, "off", via) }
        if on.isEmpty { timer?.invalidate(); timer = nil }
        PhoneHub.shared.changed()
    }

    private func log(_ s: Session, _ change: String, _ via: String) {
        let row: [String: Any] = ["kind": "fix", "change": change, "session": s.id, "agent": s.agent.name, "top": s.cwd,
                                  "via": via, "ts": Date().timeIntervalSince1970 * 1000]
        DispatchQueue.global(qos: .utility).async { [world] in _ = world.write(row, "event:fix-" + UUID().uuidString) }
    }

    /// Only those it may stay on for.
    private func sift() {
        let all = world.sessions(), allowed = world.prompts()
        for id in on {
            let s = all.first { $0.id == id }
            if s == nil || !allowed || world.stopped(id) { off(id, s) }
        }
    }

    // MARK: - Looking

    /// Every few seconds while it is on anywhere. Internal for the tests.
    func tick() {
        sift()
        guard !on.isEmpty, !world.paused() else { return }
        let quiet = world.sessions().filter { on.contains($0.id) && Self.isQuiet($0) }
        guard !quiet.isEmpty else { return }
        let pulls = world.pulls()
        pulls.look(quiet)
        for s in quiet { if let p = pulls.pull(for: s) { consider(p, s) } }
    }

    private func consider(_ p: LinkPull, _ s: Session) {
        guard loaded, let head = Self.failed(p) else { return }
        let known = tries[p.url] ?? []
        guard !known.contains(where: { $0.commit == head }) else { return }
        guard Self.count(known) < Self.most else { off(s.id, s, note: Self.enough); return }
        fire(s, p.url)
    }
    static let enough = "It tried \(most) times, and the checks still fail"

    /// Its turn is over, by its own word.
    static func isQuiet(_ s: Session) -> Bool { (s.state == .done || s.state == .idle) && !s.decayed }
    /// The commit whose checks have all ended, some of them badly.
    static func failed(_ p: LinkPull) -> String? {
        guard p.isOpen, let c = p.checks, c.failed > 0, c.running == 0, let h = p.head, GitHubCLI.isCommit(h) else { return nil }
        return h
    }
    static func count(_ t: [Try]) -> Int { Set(t.filter(\.itself).map(\.commit)).count }

    // MARK: - Asking

    /// GitHub once more, then the record, then the prompt; and between each of them whether it
    /// still may.
    private func fire(_ s: Session, _ url: String) {
        guard firing.insert(url).inserted else { return }
        let over = { [weak self] in _ = self?.firing.remove(url) }
        world.pulls().now(s.id, cwd: s.cwd) { [weak self] heard in
            guard let self, case .pull(let p, _) = heard, p.url == url, let head = Self.failed(p), let text = FixChecks.words(p) else { DispatchQueue.main.async { over() }; return }
            let past = self.world.past()[url] ?? []
            DispatchQueue.main.async {
                self.keep(past, url)
                let known = self.tries[url] ?? []
                guard self.may(s.id), !known.contains(where: { $0.commit == head }), Self.count(known) < Self.most else { over(); return }
                let row = FixChecks.fact(p, s, itself: true), id = UUID().uuidString
                DispatchQueue.global(qos: .utility).async {
                    let written = self.world.write(row, "event:auto-" + id)
                    DispatchQueue.main.async {
                        defer { over() }
                        guard written else { self.off(s.id, s, note: "It could not be written down, so it was not sent"); return }
                        // It counts from here, whatever becomes of it.
                        self.asked(p, by: s, itself: true)
                        guard self.may(s.id) else { return }
                        self.world.send(text, s.id, id) { [weak self] taken in
                            if !taken { self?.notes[s.id] = "The last request did not get to it"; PhoneHub.shared.changed() }
                        }
                    }
                }
            }
        }
    }

    private func may(_ id: String) -> Bool {
        guard on.contains(id), world.prompts(), !world.stopped(id), let s = world.sessions().first(where: { $0.id == id }) else { return false }
        return Self.isQuiet(s) && FixChecks.why(not: s, world) == nil
    }

    /// Remembers that an agent was told about this commit.
    func asked(_ p: LinkPull, by s: Session, itself: Bool) {
        keep([Try(commit: p.head ?? "", itself: itself)], p.url)
        notes[s.id] = nil
        PhoneHub.shared.changed()
    }
    private func keep(_ t: [Try], _ url: String) { for x in t where !(tries[url] ?? []).contains(x) { tries[url, default: []].append(x) } }

    /// What the ledger still knows, once.
    private func load() {
        guard !loaded else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let past = self?.world.past() else { return }
            DispatchQueue.main.async {
                guard let self, !self.loaded else { return }
                self.loaded = true
                for (url, t) in past { self.keep(t, url) }
                PhoneHub.shared.changed()
                self.tick()
            }
        }
    }
    static func past(_ rows: [DecisionLedger.Record]) -> [String: [Try]] {
        var out: [String: [Try]] = [:]
        for r in rows where r.event == "fix" {
            guard let d = (try? JSONSerialization.jsonObject(with: Data(r.detail.utf8))) as? [String: Any], d["change"] as? String == "asked",
                  let url = d["pull"] as? String, let c = d["commit"] as? String else { continue }
            out[url, default: []].append(Try(commit: c, itself: d["itself"] as? Bool ?? true))
        }
        return out
    }

    // MARK: - For the phone

    func link(for s: Session, _ p: LinkPull) -> LinkFix? {
        guard world.prompts(), on.contains(s.id) || world.block(s) == nil else { return nil }
        load()
        let t = tries[p.url] ?? []
        return LinkFix(asked: p.head.map { h in t.contains { $0.commit == h } } ?? false, itself: on.contains(s.id), tries: Self.count(t), most: Self.most, note: notes[s.id])
    }
}
