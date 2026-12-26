import Foundation

/// What keeps the Mac busy, for the page on the paired iPhone. Measured only while a phone
/// has that page open, off the main thread. Main queue only, but for the measuring.
enum PhoneBusy {
    private struct Watcher { weak var peer: PhoneHub.Peer?; var until: Date; var since: Double? }
    private static var watching: [Watcher] = []
    private static var beat: Timer?
    private static var measuring = false
    private static let reader = MachineReader()
    private static let queue = DispatchQueue(label: "agentbar.phone-busy", qos: .userInitiated)

    /// As `wantMac`: at once, then every five seconds until fifteen have passed.
    static func want(by peer: PhoneHub.Peer, since: Double?) {
        let isNew = !watching.contains { $0.peer === peer }
        watching.removeAll { $0.peer == nil || $0.peer === peer }
        watching.append(Watcher(peer: peer, until: Date().addingTimeInterval(PhoneCockpit.patience), since: since))
        if isNew { measure() }
        guard beat == nil else { return }
        beat = Timer.scheduledTimer(withTimeInterval: PhoneCockpit.every, repeats: true) { _ in
            watching.removeAll { $0.peer == nil || $0.until < Date() }
            watching.isEmpty ? rest() : measure()
        }
    }

    static func left(_ peer: PhoneHub.Peer) { watching.removeAll { $0.peer == nil || $0.peer === peer } }

    private static func rest() {
        beat?.invalidate(); beat = nil
        queue.async { reader.rest() }
    }

    private static func measure() {
        // On a Mac with too much to do the one before may still be under way.
        guard !measuring else { return }
        measuring = true
        let owners = PhoneHub.shared.sessions().compactMap(owner)
        queue.async {
            let m = reader.read(owners: owners)
            DispatchQueue.main.async {
                measuring = false
                guard var m else { return }
                for i in watching.indices {
                    m.course = MacCourse.shared.after(watching[i].since)
                    watching[i].since = m.course.last?.t ?? watching[i].since
                    watching[i].peer?.send(.machine(m))
                }
            }
        }
    }

    /// Nil for one that runs elsewhere. Named as its page on the phone is.
    static func owner(_ s: Session) -> MachineLoad.Owner? {
        guard let o = AgentPorts.Owner(s) else { return nil }
        let agent = s.agent.name, project = s.project.isEmpty ? (s.cwd as NSString).lastPathComponent : s.project
        return .init(id: o.id, pid: o.pid, cwd: o.cwd, ts: o.ts, name: project.isEmpty ? agent : project, agent: s.agentID, agentName: agent)
    }
}

/// How busy the Mac was, minute by minute, for the last three hours: one call to the kernel
/// a minute, while the iPhone app is switched on. In memory only. Main queue only.
final class MacCourse {
    static let shared = MacCourse()
    static let every: TimeInterval = 60, most = 180
    private(set) var moments: [LinkMachine.Moment] = []
    private var last: CPULoad.Ticks?
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        last = CPULoad.ticks()
        let t = Timer(timeInterval: Self.every, repeats: true) { [weak self] _ in
            if let now = CPULoad.ticks() { self?.add(now, at: Date().timeIntervalSince1970) }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() { timer?.invalidate(); timer = nil; last = nil; moments = [] }

    func add(_ now: CPULoad.Ticks, at t: Double) {
        if let a = last, let p = CPULoad.percent(from: a, to: now) { moments = Array((moments + [.init(t: t, cpu: (p * 10).rounded() / 10)]).suffix(Self.most)) }
        last = now
    }
    func after(_ t: Double?) -> [LinkMachine.Moment] { t.map { t in moments.filter { $0.t > t } } ?? moments }
}
