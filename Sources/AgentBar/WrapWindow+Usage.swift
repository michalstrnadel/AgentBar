import AppKit

/// Usage: what the limits are doing, what the logs say was spent, and where it
/// went — a page in Your Day's window, borrowed the way Rewind borrows it, opened
/// only by a click (a meter on the island, the menu's **Usage Report…**). The
/// island keeps its one line; the depth lives here.
///
/// Paper and ink like the rest of the window. One drawn view inside a scroll view,
/// because the page is a document, not a form: nothing on it can be edited, and
/// the only control is the range.
extension WrapWindow {
    func showUsage() {
        leaveReplay()
        leaveRewind()
        leavePage()
        let window = hostWindow
        let pane: UsagePane
        if let current = UsagePane.current { pane = current } else {
            UsagePane.card = window.contentView
            pane = UsagePane(frame: window.contentView?.frame ?? NSRect(x: 0, y: 0, width: 720, height: 560))
            pane.onBack = { [weak self] in self?.leaveUsage() }
            window.contentView = pane
            UsagePane.current = pane
        }
        window.title = "Usage"
        pane.reload()
        CostLedger.shared.scan()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func openUsageFromMenu(_ sender: Any?) { showUsage() }

    func leaveUsage() {
        guard let pane = UsagePane.current, let window = pane.window, let card = UsagePane.card else { return }
        window.contentView = card
        window.title = "Your Day"
        UsagePane.current = nil
        UsagePane.card = nil
    }
}

final class UsagePane: NSView {
    fileprivate static var current: UsagePane?
    fileprivate static var card: NSView?

    var onBack: (() -> Void)?
    private let scroll = NSScrollView()
    private let page = UsagePage()
    private let range = NSSegmentedControl(labels: ["7 days", "30 days"], trackingMode: .selectOne,
                                           target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = WrapStyle.paper.cgColor

        let back = NSButton(title: "Your Day", image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)!,
                            target: self, action: #selector(goBack))
        back.bezelStyle = .inline
        back.isBordered = false
        back.contentTintColor = WrapStyle.secondary
        back.imagePosition = .imageLeading
        back.translatesAutoresizingMaskIntoConstraints = false

        range.selectedSegment = 1
        range.target = self
        range.action = #selector(rangeChanged)
        range.controlSize = .small
        range.translatesAutoresizingMaskIntoConstraints = false

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = page
        scroll.translatesAutoresizingMaskIntoConstraints = false

        addSubview(back)
        addSubview(range)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            back.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            range.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -36),
            range.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: back.bottomAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged),
                                               name: UsagePane.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    static let changed = Notification.Name("agentbar.usage.changed")

    @objc private func goBack() { onBack?(); WrapWindow.shared.show(.today) }
    @objc private func rangeChanged() { page.days = range.selectedSegment == 0 ? 7 : 30; reload() }
    @objc private func dataChanged() { reload() }

    func reload() {
        page.model = UsagePage.Model.current(days: page.days)
        page.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: page.fittingHeight(width: scroll.contentSize.width))
        page.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = page.fittingHeight(width: scroll.contentSize.width)
        if page.frame.width != scroll.contentSize.width || page.frame.height != h {
            page.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: h)
        }
    }
}

/// The page itself, drawn. Flipped, so it reads top to bottom like the document it is.
final class UsagePage: NSView {
    struct Model {
        var readings: [UsageCenter.Reading] = []
        var all = CostSummary()
        var perProvider: [(String, CostSummary)] = []
        var today = CostSummary()
        var scanning = false

        static func current(days: Int, now: Date = Date()) -> Model {
            let buckets = CostLedger.shared.snapshot
            var m = Model()
            m.readings = UsageCenter.shared.readings.filter { !$0.windows.isEmpty }
            m.all = CostSummary.make(buckets, days: days, now: now)
            m.today = CostSummary.make(buckets, days: 1, now: now)
            m.perProvider = ["Claude", "Codex"].map { ($0, CostSummary.make(buckets, provider: $0, days: days, now: now)) }
                .filter { $0.1.hasData }
            m.scanning = CostLedger.shared.scanning && buckets.isEmpty
            return m
        }
    }

    var model = Model() { didSet { needsDisplay = true } }
    var days = 30
    private var hoverDay: Int?
    private var chartRect: CGRect = .zero
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    private let margin: CGFloat = 36
    private let chartHeight: CGFloat = 120

    func fittingHeight(width: CGFloat) -> CGFloat {
        // Header + figures + chart + note, then the limits, then the two rankings.
        var h: CGFloat = 20 + 34 + 18 + 26 + 64 + chartHeight + 60
        h += CGFloat(ProviderStatus.shared.trouble.count) * 22
        for r in model.readings { h += 34 + CGFloat(r.windows.count) * 74 }
        h += 50 + CGFloat(max(min(model.all.models.count, 5), min(model.all.projects.count, 6))) * 22 + 60
        return max(h, 400)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let n = model.all.days.count
        var next: Int?
        if chartRect.insetBy(dx: 0, dy: -10).contains(p), n > 0 {
            next = min(n - 1, max(0, Int((p.x - chartRect.minX) / (chartRect.width / CGFloat(n)))))
        }
        if next != hoverDay { hoverDay = next; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { if hoverDay != nil { hoverDay = nil; needsDisplay = true } }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        WrapStyle.paper.setFill()
        bounds.fill()
        let w = bounds.width - margin * 2
        var y: CGFloat = 8

        y += text("Usage", .systemFont(ofSize: 22, weight: .semibold), WrapStyle.ink, y: y, width: w)
        y += 4
        let sub = model.scanning
            ? "Reading this Mac's agent logs for the first time…"
            : "Limits from the providers · spend estimated at API list prices from the logs on this Mac"
        y += text(sub, .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w)
        // Only while a provider is having trouble: "all operational" is not news.
        for st in ProviderStatus.shared.trouble {
            y += 6
            y += text("\(st.provider): \(st.description)", .systemFont(ofSize: 12, weight: .medium), WrapStyle.ink, y: y, width: w)
        }
        y += 26

        y = drawSpend(y: y, width: w)
        y += 34
        y = drawLimits(y: y, width: w)
        y += 20
        drawRankings(y: y, width: w)
    }

    private func drawSpend(y y0: CGFloat, width w: CGFloat) -> CGFloat {
        var y = y0
        let all = model.all
        let figures: [(String, String, String)] = [
            ("Today", model.today.spent, Self.under(model.today)),
            ("Last \(days) days", all.spent, Self.under(all)),
            ("Per active day", perActiveDay(all),
             "\(all.days.filter { $0.tokens > 0 }.count) of \(days) days"),
        ]
        let col = w / CGFloat(figures.count)
        for (i, f) in figures.enumerated() {
            let x = margin + CGFloat(i) * col
            text(f.0, .systemFont(ofSize: 11, weight: .medium), WrapStyle.secondary, x: x, y: y, width: col)
            text(f.1, .monospacedDigitSystemFont(ofSize: 24, weight: .semibold), WrapStyle.ink, x: x, y: y + 16, width: col)
            text(f.2, .systemFont(ofSize: 11), WrapStyle.tertiary, x: x, y: y + 46, width: col)
        }
        y += 76

        // Daily bars: ink, today a shade darker, the hovered day named above the chart.
        chartRect = CGRect(x: margin, y: y + 18, width: w, height: chartHeight)
        let days = all.days
        // One scale for all the bars: dollars only where every token has a price.
        let useCost = all.cost > 0 && all.unpricedTokens == 0
        let values = days.map { useCost ? $0.cost : Double($0.tokens) }
        let top = max(values.max() ?? 0, 0.0001)
        let slot = chartRect.width / CGFloat(max(days.count, 1))
        let barW = max(2, slot * 0.68)
        WrapStyle.hairline.setFill()
        CGRect(x: chartRect.minX, y: chartRect.maxY, width: chartRect.width, height: 1).fill()
        for (i, v) in values.enumerated() {
            let h = CGFloat(v / top) * chartRect.height
            let x = chartRect.minX + CGFloat(i) * slot + (slot - barW) / 2
            let isToday = i == days.count - 1
            let colour = hoverDay == i ? WrapStyle.ink
                : isToday ? WrapStyle.ink.withAlphaComponent(0.85) : WrapStyle.ink.withAlphaComponent(0.55)
            colour.setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: chartRect.maxY - max(h, v > 0 ? 2 : 0), width: barW,
                                             height: max(h, v > 0 ? 2 : 0)), xRadius: 1.5, yRadius: 1.5).fill()
        }
        let caption: String
        if let i = hoverDay, days.indices.contains(i) {
            let d = days[i]
            let tokens = "\(UsageCenter.compact(d.tokens)) tokens"
            caption = "\(Self.dayLabel(d.day)) · " + (d.spent == tokens ? tokens : "\(d.spent) · \(tokens)")
        } else if let first = days.first, let last = days.last {
            caption = "\(Self.dayLabel(first.day)) – \(Self.dayLabel(last.day))"
        } else {
            caption = ""
        }
        text(caption, .systemFont(ofSize: 11, weight: .medium), WrapStyle.secondary, y: y, width: w)
        y = chartRect.maxY + 10
        var note = "Estimated from Claude Code transcripts and Codex logs on this Mac, at API list prices — "
            + "what the same work would cost on the API, not what a plan bills."
        if all.unpricedTokens > 0 {
            note += " \(UsageCenter.compact(all.unpricedTokens)) tokens are from models without a known price: "
                + "they are not in the dollars, and the bars show tokens."
        }
        y += text(note, .systemFont(ofSize: 11), WrapStyle.tertiary, y: y, width: w)
        return y
    }

    private func drawLimits(y y0: CGFloat, width w: CGFloat) -> CGFloat {
        var y = y0
        guard !model.readings.isEmpty else { return y }
        y += text("Limits", .systemFont(ofSize: 15, weight: .semibold), WrapStyle.ink, y: y, width: w)
        y += 10
        let now = Date()
        for r in model.readings {
            var head = r.provider
            if let at = r.asOf, r.isStale(now: now) { head += " · as of \(UsageCenter.when(at, now: now))" }
            y += text(head, .systemFont(ofSize: 13, weight: .semibold), WrapStyle.ink, y: y, width: w)
            y += 8
            for win in r.windows {
                y = drawWindow(win, provider: r.provider, y: y, width: w, now: now)
            }
            y += 8
        }
        return y
    }

    private func drawWindow(_ win: UsageWindow, provider: String, y y0: CGFloat, width w: CGFloat, now: Date) -> CGFloat {
        var y = y0
        let left = "\(Self.windowTitle(win.name)) · \(Int(win.usedPercent.rounded()))% used"
        var right = ""
        if let r = win.resetsAt { right = "resets \(Self.relative(r, now: now))" }
        text(left, .systemFont(ofSize: 12, weight: .medium), WrapStyle.ink, y: y, width: w)
        text(right, .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w, align: .right)
        y += 20

        // The meter, with a hairline where an even pace would have it by now.
        let bar = CGRect(x: margin, y: y, width: w * 0.55, height: 6)
        WrapStyle.hairline.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
        WrapStyle.ink.withAlphaComponent(win.usedPercent >= 90 ? 1 : 0.75).setFill()
        NSBezierPath(roundedRect: CGRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(win.usedPercent, 100) / 100),
                                         height: bar.height), xRadius: 3, yRadius: 3).fill()
        let even = UsagePace.even(win, now: now)
        if let e = even {
            WrapStyle.secondary.setFill()
            CGRect(x: bar.minX + bar.width * CGFloat(e.expected / 100) - 0.5, y: bar.minY - 3, width: 1, height: bar.height + 6).fill()
        }

        // Beside it, how the window burned down: the history against an even line.
        let spark = CGRect(x: bar.maxX + 24, y: y - 14, width: w - bar.width - 24, height: 34)
        drawBurndown(provider: provider, window: win, in: spark, now: now)
        y += 16
        let pace = even.map { UsagePace.describe($0, now: now) } ?? ""
        y += text(pace, .systemFont(ofSize: 11), WrapStyle.secondary, y: y, width: w * 0.55)
        return y + 18
    }

    private func drawBurndown(provider: String, window win: UsageWindow, in rect: CGRect, now: Date) {
        guard let length = win.duration, let resets = win.resetsAt else { return }
        let start = resets.addingTimeInterval(-length)
        let samples = UsageHistory.shared.samples(provider: provider, window: win.name, since: start)
        guard samples.count >= 2 else {
            text("history builds as you work", .systemFont(ofSize: 10), WrapStyle.tertiary, x: rect.minX,
                 y: rect.midY - 6, width: rect.width)
            return
        }
        func point(_ t: Double, _ u: Double) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * CGFloat((t - start.timeIntervalSince1970) / length),
                    y: rect.maxY - rect.height * CGFloat(min(u, 100) / 100))
        }
        // Even pace: a dotted diagonal from empty at the start to full at the reset.
        let even = NSBezierPath()
        even.move(to: point(start.timeIntervalSince1970, 0))
        even.line(to: point(resets.timeIntervalSince1970, 100))
        even.setLineDash([2, 3], count: 2, phase: 0)
        even.lineWidth = 1
        WrapStyle.tertiary.setStroke()
        even.stroke()
        let line = NSBezierPath()
        for (i, s) in samples.enumerated() {
            let p = point(s.t, s.u)
            if i == 0 { line.move(to: p) } else { line.line(to: p) }
        }
        line.line(to: point(now.timeIntervalSince1970, win.usedPercent))
        line.lineWidth = 1.5
        line.lineJoinStyle = .round
        WrapStyle.ink.setStroke()
        line.stroke()
    }

    private func drawRankings(y y0: CGFloat, width w: CGFloat) {
        var y = y0
        guard model.all.hasData else { return }
        let col = (w - 24) / 2
        text("Models", .systemFont(ofSize: 15, weight: .semibold), WrapStyle.ink, x: margin, y: y, width: col)
        text("Projects", .systemFont(ofSize: 15, weight: .semibold), WrapStyle.ink, x: margin + col + 24, y: y, width: col)
        y += 28
        func rows(_ list: [CostSummary.Rank], x: CGFloat, limit: Int, isModel: Bool) {
            var yy = y
            for r in list.prefix(limit) {
                let figure = r.spent
                let name = isModel ? ModelPrices.displayName(r.name) : r.name
                let figureWidth = (figure as NSString).size(withAttributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]).width
                text(name, .systemFont(ofSize: 12), WrapStyle.ink, x: x, y: yy, width: col - figureWidth - 10, oneLine: true)
                text(figure, .monospacedDigitSystemFont(ofSize: 12, weight: .regular), WrapStyle.secondary,
                     x: x, y: yy, width: col, align: .right)
                yy += 22
            }
        }
        rows(model.all.models, x: margin, limit: 5, isModel: true)
        rows(model.all.projects, x: margin + col + 24, limit: 6, isModel: false)
    }

    // MARK: - Helpers

    @discardableResult
    private func text(_ s: String, _ font: NSFont, _ colour: NSColor, x: CGFloat? = nil, y: CGFloat,
                      width: CGFloat, align: NSTextAlignment = .left, oneLine: Bool = false) -> CGFloat {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = oneLine ? .byTruncatingTail : .byWordWrapping
        if oneLine {
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: p])
            let h = ceil(font.ascender - font.descender + font.leading)
            a.draw(with: NSRect(x: x ?? margin, y: y, width: width, height: h),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return h
        }
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: p])
        let r = a.boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        a.draw(with: NSRect(x: x ?? margin, y: y, width: width, height: ceil(r.height) + 2),
               options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(r.height)
    }

    private func perActiveDay(_ s: CostSummary) -> String {
        let active = max(1, s.days.filter { $0.tokens > 0 }.count)
        return CostSummary.spent(s.cost / Double(active), s.tokens / active, unpriced: s.unpricedTokens == 0 ? 0 : max(1, s.unpricedTokens / active))
    }

    /// The line under a sum: its tokens, or why there are no dollars.
    private static func under(_ s: CostSummary) -> String {
        let tokens = "\(UsageCenter.compact(s.tokens)) tokens"
        return s.spent == tokens ? "no known price" : tokens
    }

    static func windowTitle(_ name: String) -> String {
        switch name.lowercased() {
        case "5h": return "Session (5 h)"
        case "weekly": return "Weekly"
        default: return name.prefix(1).uppercased() + name.dropFirst()
        }
    }

    /// "in 3 h 12 min" / "in 2 d 4 h" — a reset is planned around in durations, not clocks.
    static func relative(_ d: Date, now: Date = Date()) -> String {
        let s = max(0, Int(d.timeIntervalSince(now)))
        let days = s / 86400, hours = (s % 86400) / 3600, mins = (s % 3600) / 60
        if days > 0 { return "in \(days) d \(hours) h" }
        if hours > 0 { return "in \(hours) h \(mins) min" }
        return "in \(mins) min"
    }

    private static let labelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEE d MMM"
        return f
    }()
    static func dayLabel(_ day: String) -> String {
        CostLedger.day(day).map { labelFormatter.string(from: $0) } ?? day
    }
}
