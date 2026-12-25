import Foundation
import WidgetKit

/// Keeps `~/.agentbar/widget/widget.json` (`WidgetFeed`) up to date from the live
/// stores, and tells WidgetKit when a widget has something new to draw.
///
/// Fed from the same places every other surface is (`AppDelegate`): the session
/// poll, the usage refresh, the cost ledger. It never reads a store's files itself.
///
/// Reloads are a budget macOS hands out per day, so they are spent on what a person
/// glancing at the desktop would notice: who waits on them changes at once (a few
/// seconds of coalescing), everything else at most every couple of minutes. The
/// file itself is rewritten whenever its content changes, and its time every few
/// minutes, so a widget can tell an idle afternoon from an app that has quit.
final class WidgetFeedWriter {
    static let shared = WidgetFeedWriter()

    static var url: URL { WidgetFeed.url(root: AgentBarHome.root()) }

    /// Coalesces a burst of store updates into one write.
    static let settle: TimeInterval = 1
    /// The time in the file is refreshed at least this often, with no reload.
    static let heartbeat: TimeInterval = 5 * 60
    /// The least time between two reloads when who-waits changed, and otherwise.
    static let urgentGap: TimeInterval = 5
    static let routineGap: TimeInterval = 120

    private var sessions: [Session] = []
    private var pending: DispatchWorkItem?
    private var lastContent: WidgetFeed?
    private var lastWrite = Date.distantPast
    private var lastReload = Date.distantPast
    private var reloadedFor: WidgetFeed?
    private var trailingReload: DispatchWorkItem?
    private let io = DispatchQueue(label: "agentbar.widget-feed", qos: .utility)
    private var heartbeatTimer: Timer?

    /// Main thread only, like the stores that call it.
    func sessionsChanged(_ sessions: [Session]) {
        self.sessions = sessions
        schedule()
    }

    func usageChanged() { schedule() }
    func costChanged() { schedule() }

    func start() {
        guard heartbeatTimer == nil else { return }
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: Self.heartbeat, repeats: true) { [weak self] _ in
            self?.flush()
        }
        heartbeatTimer?.tolerance = 30
        schedule()
    }

    private func schedule() {
        guard pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.flush()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
    }

    private func flush(now: Date = Date()) {
        let feed = Self.make(sessions: sessions, readings: UsageCenter.shared.readings,
                             buckets: CostLedger.shared.snapshot, now: now)
        var content = feed
        content.ts = Date(timeIntervalSince1970: 0)
        let changed = content != lastContent
        guard changed || now.timeIntervalSince(lastWrite) >= Self.heartbeat else { return }
        lastContent = content
        lastWrite = now
        guard let data = feed.encoded() else { return }
        let url = Self.url
        io.async { Self.write(data, to: url) }
        if changed { requestReload(for: content, now: now) }
    }

    // MARK: - Reloads

    private func requestReload(for content: WidgetFeed, now: Date) {
        let gap = Self.reloadGap(from: reloadedFor, to: content)
        let due = lastReload.addingTimeInterval(gap)
        trailingReload?.cancel()
        if now >= due {
            reload(content, now: now)
            return
        }
        // Inside the gap: one reload at its end, for whatever is newest by then.
        let work = DispatchWorkItem { [weak self] in
            guard let self, let latest = self.lastContent else { return }
            self.reload(latest, now: Date())
        }
        trailingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + due.timeIntervalSince(now), execute: work)
    }

    private func reload(_ content: WidgetFeed, now: Date) {
        trailingReload = nil
        reloadedFor = content
        lastReload = now
        // Let the write queued just before this land first: the widget reads the file.
        io.async {
            DispatchQueue.main.async { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    /// Who is waiting on the person is the one thing a glance is for; the rest can wait.
    static func reloadGap(from old: WidgetFeed?, to new: WidgetFeed) -> TimeInterval {
        guard let old else { return urgentGap }
        let waiting: (WidgetFeed) -> [String] = { $0.agents.waitingRows.map(\.id) + ["\($0.agents.waiting)"] }
        return waiting(old) != waiting(new) ? urgentGap : routineGap
    }

    // MARK: - The feed, pure

    static func make(sessions: [Session], readings: [UsageCenter.Reading],
                     buckets: [CostLedger.Key: CostLedger.Bucket], now: Date = Date()) -> WidgetFeed {
        var feed = WidgetFeed(ts: now)

        let waiting = sessions.filter { $0.state.waitsOnHuman }
            .sorted { ($0.priority, $0.ts) > ($1.priority, $1.ts) }
        let working = sessions.filter { $0.state.isWorking }.sorted { $0.ts > $1.ts }
        feed.agents.waiting = waiting.count
        feed.agents.working = working.count
        feed.agents.total = sessions.count
        feed.agents.waitingRows = waiting.prefix(WidgetFeed.rowLimit).map(row)
        feed.agents.workingRows = working.prefix(WidgetFeed.rowLimit).map(row)

        feed.providers = readings.map { r in
            let windows = r.windows.filter { !$0.expired(now: now) }.map { w -> WidgetFeed.Window in
                let even = UsagePace.even(w, now: now)
                let fit = UsagePace.shared.forecast(provider: r.provider, window: w,
                                                    now: now.timeIntervalSince1970)
                return WidgetFeed.Window(name: w.name, used: min(100, max(0, w.usedPercent)),
                                         resetsAt: w.resetsAt, expected: even?.expected,
                                         runsOutAt: fit?.runsOutAt ?? even?.runsOutAt)
            }
            return WidgetFeed.Provider(name: r.provider, windows: windows,
                                       stale: r.isStale(now: now), note: r.note)
        }

        if !buckets.isEmpty {
            let today = CostSummary.make(buckets, days: 1, now: now)
            feed.spendToday = today.knownCost.map { ($0 * 100).rounded() / 100 }
            if feed.spendToday == nil { feed.tokensToday = today.tokens }
            feed.unpricedToday = today.unpricedTokens > 0
        }
        return feed
    }

    static func row(_ s: Session) -> WidgetFeed.Row {
        let project = s.project.isEmpty ? (s.cwd as NSString).lastPathComponent : s.project
        let what: String
        switch s.state {
        case .permission: what = s.permissionWord
        case .question: what = "asks a question"
        default: what = s.label.isEmpty ? "working" : s.label
        }
        return WidgetFeed.Row(id: s.id, agent: s.agent.name, project: String(project.prefix(40)),
                              what: String(what.prefix(60)))
    }

    // MARK: - Disk

    /// Atomic and private (0600), like everything else under the root.
    static func write(_ data: Data, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let tmp = url.appendingPathExtension("tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? fm.replaceItemAt(url, withItemAt: tmp)
        if !fm.fileExists(atPath: url.path) { try? fm.moveItem(at: tmp, to: url) }
    }
}
