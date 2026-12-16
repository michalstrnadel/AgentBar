import Cocoa

/// The nub's inside: the living mascot, and how many sessions it stands in for.
/// The count turns amber when one of them waits on the person, and then it shows
/// even for a single session, since a mark without a raised hand of its own has no
/// other way to say so.
final class EdgeNubLayer: CALayer {
    struct Content: Equatable {
        var mark: NSImage?
        var count = 0
        var waiting = false

        var counted: Bool { count >= 2 || (waiting && count >= 1) }

        static func == (a: Content, b: Content) -> Bool {
            a.mark === b.mark && a.count == b.count && a.waiting == b.waiting
        }
    }

    let mark = EdgeMarkLayer()
    private let slug = CALayer()
    private let number = CATextLayer()
    private var shown = Content()
    private var shownScale: CGFloat = 0

    override init() {
        super.init()
        slug.cornerRadius = 4
        number.alignmentMode = .center
        slug.addSublayer(number)
        addSublayer(mark)
        addSublayer(slug)
        slug.isHidden = true
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Laid out around the nub's centre, which the owner keeps in place.
    func show(_ content: Content, scale: CGFloat) {
        guard content != shown || scale != shownScale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        mark.show(content.mark, at: CGPoint(x: 0, y: content.counted ? 11 : 0), scale: scale)
        if content.count != shown.count || content.waiting != shown.waiting || scale != shownScale {
            slug.isHidden = !content.counted
            let text = NSAttributedString(string: "\(content.count)", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: content.waiting ? .black : NSColor.white.withAlphaComponent(0.75),
            ])
            let width = max(18, text.size().width.rounded(.up) + 10)
            slug.backgroundColor = content.waiting ? IconRenderer.amberDot.cgColor
                : NSColor.white.withAlphaComponent(0.13).cgColor
            slug.frame = CGRect(x: -width / 2, y: -24, width: width, height: 16)
            number.string = text
            number.contentsScale = scale
            number.frame = CGRect(x: 0, y: 1.5, width: width, height: 13)
        }
        shown = content
        shownScale = scale
    }
}
