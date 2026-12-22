import Cocoa

/// Page 3 of the welcome window (`WelcomePage.tryIt`): three things to try, none of
/// them real.
///
/// - **Try an approval** raises one request where a real one waits — through the
///   installed hook to a command nobody runs (`ApprovalSelfTest`), or as the
///   on-screen-only `DemoApproval` before the hooks are in.
/// - **Stop all** draws the island's stopped state (`IslandStoppedView`) on a stage in
///   this window, from `TourDemo`'s made-up state. `PauseSwitch` is never asked, no
///   `paused` file is written, and no agent is refused anything.
/// - **Rewind** draws the Rewind page's line (`RewindTimeline`) and held button over
///   made-up points. The hold changes nothing: no engine runs, no file moves.
///
/// Stop and Rewind play here rather than in the live island on purpose: a stopped
/// island hides its rows, and a made-up stop must never hide a real request.
final class WelcomeTryPageView: NSStackView {
    var onReact: (WelcomeWindow.Reaction) -> Void = { _ in }
    var onResize: () -> Void = {}

    let demo = TourDemo()
    private let width: CGFloat
    private var tryButton: NSButton!
    private var tryCaption: NSTextField!
    private var stopCaption: NSTextField!
    private var rewindCaption: NSTextField!
    private let stage = NSStackView()
    private var staged: TourDemo.Kind?
    /// What **Try an approval** has on screen, so its directions follow the island
    /// when the island is moved while the request waits.
    private var trying: WelcomeWindow.Trial?

    // The rewind stage's moving parts.
    private var points: [Rewind.Point] = []
    private var timeline: RewindTimeline?
    private var pointLine: NSTextField?
    private var summary: NSTextField?
    private var holdRow: NSStackView?

    private static let buttonWidth: CGFloat = 124
    private static let stopIntro = "What the island looks like with every agent stopped. Nothing stops."
    private static let rewindIntro = "Go back to an earlier point of a made-up project. No file moves."

    init(width: CGFloat) {
        self.width = width
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12

        tryButton = button("Try an approval", #selector(tryApproval))
        tryCaption = caption("A request to answer before any agent asks. Nothing runs.")
        stopCaption = caption(Self.stopIntro)
        rewindCaption = caption(Self.rewindIntro)
        addArrangedSubview(line(tryButton, tryCaption))
        addArrangedSubview(line(button("Stop all", #selector(tryStop)), stopCaption))
        addArrangedSubview(line(button("Rewind", #selector(tryRewind)), rewindCaption))

        stage.orientation = .vertical
        stage.alignment = .leading
        stage.isHidden = true
        addArrangedSubview(stage)
        setCustomSpacing(16, after: arrangedSubviews[2])

        DemoApproval.shared.onFinish = { [weak self] how in self?.demoFinished(how) }
        demo.onChange = { [weak self] in self?.sync() }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.widthAnchor.constraint(equalToConstant: Self.buttonWidth).isActive = true
        return b
    }

    private func caption(_ text: String) -> NSTextField {
        WelcomeTourChrome.caption(text, width: width - Self.buttonWidth - 12)
    }

    private func line(_ button: NSButton, _ caption: NSTextField) -> NSView {
        let row = NSStackView(views: [button, caption])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 12
        return row
    }

    /// The approval's directions follow the island if it moved meanwhile.
    func reload() {
        if let trying { tryCaption.stringValue = WelcomeWindow.waitingCaption(trying) }
    }

    /// The page was turned or the window closed: a demo stop or rewind ends with it.
    /// A demo approval stays where it waits, and times out by itself like a real one.
    func leave() {
        if demo.active == .stop { onReact(.resumed) }
        demo.end()
    }

    // MARK: - Approval

    /// A real one when the hooks are in: the installed permission hook raises a
    /// request exactly as an agent's would, the card is the real card, and your
    /// answer goes back through the real path — to a command nobody runs. Until
    /// the hooks are in, the demo stands in, and says it is one.
    @objc private func tryApproval() {
        if HookInstaller.finished, HookInstaller.resolvedNode != nil,
           FileManager.default.fileExists(atPath: HookInstaller.installedHooks
               .appendingPathComponent("claude/permission.js").path) {
            tryButton.isEnabled = false
            trying = .real
            say(tryCaption, WelcomeWindow.waitingCaption(.real))
            ApprovalSelfTest.run(timeout: 120) { [weak self] outcome in
                self?.trying = nil
                self?.tryButton?.isEnabled = true
                switch outcome {
                case .answered(let how):
                    if how == "allow" { self?.onReact(.nod) }
                    self?.say(self?.tryCaption, (how == "allow" ? "✓ Allowed" : "✕ Denied")
                        + " — through the same hook every agent uses. Nothing ran: the command "
                        + "had no agent behind it.")
                default:
                    self?.say(self?.tryCaption, outcome.line)
                }
            }
            return
        }
        DemoApproval.shared.start()
        guard DemoApproval.shared.isActive else { return }
        tryButton.isEnabled = false
        trying = .demo
        say(tryCaption, WelcomeWindow.waitingCaption(.demo))
    }

    private func demoFinished(_ how: String) {
        // The window may be closed by now; the demo ended all the same.
        trying = nil
        tryButton?.isEnabled = true
        let what: String
        switch how {
        case "allow", "always": what = "✓ Allowed."; onReact(.nod)
        case "deny": what = "✕ Denied."
        case "defer": what = "Handed back to the terminal."
        default: what = "The demo timed out, the way a real request does."
        }
        say(tryCaption, how == "expired" ? what
            : what + " That's the whole thing — and nothing ran: it was a demo.")
    }

    /// A line runs to two rows once it has something to say, and the window makes
    /// room for it.
    private func say(_ field: NSTextField?, _ text: String) {
        field?.stringValue = text
        onResize()
    }

    // MARK: - Stop and Rewind

    @objc private func tryStop() {
        guard demo.active != .stop else { return }
        demo.stop()
        onReact(.stopped)
        say(stopCaption, "Every agent's next tool call would be refused and its running commands "
            + "frozen. Hold resume to end the demo.")
    }

    @objc private func tryRewind() {
        if demo.active == .stop { onReact(.resumed) }
        demo.showRewind()
        say(rewindCaption, "Pick a point on the line, then hold the button. Nothing is put back.")
    }

    /// The stage follows the demo: built when the kind changes, updated in place when
    /// only the chosen point or the outcome did — a hold in progress keeps its button.
    private func sync() {
        if demo.active != staged {
            // The line of the demo that just ended: what resuming means after a resume,
            // its first words again when another demo took its place.
            if staged == .stop {
                stopCaption.stringValue = demo.active == nil
                    ? "Resumed. For real, the stop button sits in the island's footer, "
                        + "and the menu has Stop All Agents."
                    : Self.stopIntro
            }
            if staged == .rewind { rewindCaption.stringValue = Self.rewindIntro }
            staged = demo.active
            stage.arrangedSubviews.forEach { $0.removeFromSuperview() }
            timeline = nil; pointLine = nil; summary = nil; holdRow = nil
            switch demo.active {
            case .stop: stage.addArrangedSubview(stopStage())
            case .rewind: stage.addArrangedSubview(rewindStage())
            case nil: break
            }
            stage.isHidden = demo.active == nil
        }
        if demo.active == .rewind { syncRewind() }
        onResize()
    }

    /// The open island while stopped, on a black panel the island's shape and ink.
    private func stopStage() -> NSView {
        let panel = NSView()
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.wantsLayer = true
        panel.layer?.backgroundColor = NSColor.black.cgColor
        panel.layer?.cornerRadius = 16
        panel.translatesAutoresizingMaskIntoConstraints = false
        let inner = width - 36
        let stopped = IslandStoppedView(agents: 1, state: demo.stopState, width: inner) { [weak self] in
            guard let self, self.demo.active == .stop else { return }
            self.demo.resume()
            self.onReact(.resumed)
        }
        panel.addSubview(stopped)
        NSLayoutConstraint.activate([
            panel.widthAnchor.constraint(equalToConstant: width),
            stopped.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            stopped.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
            stopped.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -10),
        ])
        return panel
    }

    /// The Rewind page in small: paper and ink, one hairline of neutral ticks, the
    /// chosen one in ink, and the held button.
    private func rewindStage() -> NSView {
        let panel = NSView()
        panel.appearance = NSAppearance(named: .aqua)
        panel.wantsLayer = true
        panel.layer?.backgroundColor = WrapStyle.paper.cgColor
        panel.layer?.cornerRadius = 8
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = WrapStyle.hairline.cgColor
        panel.translatesAutoresizingMaskIntoConstraints = false

        let now = Date()
        points = TourDemo.points(now: now)
        let title = NSTextField(labelWithString: TourDemo.project)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = WrapStyle.ink
        let sub = NSTextField(labelWithString: "\(points.count) points · last \(Rewind.ago(points.last!.date, now: now))"
                              + " · newest on the right · a demo")
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = WrapStyle.secondary

        let t = RewindTimeline()
        t.translatesAutoresizingMaskIntoConstraints = false
        t.points = points
        t.selected = demo.chosenPoint
        t.onSelect = { [weak self] i in self?.demo.choose(i, points: self?.points.count ?? 0) }
        timeline = t

        let point = NSTextField(labelWithString: "")
        point.font = .systemFont(ofSize: 12, weight: .medium)
        point.textColor = WrapStyle.ink
        pointLine = point
        let sum = NSTextField(wrappingLabelWithString: "")
        sum.font = .systemFont(ofSize: 12)
        sum.textColor = WrapStyle.ink
        sum.preferredMaxLayoutWidth = width - 32
        summary = sum
        let hold = NSStackView()
        hold.orientation = .horizontal
        holdRow = hold

        let col = WelcomeTourChrome.column([title, sub, t, point, sum, hold], spacing: 8)
        col.setCustomSpacing(2, after: title)
        col.setCustomSpacing(12, after: sub)
        col.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(col)
        NSLayoutConstraint.activate([
            panel.widthAnchor.constraint(equalToConstant: width),
            col.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16),
            col.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -16),
            col.topAnchor.constraint(equalTo: panel.topAnchor, constant: 14),
            col.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -14),
            t.widthAnchor.constraint(equalTo: col.widthAnchor),
            t.heightAnchor.constraint(equalToConstant: 56),
        ])
        return panel
    }

    private func syncRewind() {
        guard points.indices.contains(demo.chosenPoint) else { return }
        let p = points[demo.chosenPoint]
        timeline?.selected = demo.chosenPoint
        let time = DateFormatter.localizedString(from: p.date, dateStyle: .none, timeStyle: .short)
        pointLine?.stringValue = "\(time) · \(p.why) · \(Agent.byID(p.agent).name)"
            + (p.cmd.isEmpty ? "" : " · $ \(p.cmd)")
        summary?.stringValue = TourDemo.summary(index: demo.chosenPoint, rewound: demo.rewound)
        guard let holdRow else { return }
        holdRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !demo.rewound else { return }
        let b = HoldButton(title: "rewind to \(time)", hint: nil, hold: 0.8, onPaper: true) { [weak self] in
            guard let self, self.demo.active == .rewind else { return }
            self.demo.commitRewind()
            self.onReact(.rewound)
        }
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        holdRow.addArrangedSubview(b)
    }
}
