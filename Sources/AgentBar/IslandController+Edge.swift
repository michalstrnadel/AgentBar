import Cocoa

/// The island on a side edge (`IslandPlacement`): the same controller, stores and
/// cards as under the notch, drawn by `EdgeRailView` instead of a resizing panel.
///
/// The window is one fixed, see-through size and the shape moves inside it. Which
/// shape is `EdgePlan`'s to say; this file gathers what that is decided from, hands
/// over the views, and reads the pointer. A card with a request on it is the very
/// card the panel under the notch would show (`approvalCards`), answered the same way.
extension IslandController {
    /// What the edge remembers between passes. Nil under the notch.
    final class Edge {
        let view: EdgeRailView
        let side: IslandPlacement
        var mascots: EdgeMascots!
        /// The ring whose card is out. Kept while the pointer is on that card.
        var pointed: String?
        /// Where the pointer was when the rail opened. The rail opens around it, so
        /// the ring that lands under it was not pointed at until it moves.
        var opened: NSPoint?
        var pinned: String?
        var full = false
        /// One host per agent: two requests never share a view, so a click meant for
        /// the card that is leaving cannot land on the one arriving.
        var hosts: [String: IslandContentView] = [:]
        var usage: [String: (signature: String, view: EdgeUsageCard)] = [:]
        var monitors: [Any] = []
        var nubAgent = ""
        /// Where the pointer last was while off the island. A shape that grows under a
        /// still pointer has not been arrived at.
        var awayAt: NSPoint?
        /// A ring the pointer is over while another's card is out, and since when.
        var candidate: (id: String, since: Date)?
        /// A file is being dragged in: it opens onto the rows, which take it.
        var carrying = false
        /// The last frame of every mark, so a change of who is in the nub has one to show.
        var marks: [String: NSImage] = [:]
        /// The answer being echoed, drawn once.
        var flashMark: (text: String, image: NSImage?)?
        /// The drag pasteboard as it was before the mouse button went down.
        var dragCount = 0

        init(side: IslandPlacement) { self.side = side; view = EdgeRailView(side: side) }
    }

    var atEdge: Bool { edge != nil }

    // MARK: - Setting up

    func setUpEdge(_ side: IslandPlacement) {
        let e = Edge(side: side)
        e.mascots = EdgeMascots { [weak self, weak e] id, image in
            guard let self, let e else { return }
            e.marks[id] = image
            e.view.setMark(image, for: id)
            if id == e.nubAgent { self.showNub() }
        }
        e.view.onRingClick = { [weak self] id in
            guard let self, let e = self.edge else { return }
            // A note is being typed on the card: it stays until that is done.
            guard self.composing == nil else { return }
            e.pointed = id
            e.full = true
            self.wantsExpanded = true
            self.rebuild(animated: true)
        }
        e.view.onMenu = { [weak self] button in self?.showMenu(button) }
        // Cut for the notch, these would show as notches of their own inside a card.
        content.earWidth = 0
        content.flushTop = false
        content.removeFromSuperview()
        panel.contentView = e.view
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        edge = e
        placeEdgePanel()
    }

    func tearDownEdge() {
        guard let e = edge else { return }
        for m in e.monitors { NSEvent.removeMonitor(m) }
        e.mascots.stop()
        edge = nil
        for host in e.hosts.values { host.setRows([]) }
        content.removeFromSuperview()
        content.alphaValue = 1
        content.earWidth = IslandShape.earWidth
        panel.contentView = content
        content.autoresizingMask = [.width, .height]
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = false
    }

    /// Against the side of the usable screen, so a Dock standing there keeps its
    /// place and the island stands beside it.
    static func edgeFrame(side: IslandPlacement, area: NSRect, size: NSSize) -> NSRect {
        NSRect(x: side == .left ? area.minX : area.maxX - size.width, y: area.minY,
               width: size.width, height: size.height)
    }

    /// True when the panel had to move: another display, another Dock.
    @discardableResult
    private func placeEdgePanel() -> Bool {
        guard let e = edge, let screen = IslandGeometry.screen else { return false }
        let frame = Self.edgeFrame(side: e.side, area: screen.visibleFrame,
                                   size: EdgeRailView.windowSize(for: screen))
        guard panel.frame != frame else { return false }
        panel.setFrame(frame, display: false)
        return true
    }

    // MARK: - Layout

    func layoutEdge(animated: Bool) {
        guard let e = edge else { return }
        let moved = placeEdgePanel()
        let waiting = sessions.contains { $0.state.waitsOnHuman }

        // The queue, a game and the office need the room, and keep it until the
        // island closes: a panel that shrank as they ended would do it under the hand.
        if breakShown || queueKeys != nil || UserDefaults.standard.bool(forKey: "islandExpandDebug") {
            e.full = true
        } else if !wantsExpanded, composing == nil {
            e.full = false
            e.pointed = nil
            e.opened = nil
            e.candidate = nil
        }

        let readings = UsageCenter.shared.readings
        let active = Set(sessions.compactMap { UsageCenter.provider(forAgent: $0.agentID) })
        let relevant = UsageCenter.relevant(readings, active: active,
                                            lastUsed: active.isEmpty ? lastUsedProvider() : nil)
        let agents = EdgePlan.agents(sessions: sessions, relevant: relevant)
        if let p = e.pinned, !agents.contains(p) { e.pinned = nil }
        if let p = e.pointed, !agents.contains(p) { e.pointed = nil }

        let stage = EdgePlan.stage(.init(open: mode == .expanded && (wantsExpanded || composing != nil),
                                         full: e.full, near: peeking, waiting: waiting,
                                         flashing: flash != nil, pointed: e.pointed, pinned: e.pinned))
        let count = visibleSessions.count
        e.view.setDots(EdgePlan.dots(sessions))
        e.view.setRings(EdgePlan.rings(agents, sessions: sessions, readings: readings))
        e.nubAgent = visibleSessions.first?.agentID ?? agents[0]
        animateMarks(agents, stage: stage)
        showNub()

        var card: NSView?
        var size = NSSize.zero
        switch stage {
        case .dot, .nub, .rail: break
        case .card(let id): (card, size) = edgeCard(for: id)
        case .full:
            fill(content, rows: breakShown ? breakGame.map { [$0] } ?? [] : rows(),
                 footer: breakShown ? nil : footer(), fresh: e.view.stage != .full, animated: animated)
            card = content
            size = NSSize(width: Self.expandedWidth, height: content.contentHeight)
        }
        lastLaidMode = mode

        let appearing = !panel.isVisible || hiding
        if appearing {
            visibilityTurn += 1
            hiding = false
            if !panel.isVisible { panel.alphaValue = animated ? 0 : 1 }
        }
        e.view.setStage(stage, card: card, cardSize: size, animated: animated && !appearing && !moved)
        e.view.setAccessibilityLabel("AgentBar, \(count) session\(count == 1 ? "" : "s")")
        panel.orderFront(nil)
        if appearing, animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 1
            }
        } else if !hiding {
            panel.alphaValue = 1
        }
        watchPointer(stage != .dot && stage != .nub)
        character?.surfacesChanged()
    }

    /// The nub's mascot, or the answer just given in its place for a beat.
    private func showNub() {
        guard let e = edge else { return }
        if let flash {
            if e.flashMark?.text != flash.text {
                e.flashMark = (flash.text, Self.flashMark(flash.text, tint: flash.tint))
            }
            e.view.setNub(mark: e.flashMark?.image, count: 0, waiting: false)
            return
        }
        e.flashMark = nil
        e.view.setNub(mark: e.marks[e.nubAgent], count: visibleSessions.count,
                      waiting: sessions.contains { $0.state.waitsOnHuman })
    }

    /// "✓ Allowed" has no room in a nub; its sign does. Made once per answer, not per
    /// frame, because the nub tells a new picture by its identity.
    static func flashMark(_ text: String, tint: NSColor) -> NSImage? {
        let symbol: String
        switch text.first {
        case "✓": symbol = "checkmark"
        case "✕": symbol = "xmark"
        case "✎", "A": symbol = "pencil"
        default:  symbol = "tray"
        }
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)) else { return nil }
        return IconRenderer.tint(image, with: tint)
    }

    /// One agent is the shared driver's own case, sleep and all; only a rail of
    /// several needs drivers of its own.
    private func animateMarks(_ agents: [String], stage: EdgeRailView.Stage) {
        guard let e = edge else { return }
        let only = agents.count == 1 && (sessions.isEmpty ? agents[0] == "claude" : true)
        if only, let mark {
            e.mascots.stop()
            edgeMascotFrame(mark)
            return
        }
        switch stage {
        case .dot: e.mascots.stop()
        case .nub: e.mascots.show([e.nubAgent], sessions: sessions, systemColor: IconColor.system)
        default:   e.mascots.show(Set(agents), sessions: sessions, systemColor: IconColor.system)
        }
    }

    /// A frame from the shared driver (`MascotDriver`), used when it is one agent's.
    func edgeMascotFrame(_ image: NSImage) {
        guard let e = edge, e.mascots.playing.isEmpty, Set(sessions.map(\.agentID)).count <= 1,
              // With nobody running the shared driver draws Clawd, whoever's ring it is.
              !sessions.isEmpty || e.nubAgent == "claude" else { return }
        e.marks[e.nubAgent] = image
        e.view.setMark(image, for: e.nubAgent)
        showNub()
    }

    // MARK: - Cards

    private func edgeCard(for id: String) -> (NSView?, NSSize) {
        guard let e = edge else { return (nil, .zero) }
        let waiting = visibleSessions.filter { $0.agentID == id && $0.state.waitsOnHuman }
        // Only for a ring that was pointed at. A card that is out because it is pinned
        // stays what it was, beside an amber ring: turning into an approval, it would
        // grow over whatever the person is clicking on.
        if !waiting.isEmpty, e.pointed == id {
            // Another request is another card, with a fade between them that takes no
            // clicks (`EdgeRailView.setStage`).
            let asked = Set(waiting.map(\.id))
            let key = NSUserInterfaceItemIdentifier((["ask", id] + asked.sorted()
                + requests.filter { asked.contains($0.sessionId) }.map(\.identity)).joined(separator: "|"))
            let old = e.hosts[id].flatMap { $0.identifier == key || composing != nil ? $0 : nil }
            let host = old ?? IslandContentView()
            let fresh = old == nil
            if fresh { host.identifier = key }
            e.hosts[id] = host
            fill(host, rows: rows(for: waiting), footer: nil, fresh: fresh, animated: false)
            return (host, NSSize(width: Self.expandedWidth, height: host.contentHeight))
        }
        e.hosts[id] = nil
        let top = EdgePlan.top(of: id, in: sessions)
        let reading = EdgePlan.reading(for: id, in: UsageCenter.shared.readings)
        let line = EdgePlan.sentence(top)
        let pinned = e.pinned == id
        // Kept while it says the same: a card redrawn between the press and the
        // release would eat the click on its pin.
        let signature = [reading.map(UsageCenter.signature) ?? "", reading?.note ?? "", line,
                         top?.modelChip ?? "", "\(pinned)",
                         // A window that ran out reads differently with nothing else changed.
                         "\(reading?.windows.filter { $0.expired() }.count ?? 0)"].joined(separator: "\n")
        if let cached = e.usage[id], cached.signature == signature { return (cached.view, EdgeUsageCard.size) }
        let view = EdgeUsageCard(name: EdgePlan.name(of: id, in: sessions), model: top?.modelChip,
                                 reading: reading, stateLine: line, pinned: pinned) { [weak self] in
            guard let self, let e = self.edge else { return }
            e.pinned = pinned ? nil : id
            self.rebuild(animated: true)
        }
        view.identifier = NSUserInterfaceItemIdentifier("usage|" + id)
        e.usage[id] = (signature, view)
        return (view, EdgeUsageCard.size)
    }

    private func fill(_ host: IslandContentView, rows: [NSView], footer: NSView?, fresh: Bool, animated: Bool) {
        host.topInset = breakShown ? 10 : 12
        host.setFooter(footer)
        if breakShown, host.rows == rows { return }
        host.setRows(rows, resetScroll: fresh, animateMoves: animated && !fresh && !reduceMotion)
    }

    // MARK: - Pointer

    /// The edge's half of `checkPointer`. Nothing is on the island while it rests but
    /// the few points at the edge itself, and a pointer with a button down is working
    /// on something else, a scroll bar most likely: only a dragged file opens it then.
    func checkEdgePointer(_ mouse: NSPoint) {
        guard let e = edge else { return }
        let pressed = NSEvent.pressedMouseButtons != 0
        let drag = NSPasteboard(name: .drag)
        if !pressed { e.dragCount = drag.changeCount }
        let file = pressed && drag.changeCount != e.dragCount
            && drag.types?.contains(where: { $0 == .fileURL || $0 == .png || $0 == .tiff }) == true

        // Following the pointer to another display, or a Dock that moved.
        if mode == .collapsed, placeEdgePanel(), panel.isVisible, !hidden { layout(animated: false) }

        let inside = edgeContains(mouse)
        if !inside { lastAway = Date(); e.awayAt = mouse }
        e.carrying = file
        if inside != hovered {
            if inside, !wantsExpanded {
                guard !pressed || file else { return }
                if e.awayAt == mouse { return }
                if mode == .collapsed, Date().timeIntervalSince(lastAway) > 1.0 { return }
            }
            hover(inside)
        }
        guard !pressed || file else { return }
        takeEdgeClicks(mouse)
        if mode == .expanded { trackEdge(mouse, inside: inside) }
    }

    private func edgeContains(_ mouse: NSPoint) -> Bool {
        guard let e = edge else { return false }
        let shown = panel.isVisible && !hiding && !hidden
        var reach = panel.frame.insetBy(dx: -1, dy: 0)
        // Hidden, it answers at the edge of the glass, where the pointer ends up when
        // it is pushed there, even with a Dock standing between.
        if !shown, let glass = IslandGeometry.screen?.frame {
            let nub = e.view.restingNubRect
            let x0 = e.side == .left ? glass.minX - 1 : reach.maxX - 4
            let x1 = e.side == .left ? reach.minX + 4 : glass.maxX + 1
            reach = NSRect(x: x0, y: panel.frame.minY + nub.minY, width: x1 - x0, height: nub.height)
            return NSMouseInRect(mouse, reach, false)
        }
        guard NSMouseInRect(mouse, reach, false) else { return false }
        let p = panel.convertPoint(fromScreen: mouse)
        guard e.view.stage != .dot else {
            // At rest: the sliver of screen edge as tall as the nub, plus the dots.
            let nub = e.view.restingNubRect
            let strip = NSRect(x: e.side == .left ? -1 : nub.maxX - 3, y: nub.minY, width: 4, height: nub.height)
            return strip.contains(p) || e.view.restingDotRect.contains(p)
        }
        return e.view.contains(p) || (e.view.stage == .nub && e.view.restingNubRect.contains(p))
    }

    /// A window told to take clicks takes them on its empty parts as well, so it only
    /// takes them while the pointer is on the shape. Asked during a flash too, when
    /// the rest of the pointer's business waits.
    func takeEdgeClicks(_ mouse: NSPoint) {
        guard atEdge, mode == .expanded, !hidden else { return }
        let through = !edgeContains(mouse)
        if panel.ignoresMouseEvents != through { panel.ignoresMouseEvents = through }
    }

    /// While the rail is out: which ring is pointed at.
    private func trackEdge(_ mouse: NSPoint, inside: Bool) {
        guard let e = edge else { return }
        guard inside, wantsExpanded, !e.full, composing == nil else { e.candidate = nil; return }
        let p = panel.convertPoint(fromScreen: mouse)
        guard let id = e.view.ring(at: p), id != e.pointed else { e.candidate = nil; return }
        if let from = e.opened {
            guard hypot(mouse.x - from.x, mouse.y - from.y) > 6 else { return }
            e.opened = nil
        }
        // With a card out, the way to it leads across other rings. One only passed
        // over keeps the card, and one with a request on it is held on to longer:
        // it must not change under a hand on its way to a button.
        if let out = e.pointed ?? e.pinned, out != id {
            let asks = visibleSessions.contains { $0.agentID == out && $0.state.waitsOnHuman }
            let dwell = asks ? 0.3 : 0.08
            if e.candidate?.id != id {
                e.candidate = (id, Date())
                DispatchQueue.main.asyncAfter(deadline: .now() + dwell + 0.01) { [weak self] in
                    guard let self, self.atEdge, self.flash == nil else { return }
                    self.checkEdgePointer(NSEvent.mouseLocation)
                }
            }
            guard let since = e.candidate?.since, Date().timeIntervalSince(since) >= dwell else { return }
        }
        e.candidate = nil
        e.pointed = id
        rebuild(animated: true)
    }

    /// The dwell ran out and the rail is about to open. Whoever waits on the person
    /// has their card out at once: it is what the raised hand was for. Not in place of
    /// a pinned card, which the pointer may be on.
    func edgeWillOpen() {
        guard let e = edge else { return }
        if e.carrying { e.full = true; return }
        guard e.pinned == nil else { return }
        e.opened = NSEvent.mouseLocation
        e.pointed = visibleSessions.first { $0.state.waitsOnHuman }?.agentID
    }

    /// The poll is eight looks a second, which is plenty for opening and too few for
    /// a card that follows the pointer. Watched only while the rail is out.
    private func watchPointer(_ on: Bool) {
        guard let e = edge, on == e.monitors.isEmpty else { return }
        guard on else {
            for m in e.monitors { NSEvent.removeMonitor(m) }
            e.monitors = []
            return
        }
        let look = { [weak self] in
            guard let self else { return }
            guard self.flash == nil else { self.takeEdgeClicks(NSEvent.mouseLocation); return }
            self.checkEdgePointer(NSEvent.mouseLocation)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { _ in look() }) {
            e.monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { look(); return $0 }) {
            e.monitors.append(m)
        }
    }
}
