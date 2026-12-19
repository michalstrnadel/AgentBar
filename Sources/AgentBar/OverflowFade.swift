import Cocoa

/// The island's edge when rows run past it: black melting into the rows over a
/// short strip, drawn over the scroll view. The panel is solid black, so a gradient
/// to clear over it reads exactly like the content fading out — no layer mask on
/// the clip view, which AppKit would recut on every scroll tick.
///
/// It takes no clicks (`hitTest` returns nil): a row half under the fade is still
/// the row.
final class OverflowFade: NSView {
    enum Edge { case top, bottom }

    static let height: CGFloat = 22
    /// Content hidden past an edge by less than this is a rounding error, not more
    /// rows: no fade for it.
    static let slack: CGFloat = 1

    /// Which edges have rows past them. `offset` is the clip view's distance from
    /// the top of a flipped document.
    static func edges(offset: CGFloat, visible: CGFloat, content: CGFloat) -> (top: Bool, bottom: Bool) {
        (top: offset > slack, bottom: content - (offset + visible) > slack)
    }

    private let gradient = CAGradientLayer()
    private let edge: Edge

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
        gradient.colors = [NSColor.black.cgColor, NSColor.black.withAlphaComponent(0).cgColor]
        // Layer space is unflipped: y 0 is the bottom. The opaque end sits on the edge.
        gradient.startPoint = CGPoint(x: 0.5, y: edge == .bottom ? 0 : 1)
        gradient.endPoint = CGPoint(x: 0.5, y: edge == .bottom ? 1 : 0)
        layer?.addSublayer(gradient)
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ on: Bool, animated: Bool) {
        let target: CGFloat = on ? 1 : 0
        guard alphaValue != target else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            alphaValue = target
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            animator().alphaValue = target
        }
    }
}
