import AppKit

/// **Rewind…** on a row's right-click menu: opens the Rewind page of Your Day's
/// window for that session's project. Like Replay, only ever from a click — no link
/// opens it and nothing restores from the menu itself (CLAUDE.md rule 2).
final class RewindMenu: NSObject {
    static let shared = RewindMenu()

    /// Local sessions with a working directory. Whether the project is a git work
    /// tree with points is the page's to say: it can tell the person why not.
    static func canRewind(_ s: Session) -> Bool {
        s.entrypoint != "cloud" && !s.cwd.isEmpty && !s.id.isEmpty
    }

    func item(for s: Session) -> NSMenuItem? {
        guard Self.canRewind(s) else { return nil }
        let item = NSMenuItem(title: "Rewind…", action: #selector(rewind(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = s
        item.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        item.toolTip = "Put this project back as it was at an earlier point, shell commands included."
        return item
    }

    func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard let item = item(for: s) else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        out.addItem(item)
        return out
    }

    @objc private func rewind(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? Session else { return }
        WrapWindow.shared.showRewind(session: s)
    }
}
