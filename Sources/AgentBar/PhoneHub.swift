import Cocoa
import CryptoKit
import Network

/// The Mac's end of the iPhone app (`PhoneLink/`): lets a paired phone see the
/// sessions and do what a person at this Mac could.
///
/// - **Off by default, and off means closed.** No listener, no advertisement, no relay
///   connection until Settings ▸ iPhone App switches it on.
/// - **A phone is paired in front of this Mac.** It scans a code shown for two minutes,
///   and a click here confirms the six digits both screens show.
/// - **What lets something happen is signed** by a key the phone's Face ID guards, for
///   this connection only: allow, answer, resume, rewind, prompt. What stops something
///   is not: deny, Stop. The cup is neither, and never the closed-lid mode.
/// - **Every command is checked again here,** against the request as it is now.
///
/// Someone who is not looking gets notifications (`PhonePush`), a conversation is
/// followed by `PhoneTalkFollow`, and a new task starts through `PhoneStart`.
///
/// It answers through the seams every surface uses, with `via: "phone"` in the ledger.
/// Main queue only.
final class PhoneHub {
    static let shared = PhoneHub()

    enum Prefs {
        /// A sandbox under test (`startTestOffer`). Never written down.
        fileprivate(set) static var testing = false
        static var testRelay = ""
        static var enabled: Bool {
            get { testing || UserDefaults.standard.bool(forKey: "phoneAppEnabled") }
            set { UserDefaults.standard.set(newValue, forKey: "phoneAppEnabled") }
        }
        static var prompts: Bool {
            get { testing || (enabled && UserDefaults.standard.bool(forKey: "phoneAppPrompts")) }
            set { UserDefaults.standard.set(newValue, forKey: "phoneAppPrompts") }
        }
        /// Nil until somebody has decided. Pairing decides it, with the switch in sight; for
        /// a phone paired before there was one it stays off until it is switched on.
        static var anywhere: Bool? {
            get { testing ? false : UserDefaults.standard.object(forKey: "phoneAppAnywhere") as? Bool }
            set { UserDefaults.standard.set(newValue, forKey: "phoneAppAnywhere") }
        }
        static var relay: String {
            get { testing ? testRelay : UserDefaults.standard.string(forKey: "phoneAppRelay") ?? "" }
            set { UserDefaults.standard.set(newValue, forKey: "phoneAppRelay") }
        }
    }

    var requests: () -> [ApprovalRequest] = { [] }
    var sessions: () -> [Session] = { [] }
    /// The Settings page redraws.
    var onChange: (() -> Void)?
    let pairings: PhonePairings
    /// Notifications to the phones that are not looking.
    let push: PhonePush
    /// Away from home: the mailbox, and the fast line a phone can ask for through it.
    let mail: PhoneMail
    let live: PhoneLive

    private(set) var offer: LinkOffer?
    private var offerTimer: Timer?
    private var listener: NWListener?
    private(set) var problem: String?
    private var peers: [Peer] = []
    private var relays: [String: RelayPipe] = [:]
    private var relayTries = 0
    private var pending: DispatchWorkItem?
    /// Only while a phone is connected.
    private var heartbeat: Timer?
    private var pushedAt = -Double.infinity
    private var port: UInt16

    /// Strangers may hold this many connections open between them, briefly.
    private static let strangers = 8

    init(pairings: PhonePairings = .shared, port: UInt16 = LinkProtocol.port) {
        self.pairings = pairings
        push = PhonePush(pairings: pairings)
        mail = PhoneMail(keeps: pairings === PhonePairings.shared)
        live = PhoneLive()
        self.port = AgentBarHome.isSandbox ? port + 1 : port
    }

    var connected: Set<String> { Set(peers.compactMap { $0.phone?.id }) }
    static var serviceName: String { (Host.current().localizedName ?? "Mac") + (AgentBarHome.isSandbox ? " (sandbox)" : "") }

    func start() {
        NotificationCenter.default.addObserver(forName: PauseSwitch.didChange, object: nil, queue: .main) { [weak self] _ in self?.changed() }
        push.sessions = { [weak self] in self?.sessions() ?? [] }
        push.requests = { [weak self] in self?.requests() ?? [] }
        push.isLive = { [weak self] in self?.connected.contains($0) ?? false }
        push.onChange = { [weak self] in self?.changed(); self?.onChange?() }
        push.onTold = { [weak self] in self?.mail.expects($0) }
        push.start()
        ShowStore.shared.onShown = { [weak self] in self?.push.shown($0) }
        mail.adopt = { [weak self] in self?.adopt($0, for: $1, begun: $2) }
        mail.isNear = { [weak self] id in self?.peers.contains { $0.phone?.id == id && !$0.isByMail } ?? false }
        mail.onChange = { [weak self] in self?.changed(); self?.onChange?() }
        live.adopt = { [weak self] in self?.adopt($0, for: $1) }
        live.isThere = { [weak self] id in self?.peers.contains { $0.phone?.id == id && $0.pipe is SocketPipe } ?? false }
        live.record = { what in Self.record(["kind": "line", "change": what], id: UUID().uuidString, via: "app") }
        live.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.mail.lookNow() }
        apply()
        if Prefs.enabled { pairings.noteAny() }
        if AgentBarHome.isSandbox, ProcessInfo.processInfo.environment["AGENTBAR_PHONE_TEST"] == "1" { startTestOffer() }
    }

    /// After a preference changed.
    func apply() {
        // Only when it changes: somebody who never switched this on gets no file for it.
        if ModBandPrefs.isOn(ModBandPrefs.promptsKey) != Prefs.prompts { try? ModBandPrefs.set(Prefs.prompts, key: ModBandPrefs.promptsKey) }
        if Prefs.enabled {
            if push.route.key == nil { push.route.use(ApplePushKey.load()) }
            if listener == nil { listen() }
            syncRelays()
            MacCourse.shared.start()
        } else {
            live.stopAll()
            cancelOffer()
            listener?.cancel(); listener = nil
            MacCourse.shared.stop()
            relays.values.forEach { $0.close() }; relays = [:]
            peers.forEach { $0.pipe.close() }
        }
        syncMail()
        push.settingsChanged()
        changed()
        onChange?()
    }

    /// Whether this Mac is to be reached from anywhere, and was built to be.
    var isAnywhere: Bool { Prefs.enabled && Prefs.anywhere == true && mail.present() }

    /// What pairing will switch on: said on the page and in the question before it is.
    var offersAnywhere: Bool { mail.present() && (Prefs.anywhere ?? !UserDefaults.standard.bool(forKey: PhonePairings.someKey)) }

    /// Off takes the mailboxes away, not only this Mac from them.
    fileprivate func syncMail() {
        mail.sync(isAnywhere ? pairings.all : [])
        guard isAnywhere else { live.stopAll(); return }
        // So that iCloud can say that something came. It shows nothing and asks nobody.
        if !AgentBarHome.isSandbox { NSApplication.shared.registerForRemoteNotifications() }
    }

    // MARK: - Listening

    private func listen() {
        problem = nil
        guard let l = try? NWListener(using: TCPPipe.parameters(), on: NWEndpoint.Port(rawValue: port) ?? .any) else {
            problem = "Port \(port) could not be opened."; return
        }
        l.service = NWListener.Service(name: Self.serviceName, type: LinkProtocol.bonjourType)
        l.newConnectionHandler = { [weak self] c in
            guard let self else { c.cancel(); return }
            var from = ""
            if case .hostPort(let h, _) = c.endpoint { from = "\(h)" }
            // A crowd of strangers must not keep the paired phone, and its Stop, out:
            // a few per address, and the oldest gives way.
            let waiting = self.peers.filter { $0.isStranger }
            guard waiting.filter({ $0.from == from }).count < 4 else { c.cancel(); return }
            if waiting.count >= Self.strangers { waiting.first?.pipe.close() }
            self.adopt(TCPPipe(c), from: from)
        }
        l.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .ready: self.problem = nil
            case .waiting(let e): self.problem = "Waiting for the network: \(e.localizedDescription)"
            case .failed(let e):
                self.problem = e.localizedDescription
                self.listener = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    if Prefs.enabled, self?.listener == nil { self?.listen() }
                }
            default: break
            }
            self.onChange?()
        }
        listener = l
        l.start(queue: .main)
    }

    /// With a relay set, this Mac waits in each paired phone's room.
    fileprivate func syncRelays() {
        let server = Prefs.relay
        guard Prefs.enabled, !server.isEmpty else {
            relays.values.forEach { $0.close() }; relays = [:]; return
        }
        for p in pairings.all where relays[p.id] == nil {
            guard let pipe = RelayPipe(server: server, room: LinkRoom.id(pairing: p.key), role: "mac") else { continue }
            relays[p.id] = pipe
            adopt(pipe, fromRelay: p.id)
        }
    }

    /// Changing the relay's address closes the old rooms first.
    func setRelay(_ server: String) {
        Prefs.relay = server
        relays.values.forEach { $0.close() }; relays = [:]
        apply()
    }

    /// Internal for the tests, which bring a pipe of their own. `only`: opened for this
    /// phone and good for no other, nor for pairing; `begun`: with this half of the handshake.
    func adopt(_ pipe: LinkPipe, fromRelay: String? = nil, from: String = "", for only: String? = nil, begun: PhoneMail.Prepared? = nil) {
        let peer = Peer(pipe: pipe, hub: self)
        peer.from = from
        peer.only = only
        peer.begun = begun
        let joined = Date()
        peers.append(peer)
        pipe.onFrame = { [weak peer] f in peer?.frame(f) }
        pipe.onDrain = { [weak peer] in
            // What waits on the person first.
            peer?.post.drained()
            peer?.pictures.drained()
            peer?.documents.drained()
        }
        pipe.onClose = { [weak self, weak peer, weak pipe] _ in
            guard let self else { return }
            self.peers.removeAll { $0 === peer }
            if let peer { PhoneCockpit.left(peer); PhoneFind.left(peer) }
            peer?.follow(nil)
            self.beat()
            self.push.changed()
            if let only, pipe is SocketPipe { self.live.left(only, proved: peer?.phone != nil) }
            if let id = fromRelay, self.relays[id] === pipe {
                self.relays[id] = nil
                // Soon after a visit, slower and slower while the relay does not answer.
                self.relayTries = Date().timeIntervalSince(joined) > 20 ? 0 : min(self.relayTries + 1, 5)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2 * pow(2, Double(self.relayTries))) { [weak self] in self?.syncRelays() }
            }
            self.onChange?()
        }
        // Through the mailbox nobody comes who has not opened its lock.
        if fromRelay == nil, !peer.isByMail { peer.expectHello(within: only == nil ? 6 : 15) }
        pipe.start()
    }

    // MARK: - Pairing

    func makeOffer() {
        guard Prefs.enabled else { return }
        cancelOffer()
        offer = LinkOffer.make(service: Self.serviceName, hosts: Self.reachableHosts(local: true))
        offerTimer = Timer.scheduledTimer(withTimeInterval: LinkOffer.lifetime, repeats: false) { [weak self] _ in self?.cancelOffer() }
        onChange?()
    }

    func cancelOffer() {
        offerTimer?.invalidate(); offerTimer = nil
        guard offer != nil else { return }
        offer = nil
        onChange?()
    }

    /// The one use of an offer: taken the moment a phone proves it read the code.
    fileprivate func takeOffer(_ id: String) -> LinkOffer? {
        guard let o = offer, o.id == id else { return nil }
        cancelOffer()
        return o
    }

    /// Asked in front of the person. Replaced in tests.
    var confirm: (_ name: String, _ code: String, _ done: @escaping (Bool) -> Void) -> Void = { name, code, done in
        // From the run loop, not from inside this main-queue block: a modal alert here
        // would hold up everything else the main queue does until it is answered.
        RunLoop.main.perform {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Pair with “\(name)”?"
        a.informativeText = "The iPhone should show the same number: \(code.prefix(3)) \(code.suffix(3)). "
            + "It will see your sessions, and can stop, answer and rewind them."
            + (PhoneHub.shared.offersAnywhere ? " It reaches this Mac from anywhere, through your own iCloud." : "")
        a.addButton(withTitle: "Pair")
        a.addButton(withTitle: "Cancel")
        done(a.runModal() == .alertFirstButtonReturn)
        }
    }

    /// False when the Keychain would not let go of it: then it is still trusted, and
    /// the page says so.
    @discardableResult
    func unpair(_ id: String) -> Bool {
        let ok = pairings.remove(id)
        push.forget(id)
        disconnect(id)
        // Its mailbox goes with everything in it.
        syncMail()
        // Whoever has that phone may have the links it made.
        PageShare.shared.endAll("an iPhone was removed")
        onChange?()
        return ok
    }

    /// Every connection made with this phone's key, also one still shaking hands.
    fileprivate func disconnect(_ id: String) {
        let old = relays.removeValue(forKey: id)
        old?.close()
        live.stop(id)
        peers.filter { $0.belongs(to: id) }.forEach { $0.pipe.close() }
    }

    /// A sandbox under test writes its code where the test can read it, and says yes to
    /// it. Never outside a sandbox (`AGENTBAR_HOME`), whose pairings are its own.
    private func startTestOffer() {
        Prefs.testing = true
        confirm = { _, _, done in done(true) }
        // No terminal opens: what one would have been handed is written down instead.
        PhoneStart.shared.hand = { argv, cwd, _ in
            try? LinkProtocol.encode([cwd] + argv).write(to: AgentBarHome.url("test-started.json"), options: .atomic)
            return .success(", in nothing at all")
        }
        push.isAway = { true }
        apply()
        makeOffer()
        offerTimer?.invalidate()
        try? offer?.text.write(to: AgentBarHome.url("test-offer.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: - The snapshot out

    /// At most this often, however much happens.
    static let apart = 0.25

    /// Something a phone shows may have moved. Coalesced; nothing is built with no
    /// phone connected. The first after a quiet moment goes almost at once: it may be a
    /// request somebody is waiting for.
    func changed() {
        push.changed()
        guard pending == nil, peers.contains(where: { $0.phone != nil }) else { return }
        let w = DispatchWorkItem { [weak self] in self?.pending = nil; self?.push(force: false) }
        pending = w
        let rest = pushedAt + Self.apart - ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + min(Self.apart, max(0.03, rest)), execute: w)
    }

    /// A phone hears from this Mac now and then also when nothing moves. Without one there
    /// is no timer.
    fileprivate func beat() {
        let there = connected.count, wanted = there > 0
        PhoneTally.connected(there)
        guard wanted != (heartbeat != nil) else { return }
        heartbeat?.invalidate(); heartbeat = nil
        guard wanted else { return }
        heartbeat = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.push(force: true) }
        heartbeat?.tolerance = 2
    }

    /// Internal for the tests.
    func push(force: Bool) {
        let live = peers.filter { $0.phone != nil }
        guard !live.isEmpty else { return }
        pushedAt = ProcessInfo.processInfo.systemUptime
        if Prefs.prompts { PhoneStart.shared.refresh(sessions: sessions()) { [weak self] in self?.changed() } }
        let snap = PhonePost.signs.withIntervalSignpost("snapshot") { PhoneSnapshot.live(sessions: sessions(), requests: requests()) }
        for p in live { p.post.tell(snap, anyway: force) }
    }

    // MARK: - Commands in

    fileprivate func handle(_ m: PhoneMessage, from peer: Peer, phone: PhonePairing) {
        // The mailbox is for what is small. A phone that knows it does not ask.
        if peer.isByMail, m.needsLive {
            if case .command(let c) = m { peer.send(.result(id: c.id, ok: false, text: "This needs the fast line")) }
            return
        }
        switch m {
        case .wantLive:
            // Asked for through the mailbox only, which somebody on this network has no need of.
            guard peer.isByMail, isAnywhere || Prefs.testing else { return }
            live.want(phone.id) { [weak peer] in peer?.send(.live($0)) }
        case .pair: break
        case .ping: peer.send(.pong)
        case .takesChanges: if peer.post.canTakeChanges() { push(force: false) }
        case .wantTalk(let id):
            peer.post.turnTalk()
            peer.follow(id.map { id in
                PhoneTalkFollow(session: id, find: { [weak self] in self?.sessions().first { $0.id == id } },
                                send: { [weak peer] in peer?.post.say($0) })
            })
        case .push(let wish):
            let rang = push.rang(on: phone.id)
            if !rang.isEmpty { peer.send(.rang(rang)) }
            push.wish(wish, from: phone.id)
        case .testPush: push.test(phone.id) { [weak self, weak peer] wrong in
            peer?.send(.result(id: LinkPushState.testID, ok: wrong == nil, text: wrong ?? "")); self?.changed()
        }
        case .wantScreen(let id): peer.post.turnScreen(); Desks.shared.follow(id, for: peer) { [weak peer] s in peer?.post.show(s) }
        case .wantComputer(let id): ComputerLooks.shared.want(id, by: peer)
        case .seen(let id, let seq): ComputerLooks.shared.seen(id, seq, by: peer)
        case .wantTrail(let id): ComputerTrails.shared.want(id, by: peer)
        case .holds(let id): Computers.shared.holds(id)
        case .wantMemories, .wantMemory, .wantLog, .wantMac, .wantMachine, .fetch: PhoneCockpit.answer(m, to: peer, sessions: sessions())
        case .wantPicture(let id): id.hasPrefix(LinkWorks.prefix) ? peer.documents.want(id) : peer.pictures.want(id)
        case .dropPicture(let id): peer.documents.drop(id)
        case .wantWorks(let id):
            guard let s = local(id) else { peer.send(.works(LinkWorks(session: id))); return }
            Works.shared.refresh(s, atMostEvery: 2) { [weak peer] in peer?.send(.works($0)) }
        case .wantChanged, .wantChangedFile: PhoneChanges.answer(m, to: peer, sessions: sessions())
        case .wantDay(let raw):
            let buckets = CostLedger.shared.snapshot
            DispatchQueue.global(qos: .userInitiated).async {
                let day = PhoneSnapshot.recap(raw, buckets: buckets)
                DispatchQueue.main.async { peer.send(.day(day)) }
            }
        case .wantUsage: PhoneUsage.shared.want(sessions: sessions()) { [weak peer] in peer?.post.usage($0) }
        case .wantPoints(let id):
            guard let s = local(id) else { peer.send(.points(session: id, points: [])); return }
            DispatchQueue.global(qos: .userInitiated).async {
                let points = Rewind.points(cwd: s.cwd).prefix(30).map {
                    LinkPoint(id: $0.id, ts: $0.date.timeIntervalSince1970, why: $0.why, command: $0.cmd,
                              files: $0.files, added: $0.added, removed: $0.removed)
                }
                DispatchQueue.main.async { peer.send(.points(session: id, points: Array(points))) }
            }
        case .wantRewindPreview(let id, let point):
            guard let s = local(id), Self.pointID(point) else {
                let gone = Rewind.Outcome(ok: false, error: "That session has ended")
                peer.send(.rewindPreview(session: id, point: point, outcome: PhoneSnapshot.rewind(gone))); return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let o = PhoneSnapshot.rewind(Rewind.restore(cwd: s.cwd, to: point, dryRun: true))
                DispatchQueue.main.async { peer.send(.rewindPreview(session: id, point: point, outcome: o)) }
            }
        case .command(let c):
            guard let action = c.action else { peer.send(.result(id: c.id, ok: false, text: "This Mac does not know that command")); return }
            if action.needsProof, !LinkSigning.verify(c, binding: peer.binding, publicKey: phone.signingKey) {
                peer.send(.result(id: c.id, ok: false, text: "Not confirmed with Face ID")); return
            }
            // One signature, one time.
            guard peer.used.insert(c.id).inserted else { return }
            if action.needsProof { TaskQueue.shared.seen() }
            perform(action, id: c.id) { ok, text in peer.send(.result(id: c.id, ok: ok, text: text)) }
        case .wantSince(let t): Self.since(t, sessions: sessions(), requests: requests()) { [weak peer] in peer?.send(.since($0)) }
        case .wantFound, .wantOldTalk: PhoneFind.answer(m, to: peer)
        }
    }

    private func local(_ id: String) -> Session? {
        sessions().first { $0.id == id && $0.entrypoint != "cloud" && !$0.cwd.isEmpty }
    }

    /// A point's id is a git object name, never a flag or a ref.
    static func pointID(_ s: String) -> Bool { (7...64).contains(s.count) && s.allSatisfy { $0.isHexDigit } }

    /// Does it, or says why not. Internal for the tests.
    func perform(_ action: LinkAction, id: String, done: @escaping (Bool, String) -> Void) {
        func pending(_ file: String, _ identity: String) -> (ApprovalRequest, Session)? {
            guard let r = requests().first(where: { $0.fileName == file && $0.identity == identity }),
                  let s = sessions().first(where: { $0.id == r.sessionId }) else { return nil }
            return (r, s)
        }
        let gone = "Already answered"
        switch action {
        case .allow(let file, let identity, let digest):
            guard let (r, s) = pending(file, identity) else { done(false, gone); return }
            let project = PhoneSnapshot.session(s, promptBlock: nil).project
            let now = PhoneSnapshot.ask(r, project: project)
            guard r.questions == nil, now.mayAllow else {
                done(false, now.allowBlock.isEmpty ? "Answer the question instead" : now.allowBlock); return
            }
            guard now.digest == digest else { done(false, "It changed since you read it"); return }
            let ok = AgentActions.answer(ApprovalAction(request: r, behavior: "allow", session: s, via: "phone"))
            done(ok, ok ? "Allowed" : "The answer could not be written")
        case .deny(let file, let identity, let note):
            guard let (r, s) = pending(file, identity) else { done(false, gone); return }
            let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = AgentActions.answer(ApprovalAction(request: r, behavior: "deny", session: s,
                                                        note: n.isEmpty ? nil : String(n.prefix(500)), via: "phone"))
            done(ok, ok ? "Denied" : "The answer could not be written")
        case .answer(let file, let identity, let labels, let words):
            guard let (r, _) = pending(file, identity), let qs = r.questions else { done(false, gone); return }
            guard Self.valid(labels, words: words, for: qs) else { done(false, "Pick one of the options, or say it in your own words"); return }
            let ok = AgentActions.answerQuestion(labels, words: words, request: r, via: "phone")
            done(ok, ok ? "Answered" : "The answer could not be written")
        case .stopAll:
            PauseSwitch.shared.stop(via: "phone")
            done(PauseSwitch.shared.isPaused, PauseSwitch.shared.isPaused ? "Everything is stopped" : "Could not stop")
        case .resume:
            PauseSwitch.shared.resume(via: "phone")
            done(true, "Resuming")
        case .keepAwake(let raw):
            guard let c = KeepAwakeChoice(rawValue: raw), c != .other, c != .untilTime else { done(false, "Pick a time"); return }
            KeepAwake.shared.start(c, here: false)
            Self.record(["kind": "awake", "change": "on, " + raw], id: id)
            done(KeepAwake.shared.isOn, KeepAwake.shared.isOn ? "The Mac stays awake" : "Could not keep it awake")
        case .keepAwakeOff:
            KeepAwake.shared.stop()
            Self.record(["kind": "awake", "change": "off"], id: id)
            done(true, "The Mac may sleep")
        case .keepAwakeExtend:
            guard KeepAwake.shared.deadline != nil else { done(false, "There is no timer to extend"); return }
            KeepAwake.shared.extend()
            Self.record(["kind": "awake", "change": "15 more minutes"], id: id)
            done(true, "15 more minutes")
        case .prompt(let sid, let raw):
            guard let s = sessions().first(where: { $0.id == sid }) else { done(false, "That session has ended"); return }
            if let why = PhonePrompts.block(for: s) { done(false, why); return }
            guard let text = PhonePrompts.clean(raw) else { done(false, "A prompt cannot start with ! or /"); return }
            guard !PhonePrompts.sending.contains(sid) else { done(false, "One is still on its way"); return }
            PhonePrompts.send(text, to: sid, id: id) { taken in
                if taken { Self.record(["kind": "prompt", "top": s.cwd, "session": s.id, "text": String(text.prefix(300))], id: id) }
                done(taken, taken ? "Sent" : "The session did not pick it up. Try again")
            }
        case .control(let sid, let c): AgentControls.send(c, to: sid, among: sessions(), id: id, via: "phone", done: done)
        case .saveMemory(let memory, let text, let base): PhoneCockpit.save(memory, text: text, base: base, id: id, sessions: sessions(), done: done)
        case .share(let port, let minutes, let mails): PageShare.shared.share(port: port, minutes: minutes, mails: mails, via: "phone", done: done)
        case .unshare(let port): done(true, PageShare.shared.unshare(port: port, via: "phone") ? "No longer shared" : "It was not shared")
        case .type, .endDesk, .showDesk: DeskHub.perform(action, id: id, sessions: sessions(), done: done)
        case .start(let agent, _, let text, let how) where how.photo != nil:
            PromptPhoto.start(agent: agent, text: text, picture: how.photo ?? Data(), go: { [weak self] words, over in
                guard let self, case .start(_, let project, _, var how) = action else { over(false, "The Mac is busy. Try again"); return }
                how.photo = nil
                self.perform(.start(agent: agent, project: project, text: words, how: how), id: id, done: over)
            }, done: done)
        case .start(_, _, _, let how) where how.background: DeskHub.perform(action, id: id, sessions: sessions(), done: done)
        case .start(let agent, let project, let text, let how):
            guard Prefs.prompts else { done(false, "Turn on prompts on the Mac: Settings ▸ iPhone App"); return }
            guard !PauseSwitch.shared.isPaused else { done(false, "Everything is stopped. Resume first"); return }
            guard !how.lane else { done(false, "A copy of its own is made in the background only"); return }
            PhoneStart.shared.start(agent: agent, project: project, text: text, model: how.model, sessions: sessions()) { ok, said, cwd in
                if ok { Self.record(["kind": "prompt", "started": agent, "top": cwd, "session": "", "text": String(text.prefix(300))], id: id) }
                done(ok, said)
            }
        case .mark(let show, let text, let picture): ShowMarks.send(show: show, text: text, picture: picture, id: id, sessions: sessions, done: done)
        case .photo(let sid, let text, let picture): PromptPhoto.send(session: sid, text: text, picture: picture, id: id, sessions: sessions, done: done)
        case .task(let c): let r = TaskQueue.shared.change(c); done(r.ok, r.said)
        case .openComputer, .closeComputer, .hand: computer(action, done: done)
        case .fixChecks(let sid): FixChecks.ask(sid, among: sessions, id: id, done: done)
        case .fixItself(let sid, let on): FixItself.shared.set(on, sid, among: sessions(), done: done)
        case .merge(let sid, let what): PullMerge.shared.merge(what, session: sid, among: sessions(), id: id, done: done)
        case .stop(let sid): StopOne.stop(sid, among: sessions(), via: "phone", record: { Self.record($0, id: id) }, done: done)
        case .rewind(let sid, let point, let digest):
            guard let s = local(sid), Self.pointID(point) else { done(false, "That session has ended"); return }
            DispatchQueue.global(qos: .userInitiated).async {
                // The yes was to a list of files; a turn since then may have made it longer.
                let now = Rewind.restore(cwd: s.cwd, to: point, dryRun: true)
                guard !now.ok || PhoneSnapshot.rewindDigest(now) == digest else {
                    DispatchQueue.main.async { done(false, "The files changed since you looked") }; return
                }
                // Never forced: with an agent still writing here, Stop comes first.
                let o = Rewind.restore(cwd: s.cwd, to: point, dryRun: false, via: "phone")
                DispatchQueue.main.async {
                    RewindStatusCache.shared.invalidate()
                    let n = o.restored.count + o.removed.count
                    done(o.ok, o.ok ? "Rewound \(n) file\(n == 1 ? "" : "s")" : (o.error ?? "Could not rewind"))
                }
            }
        }
    }

    /// What was typed on the phone, in the ledger like a stop or a rewind is.
    static func record(_ what: [String: Any], id: String, via: String = "phone") {
        var fact = what
        fact["via"] = via
        fact["ts"] = Date().timeIntervalSince1970 * 1000
        guard let row = EventsIngest.row(fact, id: "event:\(via)-" + id) else { return }
        DispatchQueue.global(qos: .utility).async { _ = DecisionLedger.append([row], to: DecisionLedger.fileURL) }
    }

    /// One known label per question, more only where it takes more. The person's own
    /// words count as one: they came signed behind Face ID, like a note beside Deny.
    static func valid(_ labels: [[String]], words: [String]? = nil, for qs: [ApprovalRequest.Context.Question]) -> Bool {
        labels.count == qs.count && words.map { $0.count == qs.count } ?? true && qs.indices.allSatisfy { i in
            let picked = labels[i], own = DenyNote.clean(words?[i]) == nil ? 0 : 1
            return picked.count + own > 0 && (qs[i].multiSelect || picked.count + own == 1) && Set(picked).count == picked.count
                && picked.allSatisfy { l in qs[i].options.contains { $0.label == l } }
        }
    }

    // MARK: - Addresses

    /// This Mac's Tailscale address, which works from anywhere the phone's Tailscale
    /// is on; with `local`, its private network ones too, for a Wi-Fi without Bonjour.
    static func reachableHosts(local: Bool = false) -> [String] {
        var list: [String] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        for p in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let i = p?.pointee, let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET),
                  i.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(a, socklen_t(a.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: buf)
            let tail = host.hasPrefix("100.") && PhoneRules.isPrivateHost(host)
            if tail || (local && PhoneRules.isPrivateHost(host)) { list.append("\(host):\(shared.port)") }
        }
        return Array(Set(list)).sorted().prefix(4).map { $0 }
    }
}

// MARK: - One phone's connection

extension PhoneHub {
    final class Peer {
        let pipe: LinkPipe
        private weak var hub: PhoneHub?
        private var channel: LinkChannel?
        private var keys: LinkHandshake.Keys?
        private var pairing = false
        private var offerID = ""
        private(set) var phone: PhonePairing?
        /// Who the hello named; it is them once a frame has opened.
        private var claimed: PhonePairing?
        private var asked = false
        var from = ""
        /// The one phone this line was opened for, and what the Mac said on it beforehand.
        var only: String?
        var begun: PhoneMail.Prepared?
        var isByMail: Bool { pipe is MailPipe }
        /// Commands already done on this connection.
        var used: Set<String> = []
        /// Has proved nothing yet. A relay's room, and a person looking at the pairing
        /// question, are not in the way of anyone.
        var isStranger: Bool { phone == nil && !asked && pipe is TCPPipe }
        func belongs(to id: String) -> Bool { phone?.id == id || claimed?.id == id }
        private(set) lazy var post = PhonePost(backlog: { [weak self] in self?.pipe.backlog ?? 0 }, send: { [weak self] in self?.send($0) })
        private(set) lazy var pictures = PhonePictures(backlog: { [weak self] in self?.pipe.backlog ?? 0 }, send: { [weak self] in self?.send(.picture($0)) })
        /// A road of their own: one document may wait for macOS to let AgentBar into its folder.
        private(set) lazy var documents = PhonePictures(backlog: { [weak self] in self?.pipe.backlog ?? 0 }, send: { [weak self] in self?.send(.picture($0)) },
                                                        load: { Works.shared.pieces(of: $0, done: $1) })
        /// The one conversation it has open.
        private var following: PhoneTalkFollow?
        func follow(_ f: PhoneTalkFollow?) { following?.stop(); following = f; f?.start() }
        var binding: Data { channel?.binding ?? Data() }

        init(pipe: LinkPipe, hub: PhoneHub) { self.pipe = pipe; self.hub = hub }

        func expectHello(within s: TimeInterval) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let self, self.phone == nil, !self.asked else { return }
                self.pipe.close()
            }
        }

        func show(_ t: LinkTrail) { post.trail(t) }

        func send(_ m: MacMessage) {
            guard channel != nil, let f = try? channel!.seal(LinkProtocol.encode(m)) else { return }
            PhoneTally.count(sent: f.count)
            pipe.send(f)
        }

        func frame(_ f: Data) {
            guard let hub else { return }
            guard channel != nil else { hello(f, hub); return }
            guard let plain = try? channel!.open(f) else { pipe.close(); return }
            PhoneTally.count(received: f.count)
            // What it asked is answered first, and the first picture is not kept waiting.
            var isNew = false
            defer { if isNew { hub.push(force: false) } }
            if phone == nil, let c = claimed {
                // It may have been removed while the hands were shaking.
                guard hub.pairings.all.contains(where: { $0.id == c.id && $0.key == c.key }) else { pipe.close(); return }
                phone = c
                (pipe as? TCPPipe)?.frameLimit = 1024 * 1024
                hub.onChange?()
                hub.beat()
                hub.push.changed()
                PhoneTally.connected(hub.connected.count, new: true)
                isNew = true
            }
            guard let m = LinkProtocol.decode(PhoneMessage.self, plain) else { return }
            if let phone { hub.handle(m, from: self, phone: phone); return }
            if pairing, !asked, case .pair(let name, let device, let key) = m { pair(name, device, key, hub) }
        }

        private func hello(_ raw: Data, _ hub: PhoneHub) {
            guard let h = LinkProtocol.decode(LinkHandshake.ClientHello.self, raw) else { pipe.close(); return }
            guard h.v == LinkProtocol.version else {
                // Only the number, so the phone can say which of the two is behind.
                pipe.send(LinkProtocol.encode(LinkHandshake.ServerHello(v: LinkProtocol.version, key: Data())))
                pipe.close(); return
            }
            let secret: Data
            switch h.mode {
            case .pairing where only != nil: pipe.close(); return
            case .pairing:
                // Looked at, not used up: that happens once the phone proves it.
                guard let o = hub.offer, o.id == h.who else { pipe.close(); return }
                secret = o.secret
                pairing = true
                offerID = o.id
            case .paired:
                guard only == nil || only == h.who, let p = hub.pairings.all.first(where: { $0.id == h.who }) else { pipe.close(); return }
                secret = p.key
                claimed = p
            }
            let mine = begun?.key ?? Curve25519.KeyAgreement.PrivateKey()
            let reply = begun?.hello ?? LinkProtocol.encode(LinkHandshake.ServerHello(v: LinkProtocol.version, key: mine.publicKey.rawRepresentation))
            guard let k = try? LinkHandshake.keys(mine: mine, theirs: h.key, secret: secret, clientHello: raw, serverHello: reply)
            else { pipe.close(); return }
            keys = k
            channel = LinkChannel(keys: k, isMac: true)
            // One that was begun has it already.
            if begun == nil { pipe.send(reply) }
        }

        private func pair(_ name: String, _ device: String, _ key: Data, _ hub: PhoneHub) {
            guard let k = keys, hub.takeOffer(offerID) != nil, !device.isEmpty, device.count <= 64,
                  (try? P256.Signing.PublicKey(x963Representation: key)) != nil else { pipe.close(); return }
            asked = true
            let shown = Session.displayName(name).isEmpty ? "iPhone" : Session.displayName(name)
            hub.confirm(shown, k.code) { [weak self, weak hub] yes in
                guard let self, let hub else { return }
                guard yes else { self.send(.refused(reason: "Not confirmed on the Mac")); self.pipe.close(); return }
                let p = PhonePairing(id: device, name: shown, key: k.pairing, signingKey: key, pairedAt: Date().timeIntervalSince1970)
                guard hub.pairings.add(p) else {
                    self.send(.refused(reason: "The Mac could not keep the pairing")); self.pipe.close(); return
                }
                // An earlier pairing of the same phone is over, with its key.
                hub.disconnect(device)
                if Prefs.anywhere == nil, hub.mail.present() { Prefs.anywhere = hub.pairings.all.count == 1 }
                hub.syncMail()
                self.send(.paired(mac: LinkRoom.id(pairing: k.pairing), name: PhoneHub.serviceName))
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.pipe.close() }
                hub.syncRelays()
                hub.onChange?()
            }
        }
    }
}
