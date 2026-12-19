import AppKit

/// The furniture of a drawn page in Your Day's window — the Session page and the
/// While You Were Away report: a back link on the left, the page's few controls on
/// the right, and one drawn, flipped document in a scroll view. Usage keeps its own
/// (it came first); these two share this one.
///
/// A page borrows the window the way Replay and Rewind do: its card is put aside and
/// put back by `leavePage()`, and every other page's `show…` calls that first. Only
/// ever opened by a click (CLAUDE.md rule 2).
final class WrapPagePane: NSView {
    fileprivate static var current: WrapPagePane?
    fileprivate static var card: NSView?

    var onBack: (() -> Void)?
    let page: WrapDrawnPage
    let controls = NSStackView()
    private let scroll = NSScrollView()

    init(page: WrapDrawnPage, frame: NSRect) {
        self.page = page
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

        controls.orientation = .horizontal
        controls.spacing = 10
        controls.alignment = .centerY
        controls.translatesAutoresizingMaskIntoConstraints = false

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = page
        scroll.translatesAutoresizingMaskIntoConstraints = false

        addSubview(back)
        addSubview(controls)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            back.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -36),
            controls.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: back.bottomAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func goBack() { onBack?(); WrapWindow.shared.show(.today) }

    /// After the page's model changed: its height follows what it holds.
    func relayout() {
        let w = scroll.contentSize.width
        page.frame = NSRect(x: 0, y: 0, width: w, height: page.fittingHeight(width: w))
        page.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let w = scroll.contentSize.width, h = page.fittingHeight(width: w)
        if page.frame.width != w || page.frame.height != h { page.frame = NSRect(x: 0, y: 0, width: w, height: h) }
    }
}

extension WrapWindow {
    /// Puts `page` into the window in place of what is there, Your Day's card aside.
    @discardableResult
    func showPage(_ page: WrapDrawnPage, title: String, configure: (WrapPagePane) -> Void) -> WrapPagePane {
        leaveReplay()
        leaveRewind()
        leaveUsage()
        leavePage()
        let window = hostWindow
        WrapPagePane.card = window.contentView
        let pane = WrapPagePane(page: page, frame: window.contentView?.frame ?? NSRect(x: 0, y: 0, width: 720, height: 560))
        pane.onBack = { [weak self] in self?.leavePage() }
        configure(pane)
        window.contentView = pane
        WrapPagePane.current = pane
        window.title = title
        pane.relayout()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return pane
    }

    /// Puts Your Day's card back.
    func leavePage() {
        guard let pane = WrapPagePane.current, let window = pane.window, let card = WrapPagePane.card else { return }
        window.contentView = card
        window.title = "Your Day"
        WrapPagePane.current = nil
        WrapPagePane.card = nil
    }
}

/// A page drawn top to bottom, paper and ink. Subclasses draw in `drawPage` and
/// say how tall they are in `fittingHeight`.
class WrapDrawnPage: NSView {
    override var isFlipped: Bool { true }
    let margin: CGFloat = 36

    func fittingHeight(width: CGFloat) -> CGFloat { 400 }

    /// Rows a click leads somewhere from, as drawn: rect and what it opens.
    var hotspots: [(CGRect, () -> Void)] = []
    private var tracking: NSTrackingArea?
    var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        WrapStyle.paper.setFill()
        bounds.fill()
        hotspots = []
        drawPage(width: bounds.width - margin * 2)
    }

    func drawPage(width: CGFloat) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hovered = hotspots.firstIndex { $0.0.contains(p) }
    }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hotspots.first { $0.0.contains(p) }?.1()
    }
    override func resetCursorRects() {
        for h in hotspots { addCursorRect(h.0, cursor: .pointingHand) }
    }

    // MARK: - Drawing helpers

    /// Draws `s` and returns its height. `oneLine` truncates instead of wrapping.
    @discardableResult
    func text(_ s: String, _ font: NSFont, _ colour: NSColor, x: CGFloat? = nil, y: CGFloat,
              width: CGFloat, align: NSTextAlignment = .left, oneLine: Bool = false,
              truncation: NSLineBreakMode = .byTruncatingTail) -> CGFloat {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = oneLine ? truncation : .byWordWrapping
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: p])
        if oneLine {
            let h = ceil(font.ascender - font.descender + font.leading)
            a.draw(with: NSRect(x: x ?? margin, y: y, width: width, height: h),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return h
        }
        let r = a.boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        a.draw(with: NSRect(x: x ?? margin, y: y, width: width, height: ceil(r.height) + 2),
               options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(r.height)
    }

    static func textHeight(_ s: String, _ font: NSFont, width: CGFloat) -> CGFloat {
        let a = NSAttributedString(string: s, attributes: [.font: font])
        return ceil(a.boundingRect(with: NSSize(width: width, height: 10_000),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    func textWidth(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }

    /// A section heading and the hairline under it; returns the y below.
    func heading(_ s: String, y: CGFloat, width: CGFloat, trailing: String? = nil) -> CGFloat {
        text(s, .systemFont(ofSize: 15, weight: .semibold), WrapStyle.ink, y: y, width: width)
        if let trailing {
            text(trailing, .systemFont(ofSize: 11), WrapStyle.tertiary, y: y + 3, width: width, align: .right)
        }
        WrapStyle.hairline.setFill()
        CGRect(x: margin, y: y + 26, width: width, height: 1).fill()
        return y + 36
    }

    /// Up to four figures side by side: label, number, a quiet line under it.
    func figures(_ items: [(String, String, String)], y: CGFloat, width: CGFloat) -> CGFloat {
        guard !items.isEmpty else { return y }
        let col = width / CGFloat(items.count)
        for (i, f) in items.enumerated() {
            let x = margin + CGFloat(i) * col
            text(f.0, .systemFont(ofSize: 11, weight: .medium), WrapStyle.secondary, x: x, y: y, width: col - 12, oneLine: true)
            text(f.1, .monospacedDigitSystemFont(ofSize: 22, weight: .semibold), WrapStyle.ink, x: x, y: y + 16,
                 width: col - 12, oneLine: true)
            text(f.2, .systemFont(ofSize: 11), WrapStyle.tertiary, x: x, y: y + 44, width: col - 12, oneLine: true)
        }
        return y + 66
    }

    /// The page as a bitmap, the way an export or a verification needs it.
    func bitmap(width: CGFloat = 720) -> NSBitmapImageRep? {
        frame = NSRect(x: 0, y: 0, width: width, height: fittingHeight(width: width))
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "HH:mm"
        return f
    }()
    static let dayClock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEE d MMM, HH:mm"
        return f
    }()

    /// "14:02" today, "Thu 18 Dec, 14:02" before.
    static func when(_ d: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? clock.string(from: d) : dayClock.string(from: d)
    }
}
