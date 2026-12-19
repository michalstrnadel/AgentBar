import Cocoa

/// The hand-off walk, drawn (`HandoffWalk` is the math). A layer over the island's
/// content that takes no clicks, plays once and takes itself away. Every frame is
/// placed from `HandoffWalk` on a timer rather than handed to Core Animation, so the
/// pixel snapping and the steps are exactly what the tests pin.
final class HandoffWalkView: NSView {
    /// The walker's frames: Clawd's walk, or a single resting mark that bobs.
    struct Walker {
        let frames: [CGImage]
        let fps: Double
        let size: CGSize
    }

    let walk: HandoffWalk
    private let walker: Walker
    private let figure = CALayer()
    private var notes: [CALayer] = []
    private var timer: Timer?
    private var started: CFTimeInterval = 0
    private var onEnd: (() -> Void)?
    /// Asked every frame: false ends the walk early (the island closed under it).
    var stillShowing: () -> Bool = { true }

    init(frame: NSRect, walk: HandoffWalk, walker: Walker) {
        self.walk = walk
        self.walker = walker
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        figure.bounds = CGRect(origin: .zero, size: walker.size)
        figure.contentsGravity = .resizeAspect
        figure.magnificationFilter = .nearest
        figure.minificationFilter = .nearest
        figure.isHidden = walk.reduceMotion
        figure.actions = Self.noActions
        layer?.addSublayer(figure)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private static let noActions: [String: CAAction] = [
        "position": NSNull(), "contents": NSNull(), "opacity": NSNull(), "hidden": NSNull(), "bounds": NSNull(),
    ]

    /// Never in the way: every click goes to whatever is under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func play(onEnd: @escaping () -> Void) {
        self.onEnd = onEnd
        if let scale = window?.backingScaleFactor { layer?.contentsScale = scale; figure.contentsScale = scale }
        started = CACurrentMediaTime()
        render(at: 0)
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func cancel() { finish() }

    private func tick() {
        let t = CACurrentMediaTime() - started
        guard t < walk.duration, stillShowing() else { finish(); return }
        render(at: t)
    }

    /// One frame of the walk at `t` — also what the offscreen frame strip draws.
    func render(at t: TimeInterval) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let p = walk.walker(at: t), !walker.frames.isEmpty {
            figure.isHidden = false
            let i = walk.frame(at: t, count: walker.frames.count, fps: walker.fps)
            figure.contents = walker.frames[min(i, walker.frames.count - 1)]
            // A single mark has no steps of its own; `walker(at:)` already lifted it.
            // Walk frames carry their own steps, so the lift comes back off.
            let lift = walker.frames.count > 1 ? walk.lift(at: t) : 0
            figure.position = CGPoint(x: p.x, y: p.y - lift)
        } else {
            figure.isHidden = true
        }
        let states = walk.notes(at: t)
        while notes.count < states.count {
            let l = CALayer()
            l.contents = Self.noteImage
            l.bounds = CGRect(x: 0, y: 0, width: Self.noteSize.width, height: Self.noteSize.height)
            l.magnificationFilter = .nearest
            l.actions = Self.noActions
            layer?.addSublayer(l)
            notes.append(l)
        }
        for (i, l) in notes.enumerated() {
            guard i < states.count else { l.isHidden = true; continue }
            l.isHidden = false
            l.position = states[i].position
            l.opacity = Float(states[i].opacity)
        }
        CATransaction.commit()
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        removeFromSuperview()
        let end = onEnd
        onEnd = nil
        end?()
    }

    // MARK: - The note

    /// One point per pixel, like the marks it sits beside.
    static let noteSize = CGSize(width: 9, height: 6)

    /// A folded note: off-white paper, one fold across it, a pixel of ink at its
    /// edge so it reads as paper on the island's black. Nothing else.
    static let noteImage: CGImage? = {
        let art = [
            "ppppppppp",
            "ppppppppp",
            "fffffffff",
            "ppppppppp",
            "ppppppppp",
            "sssssssss",
        ]
        let w = art[0].count, h = art.count
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let paper = WrapStyle.paper.cgColor
        let fold = WrapStyle.ink.withAlphaComponent(0.35).cgColor
        let shade = WrapStyle.paper.blended(withFraction: 0.18, of: WrapStyle.ink)?.cgColor ?? paper
        for (row, line) in art.enumerated() {
            for (col, c) in line.enumerated() {
                // Fold over paper, so the fold line is ink on the page, not a hole.
                ctx.setFillColor(paper)
                let y = h - 1 - row   // CG's origin is the bottom-left
                ctx.fill(CGRect(x: col, y: y, width: 1, height: 1))
                switch c {
                case "f": ctx.setFillColor(fold)
                case "s": ctx.setFillColor(shade)
                default: continue
                }
                ctx.fill(CGRect(x: col, y: y, width: 1, height: 1))
            }
        }
        return ctx.makeImage()
    }()
}
