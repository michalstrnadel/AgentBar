import Cocoa

/// **Effort**, **Model** and **Compact Conversation** in a row's right-click menu, only what
/// this session offers (`AgentControls`). What is ticked is what the session says, not what
/// was clicked last.
final class ControlMenu: NSObject {
    static let shared = ControlMenu()

    private struct Pick { var session: String; var what: LinkControl }

    func items(for s: Session, _ c: LinkControls) -> [NSMenuItem] {
        func sub(_ title: String, _ icon: String, _ kind: LinkControl.Kind, _ rows: [(String, LinkControl, Bool)], hint: String) -> NSMenuItem? {
            guard !rows.isEmpty else { return nil }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            let menu = NSMenu()
            for (name, what, on) in rows {
                let waits = c.waiting(kind) == what
                let row = click(name + (waits ? ", after this turn" : ""), waits ? .cancel(kind) : what, s)
                row.state = waits ? .mixed : on ? .on : .off
                menu.addItem(row)
            }
            menu.addItem(.separator())
            let line = NSMenuItem(title: hint, action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
            item.submenu = menu
            return item
        }
        var out: [NSMenuItem] = []
        // One level is no choice.
        if c.efforts.count > 1, let i = sub("Effort", "slider.horizontal.3", .effort,
                                            c.efforts.map { (LinkControls.name(effort: $0), .effort($0), $0 == c.effort) },
                                            hint: "In this session only") { out.append(i) }
        if c.models.count > 1, let i = sub("Model", "cpu", .model, c.models.map { ($0.name, .model($0.id), $0.id == c.model) },
                                           hint: "Reads the whole conversation again") { out.append(i) }
        if c.compacts, !c.compacting {
            let waits = c.waiting(.compact) != nil
            let i = click(waits ? "Don’t Compact After This Turn" : "Compact Conversation", waits ? .cancel(.compact) : .compact, s)
            i.image = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil)
            out.append(i)
        }
        return out
    }

    private func click(_ title: String, _ what: LinkControl, _ s: Session) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = Pick(session: s.id, what: what)
        return i
    }

    func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        if PhoneHub.Prefs.prompts { CodexControls.shared.glance(s) }
        guard let c = AgentControls.controls(for: s) else { return menu }
        let new = items(for: s, c)
        guard !new.isEmpty else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        new.forEach(out.addItem)
        return out
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? Pick else { return }
        AgentActions.control(p.what, session: p.session)
    }
}
