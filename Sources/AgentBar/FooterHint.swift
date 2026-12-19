import AppKit

/// Says what a footer glyph does, in the footer itself, while the pointer is on it.
/// The island is a panel of an app that is almost never active, and AppKit draws
/// tooltips only for the active app, so the `toolTip` every glyph carries never
/// shows there. The hint takes the place of the usage meters for as long as the
/// pointer stays, then gives it back: nothing new appears on the island, and
/// nothing stays after you look away.
final class FooterHintSlot: NSView {
    private let label = NSTextField(labelWithString: "")
    private let resting: NSView?
    private static let fade: TimeInterval = 0.15

    init(resting: NSView?) {
        self.resting = resting
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let resting {
            resting.translatesAutoresizingMaskIntoConstraints = false
            addSubview(resting)
            NSLayoutConstraint.activate([
                resting.leadingAnchor.constraint(equalTo: leadingAnchor),
                resting.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                resting.centerYAnchor.constraint(equalTo: centerYAnchor),
                heightAnchor.constraint(greaterThanOrEqualTo: resting.heightAnchor),
            ])
        }
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.7)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.alphaValue = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 14),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `text` nil puts the meters back. Instant under Reduce Motion, and when the
    /// footer was just rebuilt under a pointer that never moved (`animated: false`).
    func show(_ text: String?, animated: Bool = true) {
        if let text { label.stringValue = text }
        let on = text != nil
        let apply = {
            self.label.animator().alphaValue = on ? 1 : 0
            self.resting?.animator().alphaValue = on ? 0 : 1
        }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            label.alphaValue = on ? 1 : 0
            resting?.alphaValue = on ? 0 : 1
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.fade
            apply()
        }
    }
}

/// A transparent layer over a glyph that reports the pointer arriving and leaving.
/// It takes no clicks (`hitTest` is nil), so the glyph under it works as before.
/// The footer is rebuilt about once a second while an agent works; a pointer that
/// was already resting on the old glyph is reported at once, without a fade, so
/// the hint does not blink on every rebuild.
final class HoverReporter: NSView {
    private let onChange: (_ inside: Bool, _ animated: Bool) -> Void
    private var tracking: NSTrackingArea?

    init(onChange: @escaping (_ inside: Bool, _ animated: Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Lays a reporter over `view`, edge to edge.
    @discardableResult
    static func attach(to view: NSView, onChange: @escaping (Bool, Bool) -> Void) -> HoverReporter {
        let r = HoverReporter(onChange: onChange)
        view.addSubview(r)
        NSLayoutConstraint.activate([
            r.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            r.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            r.topAnchor.constraint(equalTo: view.topAnchor),
            r.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        return r
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // Bounds are not final until the first layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            let p = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if self.bounds.contains(p) { self.onChange(true, false) }
        }
    }

    override func mouseEntered(with event: NSEvent) { onChange(true, true) }
    override func mouseExited(with event: NSEvent) { onChange(false, true) }
}
