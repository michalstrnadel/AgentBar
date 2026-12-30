import Foundation

/// Notifications to the paired iPhones: what earns one, for whom, and when it is taken
/// back. The decisions are `Notifier`'s own pure functions and `LinkPushWish.wants`; the
/// words are `PhonePushWords`, the way out is `PushRoute`.
///
/// - **Nothing until a phone asks.** Off with Settings ▸ iPhone App, gone with the pairing.
/// - **One road for each thing told:** straight to Apple when the person gave this Mac or their
///   relay a push key, else a sealed note in their own iCloud (`PhoneNotes`). The other one is
///   taken only when the first said that it did not send.
/// - **What wants an answer, or happened while they were away.** A finished turn is not
///   news. A request is told once, also over a restart (`phone-told.json`).
/// - **Not to a phone that is showing it already:** one connected is in somebody's hand.
///   If it leaves within moments of a request, it hears of it after all.
/// - **Answered elsewhere, taken back:** a silent push names the banners that mean nothing now.
///
/// It observes and tells. Nothing here answers anything. Main queue only.
final class PhonePush {
    private struct Phone {
        /// By `LinkAsk.id`: true when a banner went out, false when the phone was looking.
        var told: [String: Bool] = [:]
        /// Requests on a connected phone, since when.
        var showing: [String: Date] = [:]
        var gone: [String] = []
        var goneSince: Date?
        var lastQuiet = Date.distantPast
        var burst = Notifier.Burst()
        var strikes = 0
        var holdUntil = Date.distantPast
        var fleet: (state: FleetState, at: Date)?
        var idleSince: Date?
        var started = false
        var lastStart = Date.distantPast
        var widget: (state: FleetState, at: Date)?
        /// Requests the island is to open for, by `LinkAsk.id`, and those it could not.
        var ring: Set<String> = []
        var unrung: Set<String> = []
        /// What was said that way, for the phone's own list. As words, so in memory only.
        var rang: [LinkPushNote] = []
        /// Agents going round in circles that this phone was told of (`Notifier.stuckEvents`).
        var stuck: [String: Notifier.StuckTold] = [:]
    }

    /// A request on the phone's own screen for this long has been seen.
    static let seenAfter: TimeInterval = 20
    /// All has been still for this long before the Live Activity says that all is finished:
    /// between two turns it is still for a moment.
    static let finishedAfter: TimeInterval = 20
    /// iOS lets few silent pushes through; the ones in between go together.
    static let quietGap: TimeInterval = 30
    /// Between two notifications about what the same session shows.
    static let showGap: TimeInterval = 120
    /// The Live Activity: at once (almost) for who waits, slower for the rest, and once
    /// before iOS would call it stale.
    static let staleAfter: TimeInterval = 15 * 60, urgentGap: TimeInterval = 5, routineGap: TimeInterval = 60, keepGap: TimeInterval = 12 * 60
    /// WidgetKit counts them over the day.
    static let widgetUrgentGap: TimeInterval = 15 * 60, widgetGap: TimeInterval = 3_600

    let route: PushRoute
    let notes: PhoneNotes
    private let pairings: PhonePairings
    private let file: URL?
    private var phones: [String: Phone] = [:]
    /// The last day each phone was told is ready, over a restart too (`phone-days.json`).
    private var days: [String: String] = [:]
    private var addingUp = false
    private var problem = ""
    /// After a refusal only a person can mend.
    private var blockedUntil = Date.distantPast
    private var states: [String: Session.State] = [:]
    private var limits: [String: Double] = [:]
    private var limitsPrimed = false
    private var alarms: [String: Date] = [:]
    private var showed: [String: Date] = [:]
    private var begun = false
    private var pending = false
    private var timer: Timer?

    // What it looks at. Replaced in tests.
    var sessions: () -> [Session] = { [] }
    var requests: () -> [ApprovalRequest] = { [] }
    var enabled: () -> Bool = { PhoneHub.Prefs.enabled }
    var isLive: (String) -> Bool = { _ in false }
    var isAway: () -> Bool = { PhoneRules.isAway(idle: InputIdle.seconds(), locked: ScreenLock.shared.isLocked) }
    var isLooking: (String) -> Bool = { LookingAt.shared.isLooking(at: $0) }
    var now: () -> Date = Date.init
    var fleet: ([Session], [ApprovalRequest], Date) -> FleetState = { s, r, now in
        var until: Date?
        if case .remaining(let end, _) = KeepAwake.shared.statusLine.clock { until = end }
        return .make(sessions: s, requests: r, paused: PauseSwitch.shared.isPaused, awakeUntil: until, now: now)
    }
    /// What a stretch of work came to, or "" when nothing of it was recorded.
    var summary: (TimeInterval, TimeInterval) -> String = { a, b in
        let (s, _) = HistoryDigest.digest(HistoryStore.cached(), since: a, until: b)
        return s.isEmpty ? "" : HistoryDigest.headline(s)
    }
    /// Today as Your Day has it. Reads transcripts, so it answers later.
    var today: (@escaping (LinkDay) -> Void) -> Void = { done in
        let buckets = CostLedger.shared.snapshot
        DispatchQueue.global(qos: .utility).async {
            let d = PhoneSnapshot.recap("today", buckets: buckets)
            DispatchQueue.main.async { done(d) }
        }
    }
    /// The state a phone and the Settings page are shown has changed.
    var onChange: (() -> Void)?
    /// A notification goes to that phone, so its answer may come soon (`PhoneMail.expects`).
    var onTold: (String) -> Void = { _ in }

    init(pairings: PhonePairings = .shared, route: PushRoute = PushRoute(key: nil), notes: PhoneNotes? = nil, file: URL? = AgentBarHome.url("phone-told.json")) {
        self.pairings = pairings; self.route = route; self.file = file
        self.notes = notes ?? PhoneNotes(keeps: pairings === PhonePairings.shared)
        if let d = file.flatMap({ try? Data(contentsOf: $0) }), let t = LinkProtocol.decode([String: [String: Bool]].self, d) {
            phones = t.mapValues { var p = Phone(); p.told = $0; return p }
        }
        if let d = daysFile.flatMap({ try? Data(contentsOf: $0) }) { days = LinkProtocol.decode([String: String].self, d) ?? [:] }
        self.notes.onChange = { [weak self] in self?.onChange?(); self?.changed() }
    }

    /// Ready, or why not. For the phone and for Settings.
    var state: LinkPushState {
        let there = notes.present()
        guard route.missing.isEmpty else {
            return LinkPushState(problem: there ? notes.trouble.map(PhoneNotes.words) ?? "" : route.missing, cloud: there ? notes.isUp : nil)
        }
        return LinkPushState(ready: problem.isEmpty, problem: problem, cloud: there ? notes.isUp : nil)
    }

    /// A place in iCloud for each phone that asked for one, and for no other.
    private func syncNotes() {
        guard notes.present() else { return }
        // With the place goes what that phone asked Apple for. It asks again when it is back.
        if !enabled() { for p in pairings.all where p.wish?.cloud == true { var w = p.wish!; w.cloud = false; pairings.setWish(w, for: p.id) } }
        notes.sync(enabled() ? pairings.all.filter { $0.wish?.cloud != nil } : [])
    }

    // MARK: - Life

    /// The stores fill in the first seconds. Looking before that would take every request
    /// for answered and every old failure for new.
    func start(after delay: TimeInterval = 5) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.begin() }
        NotificationCenter.default.addObserver(forName: EventsIngest.ingested, object: nil, queue: .main) { [weak self] n in
            for t in n.userInfo?["trips"] as? [[String: Any]] ?? [] { self?.tripped(t) }
        }
    }

    /// Time alone brings some of it about (being away, everything quiet), but only for a
    /// phone that asked to be told. Without one nothing wakes this Mac.
    private func watchTheClock() {
        let wanted = begun && enabled() && pairings.all.contains { $0.wish != nil }
        guard wanted != (timer != nil) else { return }
        timer?.invalidate(); timer = nil
        guard wanted else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.look() }
        timer?.tolerance = 3
    }

    func begin() {
        guard !begun else { return }
        begun = true
        states = Self.states(sessions())
        settingsChanged()
    }

    /// A key, the relay or the switch changed: old refusals do not hold.
    func settingsChanged() {
        problem = ""; blockedUntil = .distantPast
        if enabled() { route.askRelay { [weak self] in self?.onChange?(); self?.changed() } }
        syncNotes()
        onChange?()
        changed()
    }

    func use(_ key: ApplePushKey?) { route.use(key); settingsChanged() }

    func wish(_ w: LinkPushWish, from id: String) {
        guard let w = w.checked else { return }
        pairings.setWish(w, for: id)
        syncNotes()
        if !w.token.isEmpty { route.askRelay { [weak self] in self?.onChange?() } }
        onChange?()
        changed()
    }

    /// Said again on every connection: the phone files a request once, and may not have
    /// heard it the last time.
    static let rangMost = 30
    func rang(on id: String) -> [LinkPushNote] { phones[id]?.rang ?? [] }

    func forget(_ id: String) {
        phones[id] = nil; save()
        if days.removeValue(forKey: id) != nil { saveDays() }
        syncNotes()
    }

    /// Something may have moved. Coalesced; a look with no phone to tell costs nothing.
    func changed() {
        watchTheClock()
        guard begun, !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.pending = false; self?.look() }
    }

    // MARK: - Looking

    func look() {
        guard begun else { return }
        let live = sessions(), asked = requests(), t = now()
        let failed = Set(Notifier.failureEvents(previous: states, sessions: live, enabled: true).map(\.sessionId))
        states = Self.states(live)
        watchTheClock()
        guard enabled() else { return }   // before the Keychain is asked for the phones
        let mine = pairings.all.filter { $0.wish != nil }
        guard !mine.isEmpty else { return }
        route.askRelay { [weak self] in self?.onChange?() }
        if mine.contains(where: { dayDue($0, t) != nil }) { dayIsReady() }
        let away = isAway(), fleet = fleet(live, asked, t).warning(limits)
        let first = asked.min { $0.ts < $1.ts }.map(Self.id)
        for p in mine {
            guard let w = p.wish else { continue }
            let here = isLive(p.id)
            waits(p, w, asked, live, stopped: fleet.paused, here: here, away: away, t)
            if !here, !w.onlyAway || away {
                for s in live where failed.contains(s.id) && w.wants(.failed, project: PhonePushWords.project(of: s), at: t) {
                    tell(p, PhonePushWords.failed(s, discreet: w.discreet), t)
                }
            }
            stuck(p, w, live, here: here, away: away, t)
            allQuiet(p, w, live, here: here, away: away, t)
            activity(p, fleet.naming(first, key: LinkPushSeal.key(pairing: p.key)), here: here, away: away, t)
            widgets(p, fleet, here: here, t)
            takeBack(p, here: here, t)
        }
    }

    /// `LinkAsk.id`
    private static func id(_ r: ApprovalRequest) -> String { r.fileName + "|" + r.identity }

    private static func states(_ s: [Session]) -> [String: Session.State] {
        Dictionary(s.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
    }

    private func waits(_ p: PhonePairing, _ w: LinkPushWish, _ asked: [ApprovalRequest], _ live: [Session], stopped: Bool, here: Bool, away: Bool, _ t: Date) {
        var me = phones[p.id] ?? Phone()
        let before = me.told
        let current = Dictionary(asked.map { (Self.id($0), $0) }, uniquingKeysWith: { a, _ in a })
        for (id, banner) in me.told where current[id] == nil {
            me.told[id] = nil
            if banner { me.gone.append(id); me.goneSince = me.goneSince ?? t }
        }
        me.showing = me.showing.filter { current[$0.key] != nil }
        me.ring = me.ring.filter { current[$0] != nil }; me.unrung = me.unrung.filter { current[$0] != nil }
        phones[p.id] = me
        for r in asked.sorted(by: { $0.ts < $1.ts }) {
            let id = Self.id(r)
            guard phones[p.id]?.told[id] == nil else { continue }
            if here {
                let since = me.showing[id] ?? t
                phones[p.id]?.showing[id] = since
                if t.timeIntervalSince(since) >= Self.seenAfter { phones[p.id]?.told[id] = false }
                continue
            }
            let project = PhonePushWords.project(of: r, live)
            guard w.wants(.waits, project: project, at: t), !w.onlyAway || away else { continue }
            let rings = w.island == true && !stopped && sends(p, w.activityToken, t) && phones[p.id]?.unrung.contains(id) != true
            guard rings || tells(p, t) else { continue }
            // In front of them already, in its own tab, with their hands on the Mac. Held and not
            // told: whoever chose Always and leans back hears of it half a minute later.
            if !away, isLooking(r.sessionId) { continue }
            // The island opens for it: told, and without a banner to take back.
            if rings {
                phones[p.id]?.told[id] = false; phones[p.id]?.ring.insert(id)
                var note = PhonePushWords.waits(r, project: project, discreet: w.discreet).note; note.ts = t.timeIntervalSince1970
                let rang = (phones[p.id]?.rang ?? []).filter { $0.ask != id } + [note]
                phones[p.id]?.rang = rang.suffix(Self.rangMost)
                continue
            }
            phones[p.id]?.told[id] = true
            tell(p, PhonePushWords.waits(r, project: project, discreet: w.discreet, task: TaskQueue.shared.works(on: r.sessionId)), t)
        }
        if phones[p.id]?.told != before { save() }
    }

    /// Told once for one trouble. A phone that is looking has it on the row, and hears of it
    /// after all when it leaves and the agent still goes round.
    private func stuck(_ p: PhonePairing, _ w: LinkPushWish, _ live: [Session], here: Bool, away: Bool, _ t: Date) {
        let may = !here && (!w.onlyAway || away) && tells(p, t)
        let (post, over, told) = Notifier.stuckEvents(told: phones[p.id]?.stuck ?? [:], sessions: live) {
            may && w.wantsStuck(project: PhonePushWords.project(of: $0), at: t)
        }
        phones[p.id, default: Phone()].stuck = told
        if !over.isEmpty {
            let since = phones[p.id]?.goneSince ?? t
            phones[p.id]?.gone += over.map { "stuck|" + $0 }
            phones[p.id]?.goneSince = since
        }
        for (s, x) in post { tell(p, PhonePushWords.stuck(s, x, discreet: w.discreet), t) }
    }

    private func allQuiet(_ p: PhonePairing, _ w: LinkPushWish, _ live: [Session], here: Bool, away: Bool, _ t: Date) {
        let (next, over) = Notifier.quietStep(phones[p.id]?.burst ?? .init(), sessions: live, now: t.timeIntervalSince1970,
                                              inputIdle: away ? .infinity : 0, locked: false, enabled: true, requireAway: w.onlyAway)
        phones[p.id, default: Phone()].burst = next
        guard let over, !here, w.wants(.quiet, project: "", at: t) else { return }
        let s = summary(over.since, over.until)
        if !s.isEmpty { tell(p, PhonePushWords.quiet(s), t) }
    }

    // MARK: - The day

    private var daysFile: URL? { file?.deletingLastPathComponent().appendingPathComponent("phone-days.json") }
    private func saveDays() {
        guard let f = daysFile else { return }
        FileManager.default.createFile(atPath: f.path, contents: LinkProtocol.encode(days), attributes: [.posixPermissions: 0o600])
    }

    /// The person set the hour themselves, so it comes at that hour: wherever they are and
    /// also in the quiet hours. Not to a phone with the app open, and only for as long as
    /// the time is right; the phone has its own word for when no Mac spoke.
    private func dayDue(_ p: PhonePairing, _ t: Date) -> String? {
        guard let w = p.wish, let day = w.dayDue(at: t), days[p.id] != day, !isLive(p.id), tells(p, t) else { return nil }
        return day
    }

    private func dayIsReady() {
        guard !addingUp else { return }
        addingUp = true
        today { [weak self] d in
            guard let self else { return }
            self.addingUp = false
            let t = self.now()
            for p in self.pairings.all {
                guard self.enabled(), let day = self.dayDue(p, t) else { continue }
                // An empty day is settled too, or it would be added up again every few seconds.
                self.days[p.id] = day
                self.saveDays()
                if let said = PhonePushWords.day(d, on: day, discreet: p.wish?.discreet ?? true) { self.tell(p, said, t) }
            }
        }
    }

    func usageChanged(_ readings: [UsageCenter.Reading]) {
        let t = now(), away = isAway()
        let (events, seen) = Notifier.limitEvents(previous: limitsPrimed ? limits : [:], readings: readings, away: true, enabled: true, now: t)
        limits = seen; limitsPrimed = true
        guard begun, enabled() else { return }
        for p in pairings.all { for e in events where wanted(.limit, p, project: "", away: away, t) { tell(p, PhonePushWords.limit(e), t) } }
    }

    func tripped(_ trip: [String: Any]) {
        let t = now(), wire = trip["wire"] as? String ?? "", session = trip["session"] as? String ?? ""
        guard begun, enabled() else { return }
        // An agent that keeps trying trips the same wire again and again.
        let same = wire + "|" + session
        guard t.timeIntervalSince(alarms[same] ?? .distantPast) >= 600 else { return }
        alarms = alarms.filter { t.timeIntervalSince($0.value) < 600 }
        alarms[same] = t
        let live = sessions(), away = isAway()
        for p in pairings.all {
            let said = PhonePushWords.alarm(trip, sessions: live, discreet: p.wish?.discreet ?? true)
            if wanted(.alarm, p, project: said.note.project ?? "", away: away, t) { tell(p, said, t) }
        }
    }

    /// A lined-up task stopped with nobody there to see it.
    func task(_ q: QueuedTask) {
        let t = now(), away = isAway()
        guard begun, enabled() else { return }
        for p in pairings.all where wanted(.failed, p, project: q.project, away: away, t) {
            tell(p, PhonePushWords.task(q, discreet: p.wish?.discreet ?? true), t)
        }
    }

    /// An agent shows something. One that shows picture after picture is told of once.
    func shown(_ s: LinkShow) {
        let t = now(), from = s.session ?? ""
        guard begun, enabled(), t.timeIntervalSince(showed[from] ?? .distantPast) >= Self.showGap else { return }
        showed = showed.filter { t.timeIntervalSince($0.value) < Self.showGap }
        showed[from] = t
        let away = isAway()
        for p in pairings.all where wanted(.shown, p, project: s.project ?? "", away: away, t) {
            tell(p, PhonePushWords.shown(s, discreet: p.wish?.discreet ?? true), t)
        }
    }

    private func wanted(_ k: LinkPushKind, _ p: PhonePairing, project: String, away: Bool, _ t: Date) -> Bool {
        guard let w = p.wish, !isLive(p.id) else { return false }
        return w.wants(k, project: project, at: t) && (!w.onlyAway || away)
    }

    // MARK: - Out

    private func sends(_ p: PhonePairing, _ token: String, _ t: Date) -> Bool {
        !token.isEmpty && route.ready && t >= blockedUntil && t >= (phones[p.id]?.holdUntil ?? .distantPast)
    }

    private enum Road { case apple, cloud }

    /// The person's own key or relay first. iCloud when there is none, or when Apple has just
    /// refused what they gave: then nothing was sent that way.
    private func road(_ p: PhonePairing, _ t: Date) -> Road? {
        guard let w = p.wish else { return nil }
        if !w.token.isEmpty, route.ready, t >= blockedUntil { return .apple }
        return w.cloud == true && notes.isUp(p.id) ? .cloud : nil
    }
    private func tells(_ p: PhonePairing, _ t: Date) -> Bool { road(p, t) != nil && t >= (phones[p.id]?.holdUntil ?? .distantPast) }

    private func tell(_ p: PhonePairing, _ said: PhonePushWords.Said, _ t: Date, tries: Int = 0) {
        guard let p = pairings.all.first(where: { $0.id == p.id }), let w = p.wish, let road = road(p, t) else { return }
        let key = LinkPushSeal.key(pairing: p.key)
        var note = said.note
        note.ts = t.timeIntervalSince1970
        note.waiting = requests().count
        note.gone = phones[p.id]?.gone ?? []
        guard let payload = ApplePush.alert(note, category: said.category, thread: note.project ?? note.kind.rawValue, key: key) else { return }
        phones[p.id]?.gone = []; phones[p.id]?.goneSince = nil
        onTold(p.id)
        let retry: (TimeInterval?) -> Void = { [weak self] later in
            guard let self, let later else { return }
            if let id = note.ask {
                // Not told after all. If it still waits by then, the next look tells it.
                if self.phones[p.id]?.told[id] == true { self.phones[p.id]?.told[id] = nil; self.save() }
            } else if tries < 3, note.day == nil || later <= 60 {
                DispatchQueue.main.asyncAfter(deadline: .now() + later) { [weak self] in
                    guard let self, self.enabled(), !self.isLive(p.id) else { return }
                    self.tell(p, said, self.now(), tries: tries + 1)
                }
            }
        }
        if road == .cloud {
            note.category = said.category.rawValue
            notes.leave(note, for: p.id, now: t) { [weak self] trouble in self?.left(trouble, p.id, retry) }
            return
        }
        // The phone speaks for itself soon after the window: what comes later would be twice.
        let life: TimeInterval = note.day != nil ? 180 : note.kind == .failed || note.kind == .alarm || note.kind == .shown ? 4 * 3_600 : 3_600
        out(ApplePush(kind: .alert, token: w.token, environment: w.environment, payload: payload, expires: t.addingTimeInterval(life),
                      collapse: ApplePush.hashed(note.id, key: key)), p, retry: retry)
    }

    /// What became of a note in iCloud. Its trouble is the notes' own to say (`state`).
    private func left(_ trouble: MailTrouble?, _ id: String, _ retry: (TimeInterval?) -> Void) {
        guard let trouble else { phones[id]?.strikes = 0; retry(nil); return }
        let n = (phones[id]?.strikes ?? 0) + 1
        var wait = min(15 * pow(2, Double(min(n, 6) - 1)), 900)
        if case .busy(let s) = trouble { wait = max(wait, min(s, 900)) }
        phones[id]?.strikes = n
        phones[id]?.holdUntil = now().addingTimeInterval(wait)
        retry(wait)
    }

    /// `retry` hears how long to wait when Apple could not take it now, nil when that is that.
    private func out(_ push: ApplePush, _ p: PhonePairing, sent: @escaping (Bool) -> Void = { _ in }, retry: @escaping (TimeInterval?) -> Void = { _ in }) {
        route.send(push) { [weak self] outcome in
            guard let self else { return }
            sent(outcome == .sent)
            let old = self.state
            switch outcome {
            case .sent:
                self.phones[p.id]?.strikes = 0
                self.problem = ""
                retry(nil)
            case .gone:
                self.drop(push.token, of: p.id)
                // Nobody got it. There may be another road to that phone.
                retry(push.kind == .alert && self.pairings.all.first { $0.id == p.id }.flatMap { self.road($0, self.now()) } == .cloud ? 0 : nil)
            case .refused(let why):
                self.problem = why
                self.blockedUntil = self.now().addingTimeInterval(1_800)
                retry(0)
            case .later(let after, let why):
                let n = (self.phones[p.id]?.strikes ?? 0) + 1
                let wait = min(max(after ?? 0, 15 * pow(2, Double(min(n, 6) - 1))), 900)
                self.phones[p.id]?.strikes = n
                self.phones[p.id]?.holdUntil = self.now().addingTimeInterval(wait)
                if n >= 3 { self.problem = why }
                retry(wait)
            case .dropped(let why):
                self.problem = why
                retry(nil)
            }
            if self.state != old { self.onChange?() }
        }
    }

    /// Apple knows no such token any more. The phone sends the new one when it has it.
    private func drop(_ token: String, of id: String) {
        guard var w = pairings.all.first(where: { $0.id == id })?.wish else { return }
        for k in [\LinkPushWish.token, \.startToken, \.activityToken, \.widgetToken] where w[keyPath: k] == token { w[keyPath: k] = "" }
        pairings.setWish(w, for: id)
    }

    private func takeBack(_ p: PhonePairing, here: Bool, _ t: Date) {
        guard let me = phones[p.id], !me.gone.isEmpty, let w = p.wish else { return }
        // Connected, its own snapshot says so.
        let way = road(p, t)
        if here || way == nil && (w.token.isEmpty || !route.ready) { phones[p.id]?.gone = []; phones[p.id]?.goneSince = nil; return }
        guard tells(p, t), t.timeIntervalSince(me.lastQuiet) >= Self.quietGap else { return }
        guard t.timeIntervalSince(me.goneSince ?? t) >= 1 else { again(in: 1); return }
        var note = LinkPushNote(kind: .waits, title: "", body: "", gone: Array(me.gone.suffix(20)))
        note.ts = t.timeIntervalSince1970
        note.waiting = requests().count
        phones[p.id]?.gone = []; phones[p.id]?.goneSince = nil
        phones[p.id]?.lastQuiet = t
        if way == .cloud { notes.takeBack(note, for: p.id); return }
        guard let payload = ApplePush.quiet(note, key: LinkPushSeal.key(pairing: p.key)) else { return }
        out(ApplePush(kind: .background, token: w.token, environment: w.environment, payload: payload, priority: 5, expires: t.addingTimeInterval(3_600)), p)
    }

    private func again(in s: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in self?.changed() }
    }

    // MARK: - The Live Activity and the widgets

    private func activity(_ p: PhonePairing, _ state: FleetState, here: Bool, away: Bool, _ t: Date) {
        guard let w = p.wish else { return }
        var me = phones[p.id] ?? Phone()
        defer { phones[p.id] = me }
        me.idleSince = state.busy ? nil : me.idleSince ?? t
        // Between two turns everything is quiet for a moment; that is not the end.
        let over = me.idleSince.map { t.timeIntervalSince($0) >= Notifier.quietSettle } ?? false
        if over { me.started = false }
        // Connected, the app draws it itself.
        if here { me.fleet = (state, t); me.ring = []; return }
        let rings = me.ring
        func push(_ e: ApplePush.ActivityEvent, _ token: String, _ priority: Int) {
            guard let payload = ApplePush.activity(e, state, rings: !rings.isEmpty, now: t, stale: t.addingTimeInterval(Self.staleAfter)) else { return }
            me.fleet = (state, t); me.ring = []
            out(ApplePush(kind: .liveactivity, token: token, environment: w.environment, payload: payload, priority: priority,
                          expires: t.addingTimeInterval(e == .end ? 3_600 : 600)), p, sent: { [weak self] ok in
                // Not heard after all: a notification says it instead.
                if !ok, !rings.isEmpty { DispatchQueue.main.async { self?.unheard(rings, p.id) } }
            })
        }
        if !w.activityToken.isEmpty {
            guard sends(p, w.activityToken, t) else { return }
            if over { push(.end, w.activityToken, 10); me.fleet = nil; drop(w.activityToken, of: p.id); return }
            if let since = me.idleSince, t.timeIntervalSince(since) < Self.finishedAfter { again(in: Self.finishedAfter); return }
            var urgent = true
            if let old = me.fleet {
                urgent = !rings.isEmpty || old.state.waiting != state.waiting || old.state.ask != state.ask || old.state.paused != state.paused || old.state.busy != state.busy
                let gap = urgent ? Self.urgentGap : state.reads(like: old.state) ? Self.keepGap : Self.routineGap
                guard t.timeIntervalSince(old.at) >= gap else { if urgent { again(in: Self.urgentGap) }; return }
            }
            push(.update, w.activityToken, urgent ? 10 : 5)
        } else if state.busy, !me.started, !w.onlyAway || away, !w.isQuiet(at: t), (w.mutedUntil ?? 0) <= t.timeIntervalSince1970,
                  t.timeIntervalSince(me.lastStart) >= 1_800, sends(p, w.startToken, t) {
            me.started = true; me.lastStart = t
            push(.start, w.startToken, 10)
        }
    }

    private func unheard(_ asks: Set<String>, _ id: String) {
        for a in asks where phones[id]?.told[a] == false { phones[id]?.told[a] = nil; phones[id]?.unrung.insert(a) }
        phones[id]?.rang.removeAll { asks.contains($0.ask ?? "") }
        changed()
    }

    private func widgets(_ p: PhonePairing, _ state: FleetState, here: Bool, _ t: Date) {
        guard let w = p.wish else { return }
        guard !here, let old = phones[p.id]?.widget else { phones[p.id, default: Phone()].widget = (state, t); return }
        let gap = old.state.waiting != state.waiting ? Self.widgetUrgentGap : Self.widgetGap
        guard !state.reads(like: old.state), t.timeIntervalSince(old.at) >= gap, sends(p, w.widgetToken, t) else { return }
        phones[p.id]?.widget = (state, t)
        out(ApplePush(kind: .widgets, token: w.widgetToken, environment: w.environment, payload: ApplePush.widgetsChanged, priority: 5,
                      expires: t.addingTimeInterval(3_600)), p)
    }

    // MARK: - A test

    private var lastTest = Date.distantPast

    /// Asked for by a person, so it goes whatever the wishes say and also after a refusal.
    /// Answers with what is wrong, or nil when Apple took it.
    func test(_ id: String, done: @escaping (String?) -> Void = { _ in }) {
        let t = now()
        guard let p = pairings.all.first(where: { $0.id == id }), let w = p.wish, !w.token.isEmpty || w.cloud != nil else {
            done("That iPhone has not asked for notifications. Turn them on in the AgentBar app there"); return
        }
        let direct = route.ready && !w.token.isEmpty
        guard direct || w.cloud == true && notes.isUp(id) else {
            done(!notes.present() || w.cloud == nil ? route.missing : notes.trouble.map(PhoneNotes.words) ?? "That iPhone is not ready for notifications through iCloud yet. Open AgentBar there and try again")
            onChange?(); return
        }
        guard t.timeIntervalSince(lastTest) >= 3 else { done("One was sent a moment ago"); return }
        lastTest = t
        blockedUntil = .distantPast
        phones[id, default: Phone()].holdUntil = .distantPast
        var (note, category) = PhonePushWords.test(mac: PhoneHub.serviceName)
        note.ts = t.timeIntervalSince1970
        note.waiting = requests().count
        guard direct else {
            note.category = category.rawValue
            notes.leave(note, for: id, now: t) { [weak self] trouble in self?.left(trouble, id) { _ in }; done(trouble.map(PhoneNotes.words)) }
            return
        }
        let key = LinkPushSeal.key(pairing: p.key)
        guard let payload = ApplePush.alert(note, category: category, thread: "test", key: key) else { return }
        out(ApplePush(kind: .alert, token: w.token, environment: w.environment, payload: payload, expires: t.addingTimeInterval(300),
                      collapse: ApplePush.hashed("test", key: key)), p) { [weak self] _ in
            guard let self else { return }
            let now = self.pairings.all.first { $0.id == id }?.wish, gone = now?.token.isEmpty != false
            // Apple has forgotten the address and nobody got it. iCloud may know the phone.
            if gone, now?.cloud == true, self.notes.isUp(id) {
                note.category = category.rawValue
                self.notes.leave(note, for: id, now: t) { [weak self] trouble in self?.left(trouble, id) { _ in }; done(trouble.map(PhoneNotes.words)) }
                return
            }
            done(gone ? "Apple does not know this iPhone any more. Open AgentBar there once" : self.problem.isEmpty ? nil : self.problem)
        }
    }

    // MARK: - Kept

    /// Only which requests were told of: ids, no words.
    private func save() {
        guard let file else { return }
        let told = phones.compactMapValues { $0.told.isEmpty ? nil : $0.told }
        FileManager.default.createFile(atPath: file.path, contents: LinkProtocol.encode(told), attributes: [.posixPermissions: 0o600])
    }
}

extension LinkPushWish {
    /// As it may be kept, or nil: a paired phone is trusted to ask, not to be well formed.
    var checked: LinkPushWish? {
        let tokens = [token, startToken, activityToken, widgetToken]
        guard tokens.allSatisfy({ $0.count <= 512 && $0.allSatisfy { $0.isASCII && $0.isHexDigit } }),
              environment == "development" || environment == "production", mutedProjects.count <= 200 else { return nil }
        var w = self
        w.gmtOffset = min(max(gmtOffset, -50_400), 50_400)
        w.quietFrom = quietFrom.map { min(max($0, 0), 1_439) }
        w.quietTo = quietTo.map { min(max($0, 0), 1_439) }
        w.dayAt = dayAt.map { min(max($0, 0), 1_439) }
        w.mutedProjects = mutedProjects.filter { $0.count <= 200 }
        return w
    }
}
