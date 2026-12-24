import Cocoa

/// The open one-use computers in both menus: what each is, what it is doing, and Close.
/// Nothing here opens a window or a computer.
final class ComputerMenu: NSObject {
    static let shared = ComputerMenu()

    func items(_ links: [LinkComputer] = Computers.shared.links) -> [NSMenuItem] {
        links.map { c in
            let item = NSMenuItem(title: Self.title(c), action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil)
            item.identifier = NSUserInterfaceItemIdentifier("computer:" + c.id)
            let sub = NSMenu()
            for line in Self.lines(c) {
                let l = NSMenuItem(title: line, action: nil, keyEquivalent: "")
                l.isEnabled = false
                sub.addItem(l)
            }
            sub.addItem(.separator())
            let close = NSMenuItem(title: c.state == .failed ? "Dismiss" : "Close", action: #selector(close(_:)), keyEquivalent: "")
            close.target = self
            close.representedObject = c.id
            close.isEnabled = c.state != .closing
            close.toolTip = c.state == .failed ? nil : "Ends it now. Everything inside is gone"
            sub.autoenablesItems = false
            sub.addItem(close)
            item.submenu = sub
            return item
        }
    }

    /// Keeps the rows of an open menu true. False when one is missing: that is growth.
    func refresh(_ menu: NSMenu, delegate: NSMenuDelegate?, _ links: [LinkComputer] = Computers.shared.links) -> Bool {
        let shown = menu.items.filter { $0.identifier?.rawValue.hasPrefix("computer:") == true }
        let fresh = items(links)
        guard Set(fresh.compactMap(\.identifier)).isSubset(of: Set(shown.compactMap(\.identifier))) else { return false }
        for row in shown {
            guard let new = fresh.first(where: { $0.identifier == row.identifier }) else {
                row.submenu = nil
                row.isEnabled = false
                continue
            }
            row.title = new.title
            let sub = new.submenu
            new.submenu = nil
            sub?.delegate = delegate
            row.submenu = sub
        }
        return true
    }

    static func title(_ c: LinkComputer) -> String {
        let what = "One-Use Computer" + (c.project.map { " · " + PhoneSnapshot.cut($0, 30) } ?? "")
        switch c.state {
        case .preparing: return what + ", starting"
        case .closing: return what + ", closing"
        case .failed: return what + ", did not start"
        case .ready: return what
        }
    }

    static func lines(_ c: LinkComputer) -> [String] {
        var l: [String] = []
        if let a = c.agent { l.append("Opened by " + (Agent.all.first { $0.id == a }?.name ?? a)) }
        if c.yours == true { l.append("You have it on the iPhone") } else if c.state == .ready, let d = c.doing { l.append("The agent is " + d.lowercased()) }
        if !c.title.isEmpty { l.append(PhoneSnapshot.cut(c.title, 50)) }
        if !c.note.isEmpty { l.append(PhoneSnapshot.cut(c.note, 80)) }
        if c.state == .ready, c.note.isEmpty {
            let f = DateFormatter()
            f.timeStyle = .short
            l.append("Closes at \(f.string(from: Date(timeIntervalSince1970: c.endsAt))) if nobody uses it")
        }
        return l
    }

    /// What the menus are drawn from, for the one that is open.
    static var signature: String { Computers.shared.links.map { "\($0.id)\($0.state.rawValue)\($0.note)\($0.title)\(Int($0.endsAt))" }.joined() }

    @objc private func close(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Computers.shared.close(id, "it was closed on the Mac")
    }
}
