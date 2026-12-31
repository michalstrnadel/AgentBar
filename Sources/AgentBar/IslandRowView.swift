import Cocoa

/// One session inside the island. The first row is the hero — the session the
/// panel is about right now: boxed, with the mark, a bold name and a status line
/// that says in colour what it wants. The rest are quiet one-liners, so several
/// sessions still fit under the notch. Clicking either jumps to the session.
final class IslandRowView: NSView {
    enum Style { case hero, compact }

    private let session: Session
    private let style: Style
    private let onClick: (Session) -> Void
    private let markView = IslandMascotView()
    /// The row's mark, for `IslandMascot` to wire up for pokes.
    var mascot: IslandMascotView { markView }
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    /// A file dropped here goes to this session (`DropToAgent`). Set by the panel.
    var onDrop: ((Session, NSPasteboard) -> Void)?
    private let hint = DropHint()

    static let markBox: CGFloat = 20

    /// `showModel` is false when every listed session runs the same model: then the
    /// chip tells no row from another and only adds weight.
    init(session: Session, mark: NSImage?, style: Style, showModel: Bool = true,
         onClick: @escaping (Session) -> Void) {
        self.session = session
        self.style = style
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        // When the prompt takes the title, the repo identity survives here; a
        // recap rides along so even a compact one-liner can say what finished.
        // A compact row has no room for why it stopped, so its tooltip says it.
        toolTip = session.failure != nil ? "\(Self.name(session))\n\(session.label)"
            : session.recap.isEmpty ? Self.name(session)
            : "\(Self.name(session))\n\(session.agent.name): \(session.recap)"
        // To VoiceOver a row is a button that says what the menu bar's row says,
        // and pressing it does what a click does: jump to the session.
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(SessionRowView.plainTitle(SessionRowView.content(for: session)))

        let chips = NSStackView(views: Self.chips(session, compact: style == .compact, showModel: showModel))
        chips.orientation = .horizontal
        chips.spacing = 5
        chips.setContentHuggingPriority(.required, for: .horizontal)
        chips.setContentCompressionResistancePriority(.required, for: .horizontal)

        switch style {
        case .hero:    buildHero(mark: mark, chips: chips)
        case .compact: buildCompact(mark: mark, chips: chips)
        }
        // Over everything else in the row, and hidden until a drag arrives.
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.isHidden = true
        addSubview(hint)
        NSLayoutConstraint.activate([
            hint.leadingAnchor.constraint(equalTo: leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: trailingAnchor),
            hint.topAnchor.constraint(equalTo: topAnchor),
            hint.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForDraggedTypes(DropToAgent.pasteboardTypes)
    }

    // MARK: - Dropping a file on it

    private var dropColour: NSColor { WrapStyle.colour(for: session.agentID) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let why = DropToAgent.refusal(for: session) {
            hint.show("\(session.agent.name) \(why)", colour: NSColor.white.withAlphaComponent(0.6), refused: true)
            return []
        }
        hint.show("Drop to hand it to \(session.agent.name)", colour: dropColour, refused: false)
        CharacterCues.drag(.entered)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { hint.isHidden = true; CharacterCues.drag(.left) }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        DropToAgent.refusal(for: session) == nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard DropToAgent.refusal(for: session) == nil, let onDrop else { return false }
        onDrop(session, sender.draggingPasteboard)
        CharacterCues.drag(.dropped)
        return true
    }

    /// What happened to a drop, said on the row for a moment.
    func report(_ outcome: DropToAgent.Outcome) {
        switch outcome {
        case .pasted:
            hint.show("✓ In \(session.agent.name)'s prompt — add a word and press Return", colour: dropColour, refused: false)
        case .copied(let app):
            hint.show("Path copied — press ⌘V in \(app)", colour: dropColour, refused: false)
        case .refused(let why):
            hint.show("\(session.agent.name) \(why)", colour: NSColor.white.withAlphaComponent(0.6), refused: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.hint.isHidden = true }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Mark, bold name, coloured status line, chips top-right — in its own box so
    /// the eye lands here first.
    private func buildHero(mark: NSImage?, chips: NSStackView) {
        markView.image = mark.map { $0.isTemplate ? IconRenderer.tint($0, with: .white) : $0 }
        markView.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithAttributedString: Self.heroTitle(session))
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // Rewind, as quiet text beside the chips: when the last point was taken and
        // what this turn changed. A click goes to the Rewind page; nothing more here.
        var topViews: [NSView] = [title, spacer]
        if let line = RewindLine(session: session) { topViews.append(line) }
        // A dev server it started: `localhost:5173`, a click from the browser.
        if let port = PortLine.make(ports: AgentPortsCache.shared.ports(for: session)) { topViews.append(port) }
        if let pull = PullLine.make(for: session) { topViews.append(pull) }
        topViews.append(chips)
        let top = NSStackView(views: topViews)
        top.orientation = .horizontal
        top.spacing = 8

        let status = NSTextField(labelWithAttributedString: Self.heroStatus(session))
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 1

        var column: [NSView] = [top]
        if !session.prompt.isEmpty {
            let you = NSTextField(labelWithAttributedString: Self.youLine(session))
            you.lineBreakMode = .byTruncatingTail
            you.maximumNumberOfLines = 1
            column.append(you)
        }
        column.append(status)
        // The agent's own plan, counted: "3/7 · Running tests". The bar under the
        // box says the same at a glance (`draw`).
        if session.state.isWorking, let todo = session.todo {
            let plan = NSTextField(labelWithString: todo.text)
            plan.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
            plan.textColor = IslandInk.quiet
            plan.lineBreakMode = .byTruncatingTail
            plan.maximumNumberOfLines = 1
            plan.setAccessibilityLabel("\(todo.done) of \(todo.total) steps done" + (todo.now.isEmpty ? "" : ", now \(todo.now)"))
            column.append(plan)
        }
        // The subagents at work, on one line: the newest one's task, the rest
        // counted ("↳ find the merge  +2"). Each in full is the line's tooltip.
        if session.state.isWorking || session.state == .done,
           let text = SubagentLine.summary(session.subagentDetails, now: Date().timeIntervalSince1970) {
            let line = NSTextField(labelWithString: "↳ " + text)
            line.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            line.textColor = IslandInk.quiet
            line.lineBreakMode = .byTruncatingTail
            line.maximumNumberOfLines = 1
            line.toolTip = session.subagentDetails.map { SubagentLine.text($0, now: Date().timeIntervalSince1970) }
                .joined(separator: "\n")
            column.append(line)
        }
        // The turn's recent tool steps under the live status — a quiet breadcrumb
        // (island plan, Phase 3.2). Only while working, and only once there is
        // more than the current step to show; head-truncated so the newest steps
        // survive a narrow panel.
        // The live feed says the same and more; the breadcrumb steps aside for it.
        let live = style == .hero ? LiveFeedView(session: session) : nil
        if session.state.isWorking, session.activity.count > 1, live == nil {
            let feed = NSTextField(labelWithAttributedString: Self.activityLine(session))
            feed.lineBreakMode = .byTruncatingHead
            feed.maximumNumberOfLines = 1
            column.append(feed)
        }
        // Done, but something it started is still going: say so before the recap,
        // or a row with a shell still running reads as finished.
        if session.state == .done, let bg = session.background {
            let line = NSTextField(labelWithString: bg.text)
            line.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
            line.textColor = IslandInk.quiet
            line.lineBreakMode = .byTruncatingTail
            line.maximumNumberOfLines = 1
            line.toolTip = bg.detail.isEmpty ? nil : bg.detail
            column.append(line)
        }
        // Auto mode refused something: the turn went on, so only this line says so.
        if let b = session.blocked {
            let line = NSTextField(labelWithString: b.text)
            line.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
            line.textColor = IconRenderer.legibleOnDark(IconRenderer.amberDot)
            line.lineBreakMode = .byTruncatingTail
            line.maximumNumberOfLines = 1
            line.toolTip = b.detail.isEmpty ? nil : b.detail
            column.append(line)
        }
        // "You: …" asked; "Claude: …" answers — the pair reads as the exchange.
        if !session.recap.isEmpty, session.state == .done || session.state == .idle {
            let recap = NSTextField(labelWithAttributedString: Self.recapLine(session))
            recap.lineBreakMode = .byTruncatingTail
            recap.maximumNumberOfLines = 1
            column.append(recap)
        }
        // The last hour along the hero row: when it worked and when it waited on you.
        // Over the shoulder: what the first row's session is doing right now.
        if let live { column.append(live) }
        var timeline: TimelineStripView?
        if style == .hero {
            let now = Date().timeIntervalSince1970
            let strip = SessionTimeline.shared.strip(for: session.id, now: now)
            if SessionTimeline.worthShowing(strip) {
                timeline = TimelineStripView(segments: strip, now: now, session: session)
                column.append(timeline!)
            }
        }
        let text = NSStackView(views: column)
        timeline?.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        // The strip view is taller than the strip; it grows into this gap on hover.
        if timeline != nil, column.count >= 2 {
            text.setCustomSpacing(text.spacing + TimelineStripView.rest - TimelineStripView.height,
                                  after: column[column.count - 2])
        }
        live?.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.translatesAutoresizingMaskIntoConstraints = false

        addSubview(markView)
        addSubview(text)
        NSLayoutConstraint.activate([
            markView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            markView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            markView.widthAnchor.constraint(equalToConstant: Self.markBox),
            text.leadingAnchor.constraint(equalTo: markView.trailingAnchor, constant: 10),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
        ])
        // What was it doing then: laid over the row just above the strip.
        if let timeline {
            let peek = timeline.peek
            addSubview(peek)
            NSLayoutConstraint.activate([
                peek.leadingAnchor.constraint(equalTo: timeline.leadingAnchor),
                peek.trailingAnchor.constraint(equalTo: timeline.trailingAnchor),
                peek.bottomAnchor.constraint(equalTo: timeline.topAnchor, constant: -2),
                peek.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            ])
        }
    }

    /// Mark, dot, name, chips — one quiet line. Same mark as the hero, so every
    /// row says who it belongs to; the dot keeps carrying the state colour.
    private func buildCompact(mark: NSImage?, chips: NSStackView) {
        markView.image = mark.map { $0.isTemplate ? IconRenderer.tint($0, with: .white) : $0 }
        markView.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithAttributedString: Self.compactTitle(session))
        title.lineBreakMode = .byTruncatingTail
        // A wrapped task name would overflow the fixed row height and tear the
        // panel during resize animations — one line, truncated, no exceptions.
        title.maximumNumberOfLines = 1
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.translatesAutoresizingMaskIntoConstraints = false
        // The dev server, ahead of the chips: quiet text, at most one port shown.
        if let port = PortLine.make(ports: AgentPortsCache.shared.ports(for: session), size: 9) {
            chips.insertArrangedSubview(port, at: 0)
        } else if let pull = PullLine.make(for: session, size: 9) {
            // One quiet thing at most on this line; the other is on the right-click menu.
            chips.insertArrangedSubview(pull, at: 0)
        }
        chips.translatesAutoresizingMaskIntoConstraints = false

        addSubview(markView)
        addSubview(title)
        addSubview(chips)
        NSLayoutConstraint.activate([
            // Leading 10 + box 20 + gap 10 lands the text at the hero column's x.
            markView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            markView.centerYAnchor.constraint(equalTo: centerYAnchor),
            markView.widthAnchor.constraint(equalToConstant: Self.markBox),
            title.leadingAnchor.constraint(equalTo: markView.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            chips.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            chips.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            chips.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 27),
        ])
    }

    // MARK: - Text

    private static func name(_ s: Session) -> String {
        var name = s.project.isEmpty ? "session" : s.project
        if let branch = s.gitBranch { name += " · \(branch)" }
        return name
    }

    private static func heroTitle(_ s: Session) -> NSAttributedString {
        NSAttributedString(string: name(s), attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ])
    }

    private static func compactTitle(_ s: Session) -> NSAttributedString {
        let out = NSMutableAttributedString(string: "● ", attributes: [
            .foregroundColor: dotColor(s),
            .font: NSFont.systemFont(ofSize: 8),
        ])
        // The task, when the writer carries it — "optimize queries" places a row
        // faster than a repo name does. The repo stays in the tooltip.
        out.append(NSAttributedString(string: s.prompt.isEmpty ? name(s) : s.prompt, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
        ]))
        return out
    }

    /// "You: fix the auth bug in middleware" — the instruction this session is on.
    private static func youLine(_ s: Session) -> NSAttributedString {
        let out = NSMutableAttributedString(string: "You: ", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.white.withAlphaComponent(0.4),
        ])
        out.append(NSAttributedString(string: s.prompt, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.white.withAlphaComponent(0.6),
        ]))
        return out
    }

    /// "Claude: Fixed the auth bug…" — what the turn ended with, under "Done".
    private static func recapLine(_ s: Session) -> NSAttributedString {
        let out = NSMutableAttributedString(string: "\(s.agent.name): ", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.white.withAlphaComponent(0.4),
        ])
        out.append(NSAttributedString(string: s.recap, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.white.withAlphaComponent(0.6),
        ]))
        return out
    }

    /// "Reading · Searching · Editing" — the turn's recent tool steps.
    private static func activityLine(_ s: Session) -> NSAttributedString {
        NSAttributedString(string: s.activity.joined(separator: " · "), attributes: [
            .font: NSFont.systemFont(ofSize: 10.5),
            .foregroundColor: IslandInk.quiet,
        ])
    }

    /// The hero's second line: what this session wants from the user, in its colour.
    private static func heroStatus(_ s: Session) -> NSAttributedString {
        let working = NSColor(srgbRed: 0.45, green: 0.72, blue: 1, alpha: 1)
        switch s.state {
        case .permission:
            let out = NSMutableAttributedString(string: s.permissionWord, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: IconRenderer.amberDot,
            ])
            if !s.label.isEmpty {
                out.append(NSAttributedString(string: "  \(s.label)", attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.55),
                ]))
            }
            return out
        case .question:
            let out = NSMutableAttributedString(string: "\(s.agent.name) asks", attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: IconRenderer.questionDot,
            ])
            var q = s.label
            if q.hasPrefix("❓") { q.removeFirst(); q = q.trimmingCharacters(in: .whitespaces) }
            if !q.isEmpty {
                out.append(NSAttributedString(string: "  \(q)", attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.55),
                ]))
            }
            return out
        case .error:
            let out = NSMutableAttributedString(string: "failed", attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor(srgbRed: 1, green: 0.45, blue: 0.42, alpha: 1),
            ])
            if !s.label.isEmpty {
                out.append(NSAttributedString(string: "  \(s.label)", attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.55),
                ]))
            }
            return out
        case .idle where s.label == StopOne.stopped:
            return NSAttributedString(string: "Stopped — click to jump", attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.55),
            ])
        case .idle where s.failure != nil:
            return NSAttributedString(string: s.label, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.55),
            ])
        case .idle, .done:
            return NSAttributedString(string: "Done — click to jump", attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor(srgbRed: 0.40, green: 0.83, blue: 0.45, alpha: 1),
            ])
        case .thinking, .tool:
            guard !s.label.isEmpty else {
                return NSAttributedString(string: "Working…", attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: working,
                ])
            }
            // "Bash  git push …" — the tool name carries the colour, the rest is quiet.
            let parts = s.label.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            // The label is whatever the agent wrote. One made only of colons splits
            // into nothing, and reads the way an empty one does.
            guard let head = parts.first else {
                return NSAttributedString(string: "Working…", attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: working,
                ])
            }
            let out = NSMutableAttributedString(string: head, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: working,
            ])
            if parts.count > 1 {
                out.append(NSAttributedString(string: "  \(parts[1])", attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.55),
                ]))
            }
            return out
        }
    }

    private static func dotColor(_ s: Session) -> NSColor {
        switch s.state {
        case .permission:      return IconRenderer.amberDot
        case .question:        return IconRenderer.questionDot
        case .thinking, .tool: return NSColor(srgbRed: 0.40, green: 0.83, blue: 0.45, alpha: 1)
        case .error:           return NSColor(srgbRed: 1, green: 0.45, blue: 0.42, alpha: 1)
        case .idle, .done:     return NSColor.white.withAlphaComponent(0.35)
        }
    }

    /// Only what tells this row apart or wants a look, so five sessions still read
    /// at a glance. The mascot already says which agent it is, so its name is not a
    /// chip; the terminal is where a click goes, not news. A compact row keeps only
    /// what is amber; the first row adds the quiet facts (model when it differs,
    /// cost). Elapsed stays a plain quiet number.
    private static func chips(_ s: Session, compact: Bool, showModel: Bool = true) -> [NSView] {
        let agent = s.agent
        var out: [NSView] = []
        if !compact, showModel, let m = s.modelChip { out.append(chip(m, tint: NSColor.white.withAlphaComponent(0.85))) }
        // Next to the model, whose window it is: only once it is worth knowing.
        if let ctx = ContextGauge.text(s.contextPercent),
           !compact || ContextGauge.level(s.contextPercent, forecast: ContextTrend.shared.forecast(for: s)) != .notice {
            let soon = ContextTrend.shared.forecast(for: s)
            let c = chip(ctx, tint: ContextGauge.islandTint(ContextGauge.level(s.contextPercent, forecast: soon)))
            c.toolTip = ContextGauge.detail(s.contextPercent, forecast: soon)
            c.setAccessibilityElement(true)
            c.setAccessibilityLabel(ContextGauge.spoken(s.contextPercent, forecast: soon))
            out.append(c)
        }
        // Work it handed off and is still waiting on: how many, and of what kind —
        // only where the first row's subagent line does not already say so.
        if s.subagentCount > 0, !compact, s.subagentDetails.isEmpty {
            let n = s.subagentCount
            let c = chip(n == 1 ? "1 subagent" : "\(n) subagents", tint: NSColor.white.withAlphaComponent(0.85))
            let kinds = Array(NSOrderedSet(array: s.subagentTypes)) as? [String] ?? []
            let now = Date().timeIntervalSince1970
            c.toolTip = !s.subagentDetails.isEmpty
                ? s.subagentDetails.map { SubagentLine.text($0, now: now) }.joined(separator: "\n")
                : kinds.isEmpty ? "Working for this session" : kinds.joined(separator: ", ")
            c.setAccessibilityElement(true)
            c.setAccessibilityLabel("\(n) subagents working" + (kinds.isEmpty ? "" : ": " + kinds.joined(separator: ", ")))
            out.append(c)
        }
        // A subagent whose turn errored or was aborted: the result the session got
        // back may be missing a piece.
        if s.failedSubagents > 0 {
            let n = s.failedSubagents
            let c = chip(n == 1 ? "1 subagent failed" : "\(n) subagents failed", tint: IconRenderer.amberDot)
            c.toolTip = "A subagent's turn ended in an error or was cancelled"
            out.append(c)
        }
        // A compact row has no room for the hero's line, so the refusal is a chip.
        if compact, let b = s.blocked {
            let c = chip(b.count > 1 ? "\(b.count) refused" : "refused", tint: IconRenderer.amberDot)
            c.toolTip = b.text + (b.detail.isEmpty ? "" : "\n" + b.detail)
            c.setAccessibilityElement(true)
            c.setAccessibilityLabel(b.text)
            out.append(c)
        }
        if let cost = CostText.short(s.costUsd), !compact || CostBudget.note(s.costUsd) != nil {
            // Over the budget the person set: amber, and the tooltip says whose
            // line it crossed. It only flags; nothing stops the session.
            let over = CostBudget.note(s.costUsd)
            let c = chip(cost, tint: over == nil ? NSColor.white.withAlphaComponent(0.6) : IconRenderer.amberDot)
            c.toolTip = over.map { "\(cost) so far, \($0).\n\n" + CostText.note } ?? CostText.note
            c.setAccessibilityElement(true)
            c.setAccessibilityLabel("Cost so far \(cost)" + (over.map { ", \($0)" } ?? ""))
            out.append(c)
        }
        if s.entrypoint == "cloud" {
            out.append(chip("Cloud", tint: .white))
        } else if s.entrypoint == "claude-desktop" {
            out.append(chip("Desktop", tint: .white))
        } else if s.entrypoint == "antigravity-app" {
            out.append(chip(agent.name == "Antigravity" ? "App" : agent.name, tint: .white))
        }
        if let quiet = QuietWatch.quietMinutes(s) {
            let c = chip(QuietWatch.label(quiet), tint: IconRenderer.amberDot)
            c.toolTip = "No word from \(agent.name) for \(quiet) minutes. A long command is quiet too — "
                + "click the row to look."
            c.setAccessibilityElement(true)
            c.setAccessibilityLabel("Quiet for \(quiet) minutes")
            out.append(c)
        }
        // The quota this session draws on runs out within half an hour: say when,
        // and make the chip the way to carry the work over (`Handoff`).
        if let f = Handoff.runningOut(s, readings: UsageCenter.shared.readings), Handoff.canHandOff(s) {
            out.append(HandoffChip(session: s, forecast: f))
        }
        if let e = s.elapsed {
            let l = NSTextField(labelWithString: e)
            l.font = .monospacedSystemFont(ofSize: 9, weight: .medium)
            l.textColor = NSColor.white.withAlphaComponent(0.45)
            out.append(l)
        }
        return out
    }

    private static func chip(_ text: String, tint: NSColor) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .monospacedSystemFont(ofSize: 9, weight: .semibold)
        label.textColor = IconRenderer.legibleOnDark(tint)
        let box = ChipBox(label: label)
        return box
    }

    // MARK: - Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) { onClick(session) }

    /// Right-click or control-click: carry this session's work over to another
    /// agent, watch its last turn played back (`ReplayMenu`), go back to an
    /// earlier point of its project (`RewindMenu`), read it at length
    /// (`SessionMenu`, the Session page), open the last picture it showed
    /// (`ShowMenu`) or something it finished (`WorksMenu`), share the page it serves (`PageShareMenu`) — and, while it collides with another
    /// session, move it to a worktree of its own (`LaneMenu`). One that runs in the
    /// background can be ended (`DeskMenu`), one that takes prompts can be told what comes next
    /// (`TaskMenu`), and one that works can be stopped (`StopMenu`).
    override func menu(for event: NSEvent) -> NSMenu? {
        let first = HandoffMenu.shared.menu(for: session,
                                            runningOut: Handoff.runningOut(session, readings: UsageCenter.shared.readings))
        // Its effort, model and conversation, where the agent lets them be changed.
        let handoff = ControlMenu.shared.adding(to: first, for: session)
        let menu = RewindMenu.shared.adding(to: ReplayMenu.shared.adding(to: handoff, for: session), for: session)
        // A colliding row can be moved out of the shared checkout (`Lanes`).
        let more = PageShareMenu.adding(to: WorksMenu.adding(to: ShowMenu.adding(to: menu, for: session), for: session), for: session, ports: AgentPortsCache.shared.ports(for: session))
        let whole = DeskMenu.shared.adding(to: LaneMenu.shared.adding(to: PullOpener.adding(to: SessionMenu.adding(to: more, for: session), for: session), for: session), for: session)
        return StopMenu.shared.adding(to: TaskMenu.shared.adding(to: whole, for: session), for: session)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick(session)
        return true
    }
    /// See IslandButton: the panel never becomes key, so a click has to be taken
    /// as a real click rather than an activation.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        switch style {
        case .hero:
            NSColor.white.withAlphaComponent(hovered ? 0.085 : 0.055).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        case .compact:
            if hovered {
                NSColor.white.withAlphaComponent(0.07).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            }
        }
        drawProgress()
    }

    /// Two points along the bottom edge: how much of its own plan the agent has
    /// done. Only while it works — a finished plan is the recap's to report.
    private func drawProgress() {
        guard session.state.isWorking, let todo = session.todo else { return }
        let inset: CGFloat = style == .hero ? 10 : 4
        let track = NSRect(x: inset, y: 1, width: bounds.width - inset * 2, height: 2)
        NSColor.white.withAlphaComponent(0.10).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1, yRadius: 1).fill()
        guard todo.done > 0 else { return }
        var fill = track
        fill.size.width = max(2, track.width * todo.fraction)
        NSColor(srgbRed: 0.45, green: 0.72, blue: 1, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 1, yRadius: 1).fill()
    }
}

/// A rounded translucent pill behind a chip label.
final class ChipBox: NSView {
    init(label: NSTextField) {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.11).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
    }
}

/// "out ~15:40 ↗" on a session whose quota is nearly gone: a click opens Continue
/// in ▸, the row's own right-click menu, so the way out is where the warning is.
final class HandoffChip: NSView {
    private let session: Session
    private let forecast: UsagePace.Forecast

    init(session: Session, forecast: UsagePace.Forecast) {
        self.session = session
        self.forecast = forecast
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: UsagePace.short(forecast) + " ↗")
        label.font = .monospacedSystemFont(ofSize: 9, weight: .semibold)
        label.textColor = IconRenderer.legibleOnDark(IconRenderer.amberDot)
        let box = ChipBox(label: label)
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        toolTip = "\(session.agent.name)'s limit runs out ~\(UsageCenter.when(forecast.runsOutAt)) at this pace. "
            + "Click to carry on in another agent."
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Limit runs out at \(UsageCenter.when(forecast.runsOutAt)). Continue in another agent")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Taken here, not passed to the row: a click on the chip is not a jump.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { pop() }
    override func accessibilityPerformPress() -> Bool { pop(); return true }

    private func pop() {
        guard let menu = HandoffMenu.shared.menu(for: session, runningOut: forecast) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)   // under it: not flipped
    }
}

/// The row's face while a file hovers over it: who it would go to, or why not.
final class DropHint: NSView {
    private let label = NSTextField(labelWithString: "")
    private var colour = NSColor.white
    private var refused = false

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ text: String, colour: NSColor, refused: Bool) {
        label.stringValue = text
        label.textColor = refused ? IslandInk.quiet : .white
        self.colour = colour
        self.refused = refused
        isHidden = false
        needsDisplay = true
        setAccessibilityLabel(text)
    }

    /// Drags pass through to the row underneath; this only draws.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 9, yRadius: 9)
        NSColor(white: 0.06, alpha: 0.94).setFill()
        path.fill()
        (refused ? NSColor.white.withAlphaComponent(0.06) : colour.withAlphaComponent(0.28)).setFill()
        path.fill()
        guard !refused else { return }
        colour.setStroke()
        path.lineWidth = 1.5
        let dashes: [CGFloat] = [5, 3]
        path.setLineDash(dashes, count: 2, phase: 0)
        path.stroke()
    }
}
