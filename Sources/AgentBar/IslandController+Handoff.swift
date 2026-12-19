import Cocoa

/// The hand-off walk (`HandoffWalk`): a click on Continue in ▸ an agent sends the
/// session's mascot across the open island with a folded note for the agent it is
/// handing over to. It plays only from that click (`Handoff.didContinue`), only on
/// an island that is open with the row on screen, and over the rows without taking
/// a single click from them. A closed, hidden or busy island plays nothing.
extension IslandController {
    func walkHandoff(from source: String, to targetAgent: String) {
        handoffWalk?.cancel()
        guard mode == .expanded, panel.isVisible, !hidden, !hiding, !breakShown,
              let host = panel.contentView,
              let session = visibleSessions.first(where: { $0.id == source }),
              let fromRow = Self.row(source, in: host),
              !fromRow.visibleRect.isEmpty else { return }
        let fromMark = fromRow.mascot
        let overlay = host.bounds
        // Everything below is in the overlay's coordinates: the host's, unflipped.
        let centre = { (v: NSView) in Self.unflip(host.convert(v.bounds, from: v), in: host) }
        let from = CGPoint(x: centre(fromMark).midX, y: centre(fromMark).midY)
        let to: CGPoint
        if let other = visibleSessions.first(where: { $0.agentID == targetAgent && $0.id != source }),
           let row = Self.row(other.id, in: host), !row.visibleRect.isEmpty {
            to = CGPoint(x: centre(row.mascot).midX, y: centre(row.mascot).midY)
        } else {
            // No row for it yet: just under the last row, where a new one arrives.
            let last = visibleSessions.prefix(Self.maxRows).reversed()
                .lazy.compactMap { Self.row($0.id, in: host) }.first { !$0.visibleRect.isEmpty } ?? fromRow
            to = CGPoint(x: from.x, y: max(8, centre(last).minY - 12))
        }
        let walk = HandoffWalk(from: from, to: to, reduceMotion: reduceMotion)
        let view = HandoffWalkView(frame: overlay, walk: walk,
                                   walker: Self.walker(for: session.agent, scale: panel.backingScaleFactor))
        view.autoresizingMask = [.width, .height]
        view.stillShowing = { [weak self] in
            guard let self else { return false }
            return self.mode == .expanded && self.panel.isVisible && !self.hiding && !self.breakShown
        }
        host.addSubview(view, positioned: .above, relativeTo: nil)
        handoffWalk = view
        handoffWalker = walk.reduceMotion ? nil : source
        if !walk.reduceMotion { fromMark.alphaValue = 0 }
        view.play { [weak self, weak view] in
            guard let self, self.handoffWalk === view else { return }
            self.handoffWalk = nil
            self.handoffWalker = nil
            if let host = self.panel.contentView { Self.row(source, in: host)?.mascot.alphaValue = 1 }
        }
    }

    /// A session's row anywhere in the panel: the island rebuilds its rows on every
    /// tick, so it is looked up by identity, never kept.
    static func row(_ session: String, in view: NSView) -> IslandRowView? {
        let id = IslandContentView.rowID(session)
        if let row = view as? IslandRowView, row.identifier == id { return row }
        for sub in view.subviews { if let r = row(session, in: sub) { return r } }
        return nil
    }

    /// The overlay is not flipped; the island's content is.
    private static func unflip(_ r: NSRect, in host: NSView) -> CGRect {
        host.isFlipped ? CGRect(x: r.minX, y: host.bounds.height - r.maxY, width: r.width, height: r.height) : r
    }

    /// Clawd walks on his own walk; any other mark walks as itself, a point of bob
    /// to each step, and is never mirrored — a logo read backwards is not a logo.
    static func walker(for agent: Agent, scale: CGFloat) -> HandoffWalkView.Walker {
        let sprite = IconRenderer.shared.sprite(for: agent)
        let images = (sprite.scenes[.walk]?.color).flatMap { $0.count > 1 ? $0 : nil } ?? [sprite.restingColor]
        let frames = images.compactMap { IslandMascotView.rasterised($0, scale: scale) }
        let size = images.reduce(CGSize.zero) {
            CGSize(width: max($0.width, $1.size.width), height: max($0.height, $1.size.height))
        }
        return .init(frames: frames, fps: sprite.fps, size: size)
    }
}
