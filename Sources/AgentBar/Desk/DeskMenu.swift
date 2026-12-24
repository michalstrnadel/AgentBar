import Cocoa

/// A row whose session runs at a desk says so in its menu, and can be ended there. One
/// level down, because ending closes the agent whatever it is doing.
final class DeskMenu: NSObject {
    static let shared = DeskMenu()

    func item(for s: Session, desks: Desks = .shared) -> NSMenuItem? {
        guard let d = desks.desk(of: s) else { return nil }
        let menu = NSMenu()
        for (title, action, symbol) in [("Show in Terminal", #selector(showClicked(_:)), "terminal"),
                                        ("End This Session", #selector(endClicked(_:)), "xmark.circle")] {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = d
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(i)
        }
        let item = NSMenuItem(title: "Runs in the Background", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: nil)
        item.toolTip = "Started from your iPhone, with no window. Click the row to open it in your terminal. "
            + "It keeps running when you close that window or quit AgentBar."
        item.submenu = menu
        return item
    }

    /// `menu` with the item appended, after a separator when it already has items.
    func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard let item = item(for: s) else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        out.addItem(item)
        return out
    }

    @objc private func showClicked(_ sender: NSMenuItem) {
        if let d = sender.representedObject as? Desks.Desk { Desks.shared.show(d) }
    }
    @objc private func endClicked(_ sender: NSMenuItem) {
        if let d = sender.representedObject as? Desks.Desk { Desks.shared.end(d) }
    }
}
