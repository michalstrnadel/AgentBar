import AppKit

/// **Open Last Picture** on a session's row: what the agent last put before the person
/// (`agentbar show`), opened in Preview. A click and nothing else opens it.
final class ShowMenu: NSObject {
    static let shared = ShowMenu()

    static func item(for s: Session, store: ShowStore = .shared) -> NSMenuItem? {
        guard let show = store.last(session: s.id) else { return nil }
        let item = NSMenuItem(title: "Open Last Picture", action: #selector(ShowMenu.open(_:)), keyEquivalent: "")
        item.target = shared
        item.representedObject = show.id as NSString
        item.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        item.toolTip = "“\(show.title)”" + (show.note.isEmpty ? "" : "\n\(show.note)") + "\nShown by \(s.agent.name). Opens in Preview."
        return item
    }

    static func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard let item = item(for: s) else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        out.addItem(item)
        return out
    }

    @objc private func open(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let file = ShowStore.shared.file(id),
              let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else { NSSound.beep(); return }
        NSWorkspace.shared.open([file], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
    }
}
