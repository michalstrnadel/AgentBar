import Cocoa

/// The island on a side edge of the screen: a few coloured dots, the nub with the
/// living mascot, the rail with a ring per agent, and a card growing out of it.
///
/// It fills a window that never moves or changes size and draws one outline in it
/// (`EdgeShape`), whose numbers are on springs (`EdgeMotion`). What it shows is all
/// handed to it: it knows nothing of sessions, preferences or where the pointer is,
/// and it decides nothing. Opening and closing are `IslandController`'s.
///
/// Nothing runs while nothing moves. A sprite frame swaps the contents of one layer
/// when that layer is on screen, and otherwise is only remembered.
final class EdgeRailView: NSView {
    enum Stage: Equatable {
        case dot, nub, rail, card(agentID: String), full

        fileprivate var rank: Int {
            switch self {
            case .dot: return 0
            case .nub: return 1
            case .rail: return 2
            case .card: return 3
            case .full: return 4
            }
        }
        fileprivate var hasRail: Bool { rank >= 2 }
        fileprivate var hasCard: Bool { rank >= 3 }
    }

    var onRingClick: ((String) -> Void)?
    var onMenu: ((NSButton) -> Void)?

    private let side: IslandPlacement
    private(set) var stage = Stage.dot
    private var geometry = EdgeLayout(size: .zero)
    private lazy var motion = EdgeMotion(geometry.dotPose)
    private lazy var ticker = EdgeTicker { [weak self] dt in self?.frameTick(dt) }

    private let body = CAShapeLayer()
    /// Everything inside the outline, cut to it, so contents laid out at their
    /// final place are revealed by the shape instead of hanging out of it.
    private let inside = NSView()
    private let outline = CAShapeLayer()
    private let dotsLayer = CALayer()
    /// AgentBar's own eyes in place of the grey dot while nothing works or waits
    /// (`CharacterDriver`). The dot's size, never a point more.
    private let characterLayer = CALayer()
    private var characterImage: NSImage?
    let nubLayer = EdgeNubLayer()
    private let menuButton = EdgeMenuButton()
    private var buttons: [EdgeRingButton] = []

    private var dotColours: [NSColor] = []
    private var nub = EdgeNubLayer.Content()
    private var rings: [EdgeRing] = []
    private var marks: [String: NSImage] = [:]

    // The card: the one on screen, the one waiting for its text to fade, and how
    // visible the text is.
    private var card: NSView?
    private var cardSize = CGSize.zero
    private var next: (card: NSView?, size: CGSize, pose: EdgePose, gait: EdgeSpring.Gait)?
    private var leaving = false
    /// A move that neither starts nor ends at the nub passes its size without
    /// flashing the mascot for three frames.
    private var mascotShows = false
    private var textAlpha: CGFloat = 0
    /// Whose card it is; a full panel keeps growing from the ring that opened it.
    private var anchor: String?

    /// Without motion another card is there at once, so its buttons wait by the clock.
    private var deadUntil: CFTimeInterval = 0
    static let deadTime: CFTimeInterval = 0.3

    private static let textOut: CGFloat = 0.07
    private static let textIn: CGFloat = 0.11

    /// The system's setting, as a variable so a test can hold it still.
    lazy var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(side: IslandPlacement) {
        self.side = side
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        body.fillColor = NSColor.black.cgColor
        Self.castShadow(from: body)
        layer?.addSublayer(body)
        inside.wantsLayer = true
        inside.layer?.mask = outline
        inside.layer?.addSublayer(dotsLayer)
        characterLayer.bounds = CGRect(origin: .zero, size: CharacterArt.edgeCanvas)
        characterLayer.contentsGravity = .center
        inside.layer?.addSublayer(characterLayer)
        inside.layer?.addSublayer(nubLayer)
        addSubview(inside)
        menuButton.target = self
        menuButton.action = #selector(menuClicked)
        menuButton.isHidden = true
        addSubview(menuButton)
        paintDots()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Wide enough for the full panel beside the rail, as tall as the screen lets
    /// a window be. One size for every stage, so the window itself never animates.
    static func windowSize(for screen: NSScreen) -> NSSize {
        let area = screen.visibleFrame.size
        return NSSize(width: min(area.width, EdgeLayout.railWidth + IslandController.expandedWidth
                                    + 2 * IslandShape.earWidth + EdgeLayout.margin),
                      height: area.height)
    }

    static func castShadow(from layer: CALayer) {
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.38
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: -4)
    }

    // MARK: - What to show

    /// The running agents' colours, in the order given. None is one grey dot.
    func setDots(_ colors: [NSColor]) {
        let colours = Array(colors.prefix(EdgeLayout.maxDots))
        guard colours != dotColours else { return }
        dotColours = colours
        geometry.dots = max(1, colours.count)
        paintDots()
        reaim()
    }

    /// The character's eyes for the resting dot, or nil to give it back to the dots.
    /// Shown only in place of the grey dot of nobody running: an agent's coloured dot
    /// always wins.
    func setCharacter(_ image: NSImage?) {
        guard image !== characterImage else { return }
        let had = characterImage != nil
        characterImage = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        characterLayer.contentsScale = scale
        characterLayer.contents = image?.layerContents(forContentsScale: scale)
        CATransaction.commit()
        if had != (image != nil) { paintDots() }
    }

    /// Called for every sprite frame. Away from the nub it only remembers.
    func setNub(mark: NSImage?, count: Int, waiting: Bool) {
        let content = EdgeNubLayer.Content(mark: mark, count: count, waiting: waiting)
        guard content != nub else { return }
        nub = content
        if geometry.counted != content.counted {
            geometry.counted = content.counted
            if stage == .nub { reaim() }
        }
        if stage == .nub { nubLayer.show(nub, scale: scale) }
    }

    func setRings(_ rings: [EdgeRing]) {
        guard rings != self.rings else { return }
        let count = self.rings.count
        self.rings = rings
        marks = marks.filter { id, _ in rings.contains { $0.agentID == id } }
        let old = Dictionary(buttons.map { ($0.ring.agentID, $0) }, uniquingKeysWith: { a, _ in a })
        buttons = rings.map { ring in
            if let button = old[ring.agentID] {
                if button.ring != ring { button.show(ring) }
                return button
            }
            let button = EdgeRingButton(ring: ring)
            button.target = self
            button.action = #selector(ringClicked)
            button.isHidden = true
            inside.addSubview(button, positioned: .below, relativeTo: card)
            return button
        }
        for (id, button) in old where !rings.contains(where: { $0.agentID == id }) {
            button.removeFromSuperview()
        }
        geometry.rings = max(1, rings.count)
        if stage.hasRail {
            showMarks()
            if rings.count != count { reaim() }
            apply()
        }
    }

    func setMark(_ image: NSImage, for agentID: String) {
        guard marks[agentID] !== image else { return }
        marks[agentID] = image
        guard stage.hasRail else { return }
        buttons.first { $0.ring.agentID == agentID }?.show(mark: image, scale: scale)
    }

    /// Moves to a stage from wherever the shape is now, mid-flight or not. `card`
    /// is hosted for the stages that have one and let go for the rest.
    func setStage(_ stage: Stage, card newCard: NSView?, cardSize newSize: NSSize, animated: Bool) {
        let old = self.stage
        self.stage = stage
        if case .card(let id) = stage { anchor = id }
        mascotShows = stage == .nub || old == .nub || (old == stage && mascotShows)
        if old == .dot || old == .nub || stage == .nub { nubLayer.show(nub, scale: scale) }
        if stage.hasRail, !old.hasRail { showMarks() }

        let pose = pose(for: stage, cardSize: newSize)
        let gait: EdgeSpring.Gait = stage.rank > old.rank ? .opening
            : stage.rank < old.rank ? .closing : .sliding
        let still = !animated || reduceMotion()
        // A store tick that changes nothing must not fade the picture into itself.
        if still, animated, old != stage || card !== newCard && !(leaving && newCard == nil) { fade() }

        if stage.hasCard {
            let size = geometry.fitted(newSize)
            let fresh = card !== newCard
            // The caller names its cards: another name is another card, even in the same
            // place, and its buttons are dead until its words have faded in.
            let renamed = fresh && card?.identifier != newCard?.identifier
            let slides = !still && fresh && card != nil && textAlpha > 0
                && (old != stage || renamed || next != nil)
            if renamed, still, card != nil { deadUntil = CACurrentMediaTime() + Self.deadTime }
            if slides {
                // The words go first, then the shape moves: `advance` picks it up.
                next = (newCard, size, pose, gait)
            } else {
                next = nil
                // The same agent's card, redrawn: swapped in place, words and all.
                let redrawn = card != nil && !leaving && old == stage && !renamed
                host(newCard, size: size)
                if fresh, !redrawn { textAlpha = 0 }
                motion.aim(at: pose, gait: gait)
            }
            leaving = false
        } else {
            next = nil
            leaving = card != nil
            motion.aim(at: pose, gait: gait)
        }
        if !stage.hasRail { anchor = nil }

        if still { settle() } else { apply() }
        keepTime()
    }

    // MARK: - Geometry

    var restingDotRect: NSRect { rect(geometry.dotPose) }
    /// The resting dot's middle on screen: where the character's eyes look from.
    var restingDotCentreOnScreen: NSPoint? {
        guard let window else { return nil }
        let r = restingDotRect
        return window.convertPoint(toScreen: convert(NSPoint(x: r.midX, y: r.midY), to: nil))
    }
    var restingNubRect: NSRect { rect(geometry.nubPose) }

    private func rect(_ pose: EdgePose) -> NSRect {
        NSRect(x: side == .left ? 0 : bounds.width - pose.width, y: pose.bottom,
               width: pose.width, height: pose.top - pose.bottom)
    }

    private func depth(_ point: NSPoint) -> CGFloat {
        side == .left ? point.x : bounds.width - point.x
    }

    func contains(_ point: NSPoint) -> Bool {
        if stage == .dot, restingDotRect.contains(point) { return true }
        // The path's own edge is the screen's, and a pointer pushed against the
        // edge reports exactly that line.
        let inner = NSPoint(x: min(max(point.x, 0.1), bounds.width - 0.1), y: point.y)
        if abs(inner.x - point.x) <= 1.1, outline.path?.contains(inner) == true { return true }
        guard !menuButton.isHidden else { return false }
        let f = menuButton.frame
        return hypot(point.x - f.midX, point.y - f.midY) <= f.width / 2
    }

    func ring(at point: NSPoint) -> String? {
        guard stage.hasRail, (-1...EdgeLayout.railWidth).contains(depth(point)), contains(point),
              let i = geometry.ring(at: point.y), rings.indices.contains(i) else { return nil }
        return rings[i].agentID
    }

    /// Clicks belong to the desktop everywhere outside the outline, and everywhere
    /// at all until there is a rail. A card that is fading takes none: a click
    /// meant for the card that was there must not answer the one that replaces it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard stage.hasRail, contains(local), let hit = super.hitTest(point) else { return nil }
        if let card, hit.isDescendant(of: card), next != nil || leaving || textAlpha < 0.5
            || CACurrentMediaTime() < deadUntil { return self }
        return hit === inside ? self : hit
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func pose(for stage: Stage, cardSize: CGSize) -> EdgePose {
        switch stage {
        case .dot: return geometry.dotPose
        case .nub: return geometry.nubPose
        case .rail: return geometry.railPose
        case .card, .full:
            return geometry.cardPose(cardSize, ring: rings.firstIndex { $0.agentID == anchor })
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize != geometry.size else { return }
        geometry.size = newSize
        if card != nil { cardSize = geometry.fitted(cardSize) }
        inside.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [body, outline] { layer.frame = bounds }
        CATransaction.commit()
        motion.jump(to: pose(for: stage, cardSize: cardSize))
        paintDots()
        settle()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        nubLayer.show(nub, scale: scale)
        showMarks()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { settle() } else { keepTime() }
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    // MARK: - Motion

    /// Something still moves, or still has to fade.
    var moving: Bool {
        motion.moving || next != nil || leaving || (card != nil && textAlpha < 1)
    }

    private func frameTick(_ dt: CFTimeInterval) {
        advance(by: CGFloat(dt))
        keepTime()
    }

    private func keepTime() {
        if moving, window != nil { ticker.start(in: self) } else { ticker.stop() }
    }

    /// The same stage at a new size: another agent, another dot, a count.
    private func reaim() {
        let pose = pose(for: stage, cardSize: next?.size ?? cardSize)
        guard pose != motion.target else { return }
        if next != nil { next?.pose = pose; return }
        // The dots only ever change in place. They are there to be glanced at, and
        // a shape that moves by itself is a shape asking to be looked at.
        if stage == .dot || window == nil || reduceMotion() {
            motion.jump(to: pose)
        } else {
            motion.aim(at: pose, gait: .sliding)
        }
        apply()
        keepTime()
    }

    /// One frame. Internal so the render harness and the tests can step time.
    func advance(by dt: CGFloat) {
        if let coming = next {
            textAlpha = max(0, textAlpha - dt / Self.textOut)
            // The last of the words go while the shape is already on its way.
            if textAlpha < 0.45, motion.target != coming.pose {
                motion.aim(at: coming.pose, gait: coming.gait)
            }
            if textAlpha == 0 {
                next = nil
                host(coming.card, size: coming.size)
            }
        } else if leaving {
            textAlpha = max(0, textAlpha - dt / Self.textOut)
            if textAlpha == 0 { leaving = false; host(nil, size: .zero) }
        }
        motion.step(dt)
        if card != nil, next == nil, !leaving, textAlpha > 0 || arrived {
            textAlpha = min(1, textAlpha + dt / Self.textIn)
        }
        apply()
    }

    /// Close enough for the card's words to be read where they will stay.
    private var arrived: Bool {
        let now = motion.pose, then = motion.target
        return abs(now.cardTop - then.cardTop) < 8 && now.reach > now.width + (then.reach - then.width) * 0.8
    }

    private func settle() {
        if let coming = next { next = nil; host(coming.card, size: coming.size); motion.aim(at: coming.pose, gait: .sliding) }
        if leaving { leaving = false; host(nil, size: .zero) }
        motion.jump(to: motion.target)
        textAlpha = card == nil ? 0 : 1
        apply()
        ticker.stop()
    }

    /// Reduce Motion: the new picture fades in over the old one, in place.
    private func fade() {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.15
        layer?.add(fade, forKey: "stage")
    }

    private func host(_ view: NSView?, size: CGSize) {
        cardSize = size
        guard view !== card else { return }
        card?.alphaValue = 1
        card?.removeFromSuperview()
        card = view
        guard let view else { return }
        view.translatesAutoresizingMaskIntoConstraints = true
        inside.addSubview(view)
    }

    // MARK: - Drawing

    private func paintDots() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // The character stands in for the grey dot of nobody running.
        let colours = dotColours.isEmpty
            ? (characterImage == nil ? [NSColor.white.withAlphaComponent(0.45)] : [])
            : dotColours
        characterLayer.isHidden = !dotColours.isEmpty || characterImage == nil
        let size = EdgeLayout.dotSize
        dotsLayer.sublayers = colours.enumerated().map { i, colour in
            let dot = CAShapeLayer()
            dot.path = CGPath(ellipseIn: CGRect(x: -size / 2, y: geometry.dotCentre(i) - geometry.middle - size / 2,
                                                width: size, height: size), transform: nil)
            dot.fillColor = EdgeMark.ink(colour)
            return dot
        }
    }

    private func showMarks() {
        for button in buttons { button.show(mark: marks[button.ring.agentID], scale: scale) }
    }

    /// Puts everything where the pose says, with nothing left to Core Animation.
    private func apply() {
        let pose = motion.pose
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let path = pose.path(in: bounds.size, side: side)
        body.path = path
        body.shadowPath = path
        // The dots are small enough for a full-sized shadow to read as a smudge.
        body.shadowRadius = 3 + 5 * pose.swell
        body.shadowOffset = CGSize(width: 0, height: -1 - 3 * pose.swell)
        outline.path = path

        let x = side == .left ? pose.width / 2 : bounds.width - pose.width / 2
        let mid = (pose.top + pose.bottom) / 2
        // The dots are gone before the mascot comes, and the mascot before the rings.
        dotsLayer.position = CGPoint(x: x, y: mid)
        dotsLayer.opacity = Float(1 - EdgePose.part(pose.swell, from: 0, to: 0.35))
        characterLayer.position = CGPoint(x: x, y: mid)
        characterLayer.opacity = dotsLayer.opacity
        nubLayer.position = CGPoint(x: x, y: mid)
        nubLayer.opacity = !mascotShows ? 0 : Float(EdgePose.part(pose.swell, from: 0.45, to: 0.9)
                                 * (1 - EdgePose.part(pose.unfold, from: 0, to: 0.3)))

        placeRings(pose, x: x)
        let menu = EdgePose.part(pose.unfold, from: 0.6, to: 1)
        let half = EdgeLayout.menuSize / 2
        let menuX = side == .left ? EdgeLayout.railWidth / 2 : bounds.width - EdgeLayout.railWidth / 2
        menuButton.setFrameOrigin(NSPoint(x: menuX - half,
                                          y: pose.bottom - EdgeLayout.menuGap - EdgeLayout.menuSize))
        menuButton.alphaValue = menu
        menuButton.isHidden = menu <= 0.01

        if let card {
            card.frame = NSRect(x: side == .left ? EdgeLayout.railWidth
                                    : bounds.width - EdgeLayout.railWidth - cardSize.width,
                                y: pose.cardTop - cardSize.height,
                                width: cardSize.width, height: cardSize.height)
            card.alphaValue = textAlpha
        }
    }

    private func placeRings(_ pose: EdgePose, x: CGFloat) {
        let rest = geometry.rail
        let grown = min(1, (pose.top - pose.bottom) / (rest.top - rest.bottom))
        let restMiddle = (rest.top + rest.bottom) / 2
        // Closing from a stretched rail, the rings head for the shape's own middle.
        let middle = restMiddle + ((pose.top + pose.bottom) / 2 - restMiddle) * (1 - pose.unfold)
        let last = CGFloat(max(1, buttons.count - 1))
        let cell = EdgeLayout.cell * geometry.ringScale
        for (i, button) in buttons.enumerated() {
            // From the middle outwards, each a little after the one before it.
            let order = abs(CGFloat(i) * 2 - CGFloat(buttons.count - 1)) / last
            let start = 0.15 + 0.2 * order
            let y = middle + (geometry.ringHeight(i) - restMiddle) * grown
            button.frame = NSRect(x: x - EdgeLayout.railWidth / 2, y: y - cell * EdgeLayout.underRing,
                                  width: EdgeLayout.railWidth, height: cell)
            button.place(centre: CGPoint(x: EdgeLayout.railWidth / 2, y: y - button.frame.minY),
                         size: grown * geometry.ringScale,
                         alpha: EdgePose.part(pose.unfold, from: start, to: start + 0.4))
        }
    }

    // MARK: - Clicks

    @objc private func ringClicked(_ sender: EdgeRingButton) { onRingClick?(sender.ring.agentID) }
    @objc private func menuClicked(_ sender: NSButton) { onMenu?(sender) }
}
