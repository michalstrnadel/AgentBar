import Cocoa

/// Opens a dev server's page. A target of its own, so the menu item needs nothing
/// from `StatusItemController`.
final class PortOpener: NSObject {
    static let shared = PortOpener()

    @objc func openPort(_ sender: NSMenuItem) {
        guard let port = sender.representedObject as? Int, let url = AgentPorts.url(port) else { return }
        NSWorkspace.shared.open(url)
    }
}

extension MenuBuilder {
    /// The line under a row whose session started a dev server: **Open
    /// localhost:5173**, and the other ports in a submenu when it started more.
    /// Menu surface only; the island shows the same as quiet text on the row.
    static func portItem(for s: Session, ports: [Int]) -> NSMenuItem? {
        guard let first = ports.first else { return nil }
        let item = NSMenuItem(title: "Open localhost:\(first)", action: #selector(PortOpener.openPort(_:)),
                              keyEquivalent: "")
        item.target = PortOpener.shared
        item.representedObject = first
        item.indentationLevel = 1
        item.identifier = NSUserInterfaceItemIdentifier(portTag(s.id, ports))
        item.toolTip = "A server \(s.project.isEmpty ? s.agent.name : s.project) started. Opens in your browser."
        if ports.count > 1 {
            // A submenu replaces the action on an NSMenuItem, so every port goes in it.
            item.title = "Open localhost:\(first) +\(ports.count - 1)"
            let sub = NSMenu()
            for port in ports {
                let p = NSMenuItem(title: "localhost:\(port)", action: #selector(PortOpener.openPort(_:)),
                                   keyEquivalent: "")
                p.target = PortOpener.shared
                p.representedObject = port
                sub.addItem(p)
            }
            item.submenu = sub
        }
        return item
    }

    /// What a port line stands for, so an open menu can tell a line it shows from
    /// one it lacks (`updateInPlace`).
    static func portTag(_ sessionID: String, _ ports: [Int]) -> String {
        "port:\(sessionID):" + ports.map(String.init).joined(separator: ",")
    }
}
