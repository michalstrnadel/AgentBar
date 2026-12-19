import Cocoa

/// One running session in the launcher's list: project and branch, the agent and
/// what it is doing, and its dev server when it started one. Plain text on the
/// panel; the selected row gets the system's selection fill and nothing moves, so
/// there is nothing for Reduce Motion to take away.
final class LauncherSessionRow: NSView {
    let sessionID: String
    private let onClick: () -> Void
    var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }

    static let height: CGFloat = 24

    init(session s: Session, branch: String?, ports: [Int], onClick: @escaping () -> Void) {
        sessionID = s.id
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithAttributedString: Self.title(s, branch: branch))
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        var trailing = trailingAnchor
        var inset: CGFloat = -8
        if let port = AgentPorts.label(ports) {
            let p = NSTextField(labelWithString: port)
            p.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            p.textColor = .tertiaryLabelColor
            p.setContentCompressionResistancePriority(.required, for: .horizontal)
            p.translatesAutoresizingMaskIntoConstraints = false
            addSubview(p)
            NSLayoutConstraint.activate([
                p.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                p.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            trailing = p.leadingAnchor
            inset = -10
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing, constant: inset),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Jump to " + Self.title(s, branch: branch).string
                              + (ports.first.map { ", serving localhost:\($0)" } ?? ""))
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `webshop · main   Claude Code — fix the auth bug`
    static func title(_ s: Session, branch: String?) -> NSAttributedString {
        let name = s.project.isEmpty ? (s.cwd as NSString).lastPathComponent : s.project
        let out = NSMutableAttributedString(string: name + (branch.map { " · " + $0 } ?? ""), attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ])
        out.append(NSAttributedString(string: "   " + s.agent.name + " — " + doing(s), attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        out.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// What the row says the session is about: waiting first, because that is what
    /// a jump will change; otherwise the last prompt, otherwise its state.
    static func doing(_ s: Session) -> String {
        if s.state == .permission { return s.permissionWord }
        if s.state == .question { return "asking you" }
        let prompt = s.prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if !prompt.isEmpty { return prompt }
        return s.state.isWorking ? "working" : "resting"
    }

    override func draw(_ dirtyRect: NSRect) {
        guard selected else { return }
        NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick()
    }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}
