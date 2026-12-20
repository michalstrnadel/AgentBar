import AppKit

/// Rewind: a project's points on one line, what going back to one would do, and a
/// held button that does it — a page in Your Day's window, not a window of its own,
/// borrowed the way Replay borrows it.
///
/// Opened only by a click (a row's **Rewind…** or its `↺` line); no link opens it,
/// and nothing restores without the hold (CLAUDE.md rule 2). Paper and ink like the
/// rest of the window: one hairline, neutral ticks, the chosen point in ink.
extension WrapWindow {
    func showRewind(session s: Session) {
        showRewind(target: Rewind.Target(id: s.id, cwd: s.cwd, project: s.project))
    }

    /// The same page for a session known only by its id and project — one that has
    /// ended, opened from its Session page.
    func showRewind(target s: Rewind.Target) {
        leaveReplay()
        leaveUsage()
        leavePage()
        let window = hostWindow
        let pane: RewindPane
        if let current = RewindPane.current { pane = current } else {
            RewindPane.card = window.contentView
            pane = RewindPane(frame: window.contentView?.frame ?? NSRect(x: 0, y: 0, width: 720, height: 560))
            pane.onBack = { [weak self] in self?.leaveRewind() }
            window.contentView = pane
            RewindPane.current = pane
        }
        window.title = "Rewind"
        pane.load(target: s)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(pane.timeline)
    }

    /// Puts Your Day's card back. Called by `show(_:)` through `leaveReplay`'s twin.
    func leaveRewind() {
        guard let pane = RewindPane.current, let window = pane.window, let card = RewindPane.card else { return }
        window.contentView = card
        window.title = "Your Day"
        RewindPane.current = nil
        RewindPane.card = nil
    }
}

final class RewindPane: NSView {
    fileprivate static var current: RewindPane?
    fileprivate static var card: NSView?

    var onBack: (() -> Void)?
    let timeline = RewindTimeline()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let pointLine = NSTextField(labelWithString: "")
    private let command = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let details = NSTextField(wrappingLabelWithString: "")
    private let footnote = NSTextField(wrappingLabelWithString: "")
    private let actionRow = NSStackView()
    private let detailStack = NSStackView()
    private var hold: HoldButton?

    private var session: Rewind.Target?
    private var points: [Rewind.Point] = []
    private var preview: Rewind.Outcome?
    private var ticket = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = WrapStyle.paper.cgColor
        build()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func label(_ f: NSTextField, size: CGFloat, weight: NSFont.Weight = .regular,
                       colour: NSColor = WrapStyle.ink, mono: Bool = false) {
        f.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        f.textColor = colour
        f.isSelectable = mono
        f.translatesAutoresizingMaskIntoConstraints = false
    }

    private func build() {
        label(title, size: 22, weight: .semibold)
        label(subtitle, size: 12, colour: WrapStyle.secondary)
        label(pointLine, size: 13, weight: .medium)
        label(command, size: 11, colour: WrapStyle.secondary, mono: true)
        label(summary, size: 13)
        label(details, size: 11, colour: WrapStyle.ink, mono: true)
        label(footnote, size: 11, colour: WrapStyle.tertiary)
        for f in [command, summary, details, footnote] { f.maximumNumberOfLines = 0 }

        let back = NSButton(title: "Your Day", image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)!,
                            target: self, action: #selector(goBack))
        back.bezelStyle = .inline
        back.isBordered = false
        back.contentTintColor = WrapStyle.secondary
        back.imagePosition = .imageLeading

        timeline.translatesAutoresizingMaskIntoConstraints = false
        timeline.onSelect = { [weak self] i in self?.select(i) }

        actionRow.orientation = .horizontal
        actionRow.spacing = 12
        actionRow.alignment = .centerY

        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 8
        for v in [pointLine, command, summary, details, footnote] { detailStack.addArrangedSubview(v) }

        let column = NSStackView(views: [back, title, subtitle, timeline, detailStack, actionRow])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        column.setCustomSpacing(4, after: title)
        column.setCustomSpacing(28, after: subtitle)
        column.setCustomSpacing(24, after: timeline)
        column.setCustomSpacing(20, after: detailStack)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 36),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -36),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            timeline.widthAnchor.constraint(equalTo: column.widthAnchor),
            timeline.heightAnchor.constraint(equalToConstant: 56),
            detailStack.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
    }

    @objc private func goBack() { onBack?(); WrapWindow.shared.show(.today) }

    // MARK: - Loading

    /// `keepDetail`: refresh the timeline only, leaving what is below it alone. After a
    /// rewind that is the outcome and its Undo button, which a full load would wipe
    /// before anyone could read it, let alone change their mind.
    func load(target s: Rewind.Target, keepDetail: Bool = false) {
        session = s
        ticket += 1
        let t = ticket
        title.stringValue = s.project.isEmpty ? "Rewind" : s.project
        if !keepDetail {
            subtitle.stringValue = "Reading points…"
            setDetail(point: nil)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pts = Rewind.points(cwd: s.cwd)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ticket == t else { return }
                self.points = pts
                if pts.isEmpty {
                    self.subtitle.stringValue = "No points here yet."
                    self.summary.stringValue = "Rewind keeps points for git projects only: one when a turn starts, "
                        + "and one before a command that changes files in place. Start a turn in this project and the first "
                        + "one appears here."
                    self.timeline.points = []
                    return
                }
                let last = pts.first?.date ?? Date()
                self.subtitle.stringValue = "\(pts.count) point\(pts.count == 1 ? "" : "s") · last \(Rewind.ago(last))"
                    + " · newest on the right"
                self.timeline.points = Array(pts.reversed())
                if keepDetail { self.timeline.selected = -1; return }
                // The newest point of this session's own turn, when there is one: the
                // natural "undo what this turn did".
                let mine = pts.firstIndex { $0.session == s.id && $0.reason == "turn" } ?? 0
                self.timeline.selected = pts.count - 1 - mine
                self.select(self.timeline.selected)
            }
        }
    }

    private func select(_ index: Int) {
        guard timeline.points.indices.contains(index), let s = session else { return }
        let p = timeline.points[index]
        setDetail(point: p)
        summary.stringValue = "Working out what going back would do…"
        details.stringValue = ""
        footnote.stringValue = ""
        ticket += 1
        let t = ticket
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let dry = Rewind.restore(cwd: s.cwd, to: p.id, dryRun: true)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ticket == t else { return }
                self.show(preview: dry, for: p)
            }
        }
    }

    private func setDetail(point p: Rewind.Point?) {
        swapIn(detailStack)
        guard let p else {
            pointLine.stringValue = ""; command.stringValue = ""; summary.stringValue = ""
            details.stringValue = ""; footnote.stringValue = ""; setAction(nil)
            return
        }
        let f = DateFormatter()
        f.dateStyle = Calendar.current.isDateInToday(p.date) ? .none : .medium
        f.timeStyle = .medium
        let agent = p.agent.isEmpty ? "" : " · " + Agent.byID(p.agent).name
        pointLine.stringValue = "\(f.string(from: p.date)) · \(p.why)\(agent)"
        command.stringValue = p.cmd.isEmpty ? "" : "$ " + p.cmd
        command.isHidden = p.cmd.isEmpty
    }

    private func show(preview r: Rewind.Outcome, for p: Rewind.Point) {
        preview = r
        guard r.ok || r.working > 0 else {
            summary.stringValue = r.error ?? "This point cannot be restored."
            setAction(nil)
            return
        }
        if r.files == 0 {
            summary.stringValue = "Nothing to do: the project is exactly as it was at this point."
        } else {
            var parts: [String] = []
            if !r.restored.isEmpty { parts.append("puts back \(r.restored.count) file\(r.restored.count == 1 ? "" : "s")") }
            if !r.removed.isEmpty { parts.append("removes \(r.removed.count) added since") }
            summary.stringValue = "Going back " + parts.joined(separator: " and ") + "."
        }
        var lines: [String] = []
        lines += r.restored.prefix(8).map { "↺ " + $0 }
        lines += r.removed.prefix(8).map { "− " + $0 }
        if r.files > 16 { lines.append("… and \(r.files - 16) more") }
        if r.sessions.count > 1 {
            lines.append("")
            lines.append("Other sessions changed files in this range, and their work goes back too:")
            for s in r.sessions where s.id != session?.id {
                lines.append("  \(Agent.byID(s.agent).name) · \(s.files) file\(s.files == 1 ? "" : "s")")
            }
        }
        if !r.notUndone.isEmpty {
            lines.append("")
            lines.append("Not undone — these reached outside the project:")
            for n in r.notUndone.prefix(6) { lines.append("  $ \(n.cmd)\n    \(n.hint)") }
        }
        if !r.refused.isEmpty {
            lines.append("")
            lines.append("Left alone (a link would carry the write outside the project): " + r.refused.joined(separator: ", "))
        }
        details.stringValue = lines.joined(separator: "\n")
        details.isHidden = lines.isEmpty
        footnote.stringValue = r.notCovered + " Your work as it is now is saved first, so this can be undone."
        if r.files == 0 { setAction(nil); return }
        let time = DateFormatter.localizedString(from: p.date, dateStyle: .none, timeStyle: .short)
        setAction(r.working > 0
            ? (title: "rewind anyway", hint: "an agent is still working here", force: true, to: p)
            : (title: "rewind to \(time)", hint: nil, force: false, to: p))
    }

    private func setAction(_ a: (title: String, hint: String?, force: Bool, to: Rewind.Point)?) {
        actionRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        hold = nil
        guard let a else { return }
        let b = HoldButton(title: a.title, hint: a.hint, hold: 0.8, onPaper: true) { [weak self] in
            self?.perform(to: a.to, force: a.force)
        }
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        hold = b
        actionRow.addArrangedSubview(b)
    }

    private func perform(to p: Rewind.Point, force: Bool) {
        guard let s = session else { return }
        summary.stringValue = "Rewinding…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = Rewind.restore(cwd: s.cwd, to: p.id, dryRun: false, force: force)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RewindStatusCache.shared.invalidate()
                EventsIngest.shared.sweep()
                self.done(r)
            }
        }
    }

    private func done(_ r: Rewind.Outcome) {
        swapIn(detailStack)
        guard r.ok else {
            summary.stringValue = r.error ?? "The rewind did not finish."
            setAction(nil)
            return
        }
        summary.stringValue = "Rewound · \(r.files) file\(r.files == 1 ? "" : "s")."
            + (r.notUndone.isEmpty ? "" : " \(r.notUndone.count) command\(r.notUndone.count == 1 ? "" : "s") above reached outside and \(r.notUndone.count == 1 ? "was" : "were") not undone.")
        details.stringValue = ""
        details.isHidden = true
        footnote.stringValue = r.before.map { "Changed your mind? Undo puts back what was there a moment ago. (agentbar rewind \($0.prefix(8)))" } ?? ""
        actionRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let before = r.before {
            let undo = NSButton(title: "Undo", target: self, action: #selector(undo(_:)))
            undo.bezelStyle = .rounded
            undo.identifier = NSUserInterfaceItemIdentifier(before)
            actionRow.addArrangedSubview(undo)
        }
        if let s = session { load(target: s, keepDetail: true) }
    }

    @objc private func undo(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let s = session else { return }
        sender.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = Rewind.restore(cwd: s.cwd, to: id, dryRun: false, force: true)
            DispatchQueue.main.async { [weak self] in
                RewindStatusCache.shared.invalidate()
                EventsIngest.shared.sweep()
                self?.done(r)
            }
        }
    }

    /// New content settles in: a 6 pt rise out of a 4 px blur (`blur-rise` in the
    /// Pattern Library), leaving faster than arriving. Reduce Motion: none of it.
    private func swapIn(_ v: NSView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = v.layer ?? { v.wantsLayer = true; return v.layer }() else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -6; rise.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [rise, fade]
        group.duration = 0.26
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        layer.add(group, forKey: "swapIn")
    }
}

/// One hairline, a short neutral tick per point (oldest left), the chosen one in ink
/// and taller. Hover names a tick; a click or ←/→ chooses it. No colour: which agent
/// took a point is written out below, not painted on the line.
final class RewindTimeline: NSView {
    var points: [Rewind.Point] = [] { didSet { selected = max(0, points.count - 1); hovered = nil; needsDisplay = true } }
    var selected = 0 { didSet { needsDisplay = true } }
    var onSelect: ((Int) -> Void)?
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    private var inset: CGFloat { 8 }
    private func x(for i: Int) -> CGFloat {
        guard points.count > 1 else { return bounds.midX }
        return inset + (bounds.width - inset * 2) * CGFloat(i) / CGFloat(points.count - 1)
    }
    private func index(at p: NSPoint) -> Int? {
        guard !points.isEmpty else { return nil }
        let i = points.indices.min { abs(x(for: $0) - p.x) < abs(x(for: $1) - p.x) }!
        return abs(x(for: i) - p.x) < 12 ? i : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let mid: CGFloat = 36
        WrapStyle.hairline.setFill()
        NSRect(x: 0, y: mid, width: bounds.width, height: 1).fill()
        for i in points.indices {
            let chosen = i == selected
            let h: CGFloat = chosen ? 18 : (i == hovered ? 12 : 8)
            (chosen ? WrapStyle.ink : (i == hovered ? WrapStyle.secondary : WrapStyle.tertiary)).setFill()
            NSRect(x: x(for: i) - (chosen ? 1 : 0.5), y: mid - h / 2 + 0.5, width: chosen ? 2 : 1, height: h).fill()
        }
        // The hovered (or chosen) point named above the line.
        if let i = hovered ?? (points.indices.contains(selected) ? selected : nil) {
            let p = points[i]
            let time = DateFormatter.localizedString(from: p.date, dateStyle: .none, timeStyle: .short)
            let stat = p.files > 0 ? " · +\(p.added) −\(p.removed)" : ""
            let text = NSAttributedString(string: "\(time) · \(p.why)\(stat)", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: WrapStyle.secondary])
            let size = text.size()
            let cx = min(max(x(for: i) - size.width / 2, 0), bounds.width - size.width)
            text.draw(at: NSPoint(x: cx, y: 4))
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseMoved(with event: NSEvent) { hovered = index(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func mouseDown(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
        window?.makeFirstResponder(self)
        choose(i)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: choose(max(0, selected - 1))
        case 124: choose(min(points.count - 1, selected + 1))
        default: super.keyDown(with: event)
        }
    }
    private func choose(_ i: Int) {
        guard points.indices.contains(i), i != selected else { return }
        selected = i
        onSelect?(i)
    }
}
