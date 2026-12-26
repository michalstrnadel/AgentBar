import AppKit
import UniformTypeIdentifiers

/// While You Were Away: the report over a span — since the person last left the
/// Mac, overnight, or the last day — one line per session with what it did, and a
/// click on a line opens that session's page. In Your Day's window, opened only by
/// a click (the menu's **While You Were Away…**, Your Day's Share menu); nothing
/// opens it on a schedule or on coming back (CLAUDE.md rule 2).
///
/// Its image leaves the Mac the way Your Day's card does: project names only when
/// the person ticks **Include Project Names**, and never a prompt, a path or code.
extension WrapWindow {
    func showAway() {
        let page = AwayPage()
        let spans = AwayPage.spans(now: Date().timeIntervalSince1970)
        page.span = spans.first!.1
        let pane = showPage(page, title: "While You Were Away") { pane in
            let seg = NSSegmentedControl(labels: spans.map(\.0), trackingMode: .selectOne,
                                         target: page, action: #selector(AwayPage.spanChanged(_:)))
            seg.selectedSegment = 0
            seg.controlSize = .small
            page.spanChoices = spans.map(\.1)
            pane.controls.addArrangedSubview(seg)
            let share = NSButton(title: "Share", image: NSImage(systemSymbolName: "square.and.arrow.up",
                                                                accessibilityDescription: nil)!,
                                 target: page, action: #selector(AwayPage.showShareMenu(_:)))
            share.bezelStyle = .rounded
            share.controlSize = .small
            share.imagePosition = .imageLeading
            pane.controls.addArrangedSubview(share)
        }
        page.pane = pane
        page.reload()
    }

    @objc func openAwayFromMenu(_ sender: Any?) { showAway() }
}

extension MenuBuilder {
    /// While You Were Away…: the report, opened from here and nowhere on its own.
    static func awayReportRow() -> NSMenuItem {
        let item = NSMenuItem(title: "While You Were Away…", action: #selector(WrapWindow.openAwayFromMenu(_:)),
                              keyEquivalent: "")
        item.target = WrapWindow.shared
        item.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: nil)
        item.toolTip = "What every session did since you left, or overnight: finished, failed, waiting, what changed, what it spent"
        return item
    }
}

final class AwayPage: WrapDrawnPage {
    var model = AwayReport(since: 0, until: 0) { didSet { needsDisplay = true } }
    /// The same in a few sentences, as the iPhone says it (`LinkSince`). Nil while it is read.
    var facts: LinkSince? { didSet { needsDisplay = true } }
    var span: AwayReport.Span = .overnight
    var spanChoices: [AwayReport.Span] = []
    var loading = false
    /// Drawing for an image: no project names unless asked for, as on Your Day's
    /// card, and no command a trip quoted.
    var redacted = false
    weak var pane: WrapPagePane?
    private var ticket = 0
    /// Off by default: an image you post should not name your private repositories.
    private var exportNames = false

    /// The spans on offer: since you left (when an absence was seen), overnight,
    /// the last day.
    static func spans(now: TimeInterval) -> [(String, AwayReport.Span)] {
        var out: [(String, AwayReport.Span)] = []
        if let last = AwaySpans.last { out.append(("Since you left", .sinceAway(from: last.from, to: last.to))) }
        out.append(("Overnight", .overnight))
        out.append(("24 hours", .day))
        return out
    }

    @objc func spanChanged(_ sender: NSSegmentedControl) {
        guard spanChoices.indices.contains(sender.selectedSegment) else { return }
        span = spanChoices[sender.selectedSegment]
        reload()
    }

    func reload() {
        ticket += 1
        let t = ticket, span = self.span
        loading = true
        let (since, until) = span.bounds(now: Date().timeIntervalSince1970)
        model = AwayReport(since: since, until: until)
        facts = nil
        let sessions = AgentActions.currentSessions(), live = sessions.map(AwayReport.Live.init)
        let now = SinceFacts.Now(sessions: sessions, requests: PhoneHub.shared.requests())
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = AwayReport.make(since: since, until: until, history: HistoryStore.read(),
                                         live: live, ledger: DecisionLedger.all())
            DispatchQueue.main.async {
                guard let self, t == self.ticket else { return }
                self.loading = false
                self.model = report
                self.pane?.relayout()
            }
            // After the numbers: it reads the end of each transcript.
            let facts = SinceFacts.make(report, now: now)
            DispatchQueue.main.async {
                guard let self, t == self.ticket else { return }
                self.facts = facts
                self.pane?.relayout()
            }
        }
    }

    // MARK: - Share

    @objc func showShareMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let copy = NSMenuItem(title: "Copy Image", action: #selector(copyImage), keyEquivalent: "")
        copy.target = self
        menu.addItem(copy)
        let save = NSMenuItem(title: "Save Image…", action: #selector(saveImage), keyEquivalent: "")
        save.target = self
        menu.addItem(save)
        menu.addItem(.separator())
        let names = NSMenuItem(title: "Include Project Names", action: #selector(toggleNames), keyEquivalent: "")
        names.target = self
        names.state = exportNames ? .on : .off
        menu.addItem(names)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func toggleNames() { exportNames.toggle() }

    /// The report as it leaves the Mac: a fresh page, drawn at the card's width.
    func exportImage() -> Data? {
        let copy = AwayPage()
        copy.model = model
        copy.facts = facts
        copy.span = span
        copy.redacted = !exportNames
        return copy.bitmap(width: 720).flatMap(WrapExport.png)
    }

    @objc private func copyImage() {
        guard !loading, let data = exportImage() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
    }

    @objc private func saveImage() {
        guard !loading, let data = exportImage() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "While you were away.png"
        guard let window else { return }
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            try? data.write(to: url)
        }
    }

    // MARK: - Height

    override func fittingHeight(width: CGFloat) -> CGFloat {
        var h: CGFloat = 8 + 30 + 20 + 26 + 66 + 30
        if model.stops + model.rewinds > 0 || !model.otherTrips.isEmpty { h += 22 + CGFloat(model.otherTrips.count) * 18 }
        h += leadHeight(width - margin * 2)
        h += 36
        for r in model.rows { h += rowHeight(r) }
        if model.rows.isEmpty { h += 40 }
        return max(h + 50, 460)
    }

    private static let leadFont = NSFont.systemFont(ofSize: 14)
    private var lead: [String] { facts?.sentences(names: !redacted).map(\.text) ?? [] }
    private func leadHeight(_ w: CGFloat) -> CGFloat {
        lead.isEmpty ? 0 : lead.reduce(20) { $0 + Self.textHeight($1, Self.leadFont, width: min(w, 560)) + 4 }
    }

    private func rowHeight(_ r: AwayReport.Row) -> CGFloat { 46 + CGFloat(r.trips.count) * 18 }

    // MARK: - Drawing

    override func drawPage(width w: CGFloat) {
        var y: CGFloat = 8
        y += text("While you were away", .systemFont(ofSize: 22, weight: .semibold), WrapStyle.ink, y: y, width: w)
        y += 6
        let from = Date(timeIntervalSince1970: model.since), to = Date(timeIntervalSince1970: model.until)
        let hours = max(0, model.until - model.since) / 3600
        let length = hours >= 1 ? String(format: hours < 10 ? "%.1f h" : "%.0f h", hours)
            : "\(Int(hours * 60)) min"
        y += text("\(WrapDrawnPage.dayClock.string(from: from)) – \(WrapDrawnPage.when(to, now: from == to ? to : Date())) · \(length)",
                  .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w, oneLine: true)
        y += 26

        for s in lead { y += text(s, Self.leadFont, WrapStyle.ink, y: y, width: min(w, 560)) + 4 }
        if !lead.isEmpty { y += 20 }

        let files = model.filesChanged
        y = figures([
            ("Finished", "\(model.done + model.failed)",
             model.failed > 0 ? "\(model.failed) failed" : (loading ? "reading…" : "none failed")),
            ("Waiting on you", "\(model.waiting)", model.working > 0 ? "\(model.working) still working" : "nothing else running"),
            ("Answered", "\(model.byYou + model.byRules)", "\(model.byYou) by you · \(model.byRules) by your rules"),
            ("Spent", model.cost.map(CostSummary.dollars) ?? "—",
             files > 0 ? "\(files) file\(files == 1 ? "" : "s") changed" : (model.cost == nil ? "not measured" : "")),
        ], y: y, width: w)
        y += 24

        if model.stops + model.rewinds > 0 || !model.otherTrips.isEmpty {
            var parts: [String] = []
            if model.stops > 0 { parts.append("stopped \(model.stops)×") }
            if model.rewinds > 0 { parts.append("\(model.rewinds) rewind\(model.rewinds == 1 ? "" : "s")") }
            if !parts.isEmpty {
                y += text(parts.joined(separator: " · ").prefix(1).uppercased() + parts.joined(separator: " · ").dropFirst(),
                          .systemFont(ofSize: 12), WrapStyle.removed, y: y, width: w)
                y += 6
            }
            for t in model.otherTrips {
                y += text(redacted ? AwayReport.shortTrip(t) : t, .systemFont(ofSize: 12), WrapStyle.removed,
                          y: y, width: w, oneLine: true)
                y += 4
            }
            y += 10
        }

        y = heading("Sessions", y: y, width: w, trailing: redacted ? nil : (model.rows.isEmpty ? nil : "click one for its page"))
        guard !model.rows.isEmpty else {
            text(loading ? "Reading the record…" : "No session finished, failed or waited on you in this span.",
                 .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w)
            return
        }
        for (i, r) in model.rows.enumerated() {
            let h = rowHeight(r)
            let rect = CGRect(x: margin - 10, y: y - 6, width: w + 20, height: h - 4)
            if !redacted {
                if hovered == hotspots.count {
                    WrapStyle.hairline.withAlphaComponent(0.6).setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                }
                let subject = r.subject
                hotspots.append((rect, { WrapWindow.shared.showSession(subject) }))
            }
            drawRow(r, index: i, y: y, width: w)
            y += h
        }
        window?.invalidateCursorRects(for: self)
    }

    private func drawRow(_ r: AwayReport.Row, index: Int, y: CGFloat, width w: CGFloat) {
        let name = redacted ? "Project \(index + 1)" : (r.project.isEmpty ? r.agentDisplayName : r.project)
        let outcome = AwayReport.outcomeWord(r.outcome)
        let ow = textWidth(outcome, .systemFont(ofSize: 12, weight: .medium))
        let strong = r.outcome == .failed || r.outcome == .waiting
        text(name, .systemFont(ofSize: 13, weight: .semibold), WrapStyle.ink, y: y, width: w - ow - 140, oneLine: true)
        let nw = min(textWidth(name, .systemFont(ofSize: 13, weight: .semibold)), w - ow - 140)
        text(r.agentDisplayName, .systemFont(ofSize: 12), WrapStyle.secondary, x: margin + nw + 8, y: y + 1,
             width: 130, oneLine: true)
        text(outcome, .systemFont(ofSize: 12, weight: strong ? .semibold : .medium), strong ? WrapStyle.ink : WrapStyle.secondary,
             y: y + 1, width: w, align: .right, oneLine: true)

        var facts: [String] = []
        if let c = r.change { facts.append("+\(c.added) −\(c.removed) · \(c.files) file\(c.files == 1 ? "" : "s")") }
        if r.byYou > 0 { facts.append("you answered \(r.byYou)") }
        if r.byRules > 0 { facts.append("your rules answered \(r.byRules)") }
        if let c = r.costUsd { facts.append(CostSummary.dollars(c)) }
        else if let t = r.tokens, t > 0 { facts.append("\(UsageCenter.compact(t)) tokens") }
        facts.append(WrapDrawnPage.when(Date(timeIntervalSince1970: r.at)))
        text(facts.joined(separator: " · "), .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular), WrapStyle.secondary,
             y: y + 20, width: w, oneLine: true)
        var ty = y + 38
        for t in r.trips {
            text(redacted ? AwayReport.shortTrip(t) : t, .systemFont(ofSize: 11.5), WrapStyle.removed, y: ty, width: w, oneLine: true)
            ty += 18
        }
    }
}
