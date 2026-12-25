import AppKit

/// The Session page: one session at length, in Your Day's window — what it changed
/// (this turn, or since it began), its project's rewind points, the stops and trips
/// that hit it, the commands it ran, the approvals answered for it, what it cost.
///
/// Opened only by a click: a row's **Session Details…**, or a row of the While You
/// Were Away report. It reads and draws; the one thing it can lead to is the Rewind
/// page, where going back is still a held button (CLAUDE.md rules 2 and 3).
extension WrapWindow {
    func showSession(_ subject: SessionDetail.Subject) {
        let page = SessionPage()
        page.model = SessionDetail(subject: subject)
        page.loading = true
        var scope: NSSegmentedControl?
        let pane = showPage(page, title: "Session") { pane in
            let seg = NSSegmentedControl(labels: ["This turn", "Whole session"], trackingMode: .selectOne,
                                         target: page, action: #selector(SessionPage.scopeChanged(_:)))
            seg.selectedSegment = 0
            seg.controlSize = .small
            scope = seg
            pane.controls.addArrangedSubview(seg)
            if subject.isLocal, !subject.id.isEmpty {
                let rewind = NSButton(title: "Rewind…", target: page, action: #selector(SessionPage.openRewind))
                rewind.bezelStyle = .rounded
                rewind.controlSize = .small
                rewind.toolTip = "Open the project's points and go back to one (held)"
                pane.controls.addArrangedSubview(rewind)
            }
        }
        _ = scope
        page.pull = PullRequests.shared.pull(for: subject.id)
        DispatchQueue.global(qos: .userInitiated).async { [weak pane, weak page] in
            let detail = SessionDetail.load(subject)
            DispatchQueue.main.async {
                guard let page, let pane else { return }
                page.model = detail
                page.loading = false
                pane.relayout()
            }
        }
    }

    @objc func openSessionFromMenu(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? Session { showSession(SessionDetail.Subject(s)) }
        else if let s = sender.representedObject as? SessionDetail.Subject { showSession(s) }
    }
}

/// **Session Details…** on a row's right-click menu, beside Replay and Rewind.
enum SessionMenu {
    static func item(for s: Session) -> NSMenuItem? {
        guard !s.id.isEmpty else { return nil }
        let item = NSMenuItem(title: "Session Details…", action: #selector(WrapWindow.openSessionFromMenu(_:)),
                              keyEquivalent: "")
        item.target = WrapWindow.shared
        item.representedObject = s
        item.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil)
        item.toolTip = "What this session changed, the commands it ran, its rewind points, trips and approvals."
        return item
    }

    static func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard let item = item(for: s) else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        out.addItem(item)
        return out
    }
}

final class SessionPage: WrapDrawnPage {
    var model = SessionDetail(subject: .init(id: "", agent: "")) { didSet { needsDisplay = true } }
    var loading = false
    /// Its branch's pull request, where AgentBar may ask (`PullRequests`).
    var pull: LinkPull?
    /// This turn's changes, or the whole session's.
    var wholeSession = false { didSet { (superview?.superview?.superview as? WrapPagePane)?.relayout() } }
    var now = Date()
    /// Files that are open, and their lines once they are read (`WrapWindow+SessionLines`).
    var unfolded: Set<String> = []
    var fileLines: [String: ChangedLines] = [:]
    var laidOut: [String: (columns: Int, rows: [Row?])] = [:]
    var fileRows: [(SessionDetail.FileChange, CGRect)] = []
    /// Off the main queue, a `node`; `then` on it. Replaced in tests.
    var read: (_ cwd: String, _ session: String, _ whole: Bool, _ file: String, _ then: @escaping (ChangedLines) -> Void) -> Void = { cwd, session, whole, file, then in
        DispatchQueue.global(qos: .userInitiated).async {
            let l = ChangedLines.load(cwd: cwd, session: session, whole: whole, file: file)
            DispatchQueue.main.async { then(l) }
        }
    }

    static let maxFiles = 14
    static let maxCommands = 30
    static let maxApprovals = 10

    @objc func scopeChanged(_ sender: NSSegmentedControl) { wholeSession = sender.selectedSegment == 1 }

    @objc func openRewind() {
        let s = model.subject
        WrapWindow.shared.showRewind(target: Rewind.Target(id: s.id, cwd: s.cwd, project: s.project))
    }

    private var shownChanges: SessionDetail.Changes? { wholeSession ? model.overall : model.turn }

    // MARK: - Height

    override func fittingHeight(width: CGFloat) -> CGFloat {
        let w: CGFloat = width - margin * 2
        var h: CGFloat = 8 + 30 + 20 + 22 + 30 + 66 + 36
        if !model.subject.prompt.isEmpty { h += 20 }
        if pull != nil { h += 22 }
        let files = min(shownChanges?.files.count ?? 0, Self.maxFiles)
        h += 36 + max(CGFloat(files) * 22, 40) + 30
        h += 36 + 60 + 20
        h += model.events.isEmpty ? 0 : 36 + CGFloat(model.events.count) * 22 + 20
        let cmds = model.commands.prefix(Self.maxCommands)
        // Spelled out with types: as one closure expression it took the CI
        // runner's type checker past its time limit.
        var cmdsHeight: CGFloat = 0
        for c in cmds {
            let external: CGFloat = CGFloat(c.external.count) * 16
            let unprotected: CGFloat = (c.risky && !c.protected) ? 16 : 0
            cmdsHeight += 22 + external + unprotected
        }
        h += 36 + max(cmdsHeight, 40) + 20
        h += model.approvals.isEmpty ? 0 : 36 + CGFloat(min(model.approvals.count, Self.maxApprovals)) * 22 + 20
        for f in shownChanges?.files.prefix(Self.maxFiles) ?? [] { h += linesHeight(f, width: w) }
        return max(h + 40, 480)
    }

    // MARK: - Drawing

    override func drawPage(width w: CGFloat) {
        let s = model.subject
        var y: CGFloat = 8
        y += text(s.project.isEmpty ? s.agentDisplayName : s.project, .systemFont(ofSize: 22, weight: .semibold),
                  WrapStyle.ink, y: y, width: w, oneLine: true)
        y += 6
        var sub = [s.agentDisplayName]
        if let m = Self.modelName(s.model) { sub.append(m) }
        if s.startedAt > 0 { sub.append("started " + WrapDrawnPage.when(Date(timeIntervalSince1970: s.startedAt), now: now)) }
        if s.endedAt > 0 { sub.append("ended " + WrapDrawnPage.when(Date(timeIntervalSince1970: s.endedAt), now: now)) }
        if !s.state.isEmpty { sub.append(Self.stateWord(s.state)) }
        y += text(sub.joined(separator: " · "), .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w, oneLine: true)
        if !s.prompt.isEmpty {
            y += 4
            y += text("“\(s.prompt)”", .systemFont(ofSize: 12), WrapStyle.tertiary, y: y, width: w, oneLine: true)
        }
        if let pull {
            y += 6
            let font = NSFont.systemFont(ofSize: 12, weight: .medium), wide = textWidth(pull.text, font)
            hotspots.append((CGRect(x: margin - 4, y: y - 4, width: wide + 8, height: 24), { PullOpener.open(pull) }))
            y += text(pull.text, font, WrapStyle.ink, y: y, width: wide + 2, oneLine: true)
        }
        y += 26

        y = figures([
            ("This turn", model.turn.map { "+\($0.added) −\($0.removed)" } ?? "—",
             model.turn.map { "\($0.total) file\($0.total == 1 ? "" : "s")" } ?? (model.isProtected ? "no turn point yet" : "not kept here")),
            ("Since it began", model.overall.map { "+\($0.added) −\($0.removed)" } ?? "—",
             model.overall.map { "\($0.total) file\($0.total == 1 ? "" : "s")" } ?? ""),
            ("Spent", s.costUsd.map(CostSummary.dollars) ?? "—",
             s.tokens.map { "\(UsageCenter.compact($0)) tokens" } ?? (s.costUsd == nil ? "not measured" : "")),
            ("Approvals", "\(model.approvals.filter { $0.decision != "watch" }.count)",
             model.approvals.isEmpty ? "none asked" : "\(model.byYou) by you · \(model.byRules) by your rules"),
        ], y: y, width: w)
        y += 30

        y = drawChanges(y: y, width: w)
        y = drawPoints(y: y, width: w)
        y = drawEvents(y: y, width: w)
        y = drawCommands(y: y, width: w)
        _ = drawApprovals(y: y, width: w)
    }

    private func drawChanges(y y0: CGFloat, width w: CGFloat) -> CGFloat {
        let c = shownChanges
        fileRows = []
        var y = heading(wholeSession ? "Changed since it began" : "Changed this turn", y: y0, width: w,
                        trailing: c.map { "since " + WrapDrawnPage.when($0.since, now: now) })
        guard let c, !c.isEmpty else {
            let why = loading ? "Reading the project…"
                : !model.subject.isLocal ? "A cloud session: its files are not on this Mac."
                : model.engineMissing ? "The rewind engine did not answer: is node installed, and are the hooks up to date?"
                : !model.isProtected ? "Not a git project, so nothing is kept to compare against."
                : model.busy ? "The project was busy just now; open the page again in a moment."
                : c == nil ? "No point of this session's yet to compare against." : "Nothing changed."
            y += text(why, .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w)
            return y + 34
        }
        let biggest = max(c.files.map { $0.added + $0.removed }.max() ?? 1, 1)
        let mono = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let figureW: CGFloat = 110, barW: CGFloat = 60
        for f in c.files.prefix(Self.maxFiles) {
            let row = CGRect(x: margin - 8, y: y - 3, width: w + 16, height: 22)
            if hovered == hotspots.count { WrapStyle.hairline.withAlphaComponent(0.5).setFill(); NSBezierPath(roundedRect: row, xRadius: 5, yRadius: 5).fill() }
            hotspots.append((row, { [weak self] in self?.toggle(f) }))
            fileRows.append((f, row))
            text(unfolded.contains(key(f)) ? "▾" : "▸", .systemFont(ofSize: 12), WrapStyle.tertiary, x: margin, y: y - 1, width: 12, oneLine: true)
            text(f.status, .monospacedSystemFont(ofSize: 11, weight: .medium), WrapStyle.tertiary, x: margin + 14, y: y,
                 width: 14, oneLine: true)
            text(f.was.map { "\($0) → \(f.path)" } ?? f.path, mono, WrapStyle.ink, x: margin + 34, y: y, width: w - 34 - figureW - barW - 16, oneLine: true,
                 truncation: .byTruncatingHead)
            let figure = f.binary ? "binary" : "+\(f.added) −\(f.removed)"
            text(figure, .monospacedDigitSystemFont(ofSize: 11, weight: .regular), WrapStyle.secondary,
                 x: margin + w - figureW - barW - 8, y: y, width: figureW, align: .right, oneLine: true)
            // How much of the change this file is, as a hairline bar: ink, no colour.
            let bar = CGRect(x: margin + w - barW, y: y + 6, width: barW, height: 3)
            WrapStyle.hairline.setFill(); bar.fill()
            WrapStyle.ink.withAlphaComponent(0.7).setFill()
            CGRect(x: bar.minX, y: bar.minY, width: max(2, bar.width * CGFloat(f.added + f.removed) / CGFloat(biggest)),
                   height: bar.height).fill()
            y = drawLines(f, y: y + 22, width: w)
        }
        if c.files.count > Self.maxFiles || c.hidden > 0 {
            let more = c.total - min(c.files.count, Self.maxFiles)
            y += text("and \(more) more file\(more == 1 ? "" : "s")", .systemFont(ofSize: 11), WrapStyle.tertiary, y: y, width: w)
        }
        y += 6
        y += text("Counts every change in the project since then, another session's included.",
                  .systemFont(ofSize: 11), WrapStyle.tertiary, y: y, width: w)
        return y + 30
    }

    private func drawPoints(y y0: CGFloat, width w: CGFloat) -> CGFloat {
        let own = model.ownPoints
        var y = heading("Rewind points", y: y0, width: w,
                        trailing: model.points.isEmpty ? nil : "\(own.count) of its own · \(model.points.count) in the project")
        guard !model.points.isEmpty else {
            y += text(model.isProtected || loading ? "No points yet."
                      : model.engineMissing ? "Not read: the rewind engine did not answer."
                      : "None: rewind keeps points for git projects only.",
                      .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w)
            return y + 34
        }
        // One hairline, the project's points as short ticks: this session's in ink,
        // the others' grey. Oldest on the left.
        let line = CGRect(x: margin, y: y + 18, width: w, height: 1)
        WrapStyle.hairline.setFill(); line.fill()
        let dates = model.points.map(\.date.timeIntervalSince1970)
        let lo = dates.min() ?? 0, hi = max(dates.max() ?? 1, lo + 1)
        for p in model.points.reversed() {
            let x = margin + w * CGFloat((p.date.timeIntervalSince1970 - lo) / (hi - lo))
            let mine = p.session == model.subject.id
            (mine ? WrapStyle.ink : WrapStyle.tertiary).setFill()
            CGRect(x: x - 0.75, y: y + (mine ? 8 : 12), width: 1.5, height: mine ? 21 : 13).fill()
        }
        if let first = model.points.last, let last = model.points.first {
            text(WrapDrawnPage.when(first.date, now: now), .systemFont(ofSize: 10), WrapStyle.tertiary, y: y + 32, width: w)
            text(WrapDrawnPage.when(last.date, now: now), .systemFont(ofSize: 10), WrapStyle.tertiary, y: y + 32,
                 width: w, align: .right)
        }
        y += 52
        let lastOwn = own.first.map { "last of its own " + Rewind.ago($0.date, now: now) } ?? "none of its own yet"
        y += text("Each turn and each command that changes files in place leaves a point; \(lastOwn). Rewind… goes back to one, held.",
                  .systemFont(ofSize: 11), WrapStyle.tertiary, y: y, width: w)
        return y + 26
    }

    private func drawEvents(y y0: CGFloat, width w: CGFloat) -> CGFloat {
        guard !model.events.isEmpty else { return y0 }
        var y = heading("Stops and trips", y: y0, width: w)
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let col = (model.events.map { textWidth(WrapDrawnPage.when($0.at, now: now), timeFont) }.max() ?? 40) + 12
        for e in model.events {
            text(WrapDrawnPage.when(e.at, now: now), timeFont, WrapStyle.tertiary, y: y, width: col, oneLine: true)
            // Red is kept for stops and trips, and only for them.
            let colour = e.kind == "trip" || e.kind == "stop" ? WrapStyle.removed : WrapStyle.ink
            text(e.text, .systemFont(ofSize: 12), colour, x: margin + max(col, 52), y: y, width: w - max(col, 52), oneLine: true)
            y += 22
        }
        return y + 20
    }

    private func drawCommands(y y0: CGFloat, width w: CGFloat) -> CGFloat {
        let flagged = model.flaggedCommands.count
        var y = heading("Commands", y: y0, width: w,
                        trailing: model.commands.isEmpty ? nil
                            : "\(model.commands.count) on the tape" + (flagged > 0 ? " · \(flagged) to look at" : ""))
        guard !model.commands.isEmpty else {
            y += text(loading ? "Reading the tape…"
                      : model.isProtected ? "No shell commands on the tape for this session."
                      : model.engineMissing ? "Not read: the rewind engine did not answer."
                      : "The tape is kept for git projects only.",
                      .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w)
            return y + 34
        }
        let mono = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        for c in model.commands.prefix(Self.maxCommands) {
            text(WrapDrawnPage.clock.string(from: c.at), .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                 WrapStyle.tertiary, y: y, width: 44, oneLine: true)
            text(c.text, mono, c.isFlagged ? WrapStyle.ink : WrapStyle.secondary, x: margin + 52, y: y,
                 width: w - 52, oneLine: true)
            y += 22
            if c.risky && !c.protected {
                text("ran without a rewind point" + (c.why.isEmpty ? "" : " (\(c.why))"), .systemFont(ofSize: 11),
                     WrapStyle.secondary, x: margin + 52, y: y - 4, width: w - 52, oneLine: true)
                y += 16
            }
            for hint in c.external {
                text("not undone by a rewind: " + hint, .systemFont(ofSize: 11), WrapStyle.secondary,
                     x: margin + 52, y: y - 4, width: w - 52, oneLine: true)
                y += 16
            }
        }
        if model.commands.count > Self.maxCommands {
            y += text("\(model.commands.count - Self.maxCommands) older on the tape · \(Brand.cliName) session \(String(model.subject.id.prefix(8)))",
                      .systemFont(ofSize: 11), WrapStyle.tertiary, y: y, width: w)
        }
        return y + 20
    }

    private func drawApprovals(y y0: CGFloat, width w: CGFloat) -> CGFloat {
        guard !model.approvals.isEmpty else { return y0 }
        var y = heading("Approvals", y: y0, width: w)
        for r in model.approvals.prefix(Self.maxApprovals) {
            let at = Date(timeIntervalSince1970: r.ts)
            text(WrapDrawnPage.clock.string(from: at), .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                 WrapStyle.tertiary, y: y, width: 44, oneLine: true)
            let who = r.via == "rule" ? "rule" + (r.rule.isEmpty ? "" : " \(r.rule)")
                : r.via == "claude" ? "Claude Code" : r.via == "phone" ? "you, by phone" : "you"
            let verdict = "\(Self.decisionWord(r.decision)) · \(who)"
            let vw = textWidth(verdict, .systemFont(ofSize: 11))
            text(r.display.isEmpty ? r.shape : r.display, .systemFont(ofSize: 12), WrapStyle.ink, x: margin + 52, y: y,
                 width: w - 52 - vw - 12, oneLine: true)
            text(verdict, .systemFont(ofSize: 11), WrapStyle.secondary, y: y + 1, width: w, align: .right, oneLine: true)
            y += 22
        }
        return y + 20
    }

    // MARK: - Words

    static func decisionWord(_ d: String) -> String {
        switch d {
        case "allow": return "allowed"
        case "deny": return "denied"
        case "watch": return "watched"
        default: return d
        }
    }

    static func stateWord(_ s: String) -> String {
        switch s {
        case "thinking", "tool": return "working"
        case "permission": return "needs approval"
        case "question": return "waiting on you"
        case "error": return "failed"
        default: return s
        }
    }

    static func modelName(_ m: String) -> String? {
        let t = m.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : ModelPrices.displayName(t)
    }
}
