import Cocoa

/// The card beside a ring: whose it is, which model, and what is left of up to two
/// windows. A provider that publishes no limit gets its own sentence instead of a
/// number, and a window past its reset says so: nobody has measured the new one.
final class EdgeUsageCard: NSView {
    static let size = NSSize(width: 232, height: 104)

    private static let leading: CGFloat = 20
    private static let trailing: CGFloat = 12
    private static let column: CGFloat = 106
    private static let gap: CGFloat = 7

    /// One window as the card words it.
    struct Figure: Equatable {
        /// "27%", or nil for a window that has rolled over.
        let left: String?
        let window: String
        let resets: String
    }

    private let name: String
    private let model: String?
    private let figures: [Figure]
    private let sentence: String
    private let pin = IslandButton()
    private let onPin: () -> Void

    init(name: String, model: String?, reading: UsageCenter.Reading?, stateLine: String,
         pinned: Bool, onPin: @escaping () -> Void) {
        self.name = name
        self.model = model.flatMap { $0.isEmpty ? nil : $0 }
        self.onPin = onPin
        figures = (reading?.windows ?? []).prefix(2).map { Self.figure($0) }
        // The provider's own words, then why there is no more than that.
        let said = [reading?.text, reading?.note].compactMap { $0 }.filter { !$0.isEmpty }
        sentence = said.isEmpty ? stateLine : said.joined(separator: "\n")
        super.init(frame: NSRect(origin: .zero, size: Self.size))

        let symbol = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        pin.image = symbol
        pin.imagePosition = .imageOnly
        pin.isBordered = false
        pin.setButtonType(.momentaryChange)
        pin.refusesFirstResponder = true
        pin.contentTintColor = pinned ? .white : IslandInk.quiet
        pin.target = self
        pin.action = #selector(pinClicked)
        pin.toolTip = pinned ? "Unpin" : "Keep open"
        pin.setAccessibilityLabel(pinned ? "Unpin this card" : "Keep this card open")
        pin.frame = NSRect(x: Self.size.width - Self.trailing - 24, y: 10, width: 24, height: 24)
        addSubview(pin)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(spoken)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Words

    static func figure(_ w: UsageWindow, now: Date = Date()) -> Figure {
        let name = windowName(w.name)
        guard !w.expired(now: now), w.usedPercent.isFinite else {
            return Figure(left: nil, window: name, resets: "no new reading")
        }
        return Figure(left: EdgeRing.percent(w.remainingPercent), window: name,
                      resets: w.resetsAt.map { "resets " + UsageCenter.when($0, now: now) } ?? "")
    }

    /// The providers' short names spelled out; the card has the room a meter has not.
    static func windowName(_ short: String) -> String {
        if short == "weekly" { return "Week" }
        guard let unit = short.last, let n = Int(short.dropLast()) else { return short }
        switch unit {
        case "h": return n == 1 ? "1 hour" : "\(n) hours"
        case "m": return "\(n) minutes"
        default:  return short
        }
    }

    private var spoken: String {
        let body = figures.isEmpty ? [sentence] : figures.map { f in
            let left = f.left.map { "\($0) left" } ?? "window reset"
            return "\(f.window): \(left)" + (f.resets.isEmpty ? "" : ", \(f.resets)")
        }
        return ([name] + (model.map { [$0] } ?? []) + body).joined(separator: ". ")
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let white = NSColor.white
        let end = pin.frame.minX - 4
        // The name keeps its width up to most of the line; the model takes the rest.
        let nameFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let room = end - Self.leading
        let nameWidth = min(width(name, nameFont), model == nil ? room : room * 0.62)
        text(name, x: Self.leading, y: 13, width: nameWidth, font: nameFont, colour: white)
        if let model {
            let x = Self.leading + nameWidth + Self.gap
            text(model, x: x, y: 14.5, width: end - x, font: .systemFont(ofSize: 11.5),
                 colour: IslandInk.quiet)
        }

        guard !figures.isEmpty else {
            return paragraph(sentence, in: NSRect(x: Self.leading, y: 40,
                                                  width: bounds.width - Self.leading - Self.trailing,
                                                  height: 54))
        }
        let column = figures.count == 1 ? bounds.width - Self.leading - Self.trailing : Self.column
        for (i, figure) in figures.enumerated() {
            draw(figure, x: Self.leading + CGFloat(i) * Self.column, width: column - 6)
        }
    }

    private func draw(_ figure: Figure, x: CGFloat, width limit: CGFloat) {
        let big = NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .medium)
        if let left = figure.left {
            let w = width(left, big)
            text(left, x: x, y: 35, width: limit, font: big, colour: .white)
            text("left", x: x + w + 4, y: 47, width: limit - w - 4, font: .systemFont(ofSize: 11),
                 colour: NSColor.white.withAlphaComponent(0.6))
        } else {
            text("Reset", x: x, y: 44, width: limit, font: .systemFont(ofSize: 15, weight: .medium),
                 colour: NSColor.white.withAlphaComponent(0.8))
        }
        text(figure.window, x: x, y: 67, width: limit, font: .systemFont(ofSize: 11, weight: .medium),
             colour: NSColor.white.withAlphaComponent(0.8))
        text(figure.resets, x: x, y: 81, width: limit,
             font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular), colour: IslandInk.quiet)
    }

    private func width(_ s: String, _ font: NSFont) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }

    private func text(_ s: String, x: CGFloat, y: CGFloat, width: CGFloat, font: NSFont, colour: NSColor) {
        guard width > 0 else { return }
        (s as NSString).draw(in: NSRect(x: x, y: y, width: width, height: font.pointSize * 1.4),
                             withAttributes: [.font: font, .foregroundColor: colour,
                                              .paragraphStyle: Self.truncating])
    }

    private func paragraph(_ s: String, in rect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        (s as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: NSFont.systemFont(ofSize: 12.5),
                                          .foregroundColor: NSColor.white.withAlphaComponent(0.8),
                                          .paragraphStyle: style], context: nil)
    }

    private static let truncating: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    @objc private func pinClicked() { onPin() }
}
