import AppKit

/// Sharing on the Mac: **Share localhost:5173…** on the row of the session that serves it,
/// there only while the switch in Settings is on, and asked about before anything opens.
/// What is shared shows in both menus with its Stop (`AppMenuModel.shareSection`).
final class PageShareMenu: NSObject {
    static let shared = PageShareMenu()
    private static let spans = [15, 30, 60, 120, 240]

    /// One item for each port, or for a page already shared its link and its end.
    static func items(for s: Session, ports: [Int], share: PageShare = .shared) -> [NSMenuItem] {
        guard s.entrypoint != "cloud" else { return [] }
        return ports.flatMap { port -> [NSMenuItem] in
            if let now = share.shares.first(where: { $0.port == port }) {
                let stop = item("Stop Sharing localhost:\(port)", #selector(PageShareMenu.stop(_:)), port, "stop.circle")
                guard !now.url.isEmpty else { return [stop] }
                return [item("Copy Link to localhost:\(port)", #selector(PageShareMenu.copyLink(_:)), port, "link"), stop]
            }
            guard share.isAllowed() else { return [] }
            let i = item("Share localhost:\(port)…", #selector(PageShareMenu.ask(_:)), port, "person.2")
            i.toolTip = "Opens a public link to this page for a while. Asks first."
            return [i]
        }
    }

    private static func item(_ title: String, _ action: Selector, _ port: Int, _ symbol: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = shared
        i.representedObject = NSNumber(value: port)
        i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return i
    }

    static func adding(to menu: NSMenu?, for s: Session, ports: [Int]) -> NSMenu? {
        let list = items(for: s, ports: ports)
        guard !list.isEmpty else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        list.forEach(out.addItem)
        return out
    }

    @objc private func stop(_ sender: NSMenuItem) {
        if let port = (sender.representedObject as? NSNumber)?.intValue { PageShare.shared.unshare(port: port) }
    }

    @objc private func copyLink(_ sender: NSMenuItem) {
        guard let port = (sender.representedObject as? NSNumber)?.intValue,
              let url = PageShare.shared.shares.first(where: { $0.port == port })?.url, !url.isEmpty else { NSSound.beep(); return }
        Self.copy(url)
    }

    private static func copy(_ url: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    /// `mailBlock`: why nobody can be named, when that is so.
    static func warning(_ mailBlock: String? = nil) -> String {
        "Anyone with the link can open it" + (mailBlock == nil ? ", unless you name who may" : "") + ". They reach the dev server itself, "
            + "which can include your source code. Cloudflare carries the traffic and can read it. "
            + "It ends by itself, and when the server stops, the Mac sleeps or AgentBar quits."
            + (mailBlock.map { "\n\n" + $0 } ?? "")
    }

    @objc private func ask(_ sender: NSMenuItem) {
        guard let port = (sender.representedObject as? NSNumber)?.intValue else { return }
        // How old the tool is decides what can be asked. From the run loop, like every alert here.
        PageShare.shared.lookAtTool { RunLoop.main.perform { Self.offer(port) } }
    }

    private static func offer(_ port: Int) {
        NSApp.activate(ignoringOtherApps: true)
        if let why = PageShare.shared.shareBlock { Self.tell("This page cannot be shared", why); return }
        let a = NSAlert()
        a.messageText = "Share localhost:\(port)?"
        let onlyAnyone = PageShare.shared.mailBlock
        a.informativeText = Self.warning(onlyAnyone)
        let span = NSPopUpButton(frame: NSRect(x: 0, y: onlyAnyone == nil ? 32 : 0, width: 300, height: 25), pullsDown: false)
        span.addItems(withTitles: Self.spans.map { "For " + PageShare.span($0) })
        span.selectItem(at: 1)
        span.setAccessibilityLabel("How long")
        let mails = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        mails.placeholderString = "Only for these e-mail addresses (optional)"
        mails.setAccessibilityLabel("Only for these e-mail addresses, separated by commas")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: onlyAnyone == nil ? 58 : 26))
        box.addSubview(span)
        if onlyAnyone == nil { box.addSubview(mails) }
        a.accessoryView = box
        // Return cancels: a public link is not opened by a key pressed too soon.
        a.addButton(withTitle: "Share and Copy Link").keyEquivalent = ""
        a.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let who = mails.stringValue.components(separatedBy: CharacterSet(charactersIn: ",; \n\t")).filter { !$0.isEmpty }
        PageShare.shared.share(port: port, minutes: Self.spans[max(0, span.indexOfSelectedItem)], mails: who, via: "app") { ok, text in
            guard ok else { if !text.hasPrefix("Stopped") { Self.tell("The page is not shared", text) }; return }
            if let url = PageShare.shared.shares.first(where: { $0.port == port })?.url { Self.copy(url) }
        }
    }

    private static func tell(_ title: String, _ text: String) {
        // From the run loop, not from inside a main-queue block, which an alert would hold up.
        RunLoop.main.perform {
            let a = NSAlert()
            a.messageText = title
            a.informativeText = text
            a.runModal()
        }
    }
}

extension AppMenuModel {
    /// What is shared right now, above everything else about the app on both surfaces, for
    /// as long as it is: a click stops it.
    static func shareSection(_ shares: [LinkShare], clock: (Date) -> String = { KeepAwakePolicy.clock($0) }) -> [AppMenuEntry] {
        guard !shares.isEmpty else { return [] }
        return shares.map { s in
            AppMenuEntry(id: "share.\(s.port)", title: "Stop Sharing localhost:\(s.port)",
                         symbol: "person.2.fill", action: .unshare(s.port),
                         toolTip: s.url.isEmpty ? "A public link is being opened. Click to stop." : "Others can open it at \(s.url)",
                         badge: s.url.isEmpty ? nil : "until \(clock(Date(timeIntervalSince1970: s.until)))")
        } + [.separator("sep.share")]
    }
}
