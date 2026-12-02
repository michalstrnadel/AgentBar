import Cocoa

/// What a menu note carries to its action: which session to bring forward.
final class CollisionTarget: NSObject {
    let sessionID: String
    init(sessionID: String) { self.sessionID = sessionID }
}

extension MenuBuilder {
    /// The note under a colliding row in the menu (`Collisions`): the same words as
    /// the island's, the marker in the mark column. Its action brings the other
    /// session forward and does nothing else. Menu surface only.
    static func collisionItem(for s: Session, controller: StatusItemController?) -> NSMenuItem? {
        guard let m = s.collision else { return nil }
        let item = NSMenuItem(title: "", action: #selector(StatusItemController.collisionNoteClicked(_:)),
                              keyEquivalent: "")
        item.target = controller
        item.representedObject = CollisionTarget(sessionID: m.target)
        item.image = CollisionMarker.menuImage(m.kind, width: menuMark(for: s.agent).size.width)
        item.attributedTitle = NSAttributedString(string: m.note, attributes: [
            .font: NSFont.menuFont(ofSize: 11),
            .foregroundColor: m.kind == .file ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor,
        ])
        item.toolTip = m.tooltip(now: Date().timeIntervalSince1970)
        item.setAccessibilityLabel(m.spoken)
        return item
    }
}
