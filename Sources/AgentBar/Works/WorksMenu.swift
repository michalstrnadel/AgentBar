import AppKit

/// **Files and Artifacts** on a session's row: what it published on claude.ai and the
/// documents it wrote, each opened by a click, an artifact in the browser and a document in
/// its own app. With Option held, a document is shown in the Finder. Nothing else opens one.
final class WorksMenu: NSObject {
    static let shared = WorksMenu()
    /// Of each, in the menu.
    static let most = 10

    /// Nil when there is nothing. `whenUnknown`: also before anybody has looked, for a menu
    /// that can fill itself in while it is open.
    static func item(for s: Session, works: Works = .shared, whenUnknown: Bool = false) -> NSMenuItem? {
        guard Works.reads(s) else { return nil }
        let known = works.known(s.id)
        guard known?.isEmpty == false || known == nil && whenUnknown else {
            works.refresh(s, atMostEvery: 20)
            return nil
        }
        let item = NSMenuItem(title: "Files and Artifacts", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        let menu = NSMenu()
        item.submenu = menu
        if let known { fill(menu, known) } else { menu.addItem(line("Looking…")) }
        works.refresh(s, atMostEvery: 5) { [weak menu] l in
            if let menu, l != known { fill(menu, l) }
        }
        return item
    }

    static func adding(to menu: NSMenu?, for s: Session, works: Works = .shared) -> NSMenu? {
        guard let item = item(for: s, works: works, whenUnknown: true) else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        out.addItem(item)
        return out
    }

    private static func line(_ words: String) -> NSMenuItem {
        let i = NSMenuItem(title: words, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    static func fill(_ menu: NSMenu, _ l: LinkWorks) {
        menu.removeAllItems()
        if l.isEmpty { menu.addItem(line("Nothing yet")); return }
        for a in l.artifacts.prefix(most) {
            let i = NSMenuItem(title: short(a.title), action: #selector(openArtifact(_:)), keyEquivalent: "")
            i.target = shared
            i.representedObject = a.url as NSString
            i.image = NSImage(systemSymbolName: "sparkles.rectangle.stack", accessibilityDescription: "Artifact")
            i.toolTip = "\(a.title)\nAn artifact on claude.ai. Opens in your browser."
            menu.addItem(i)
        }
        if !l.artifacts.isEmpty, !l.files.isEmpty { menu.addItem(.separator()) }
        for f in l.files.prefix(most) {
            guard f.gone != true else { menu.addItem(line("\(short(f.name)) (no longer there)")); continue }
            let i = NSMenuItem(title: short(f.name), action: #selector(openFile(_:)), keyEquivalent: "")
            let show = NSMenuItem(title: "Show \(short(f.name)) in Finder", action: #selector(reveal(_:)), keyEquivalent: "")
            i.keyEquivalentModifierMask = []
            show.keyEquivalentModifierMask = .option
            show.isAlternate = true
            let size = Int64(f.bytes).formatted(.byteCount(style: .file))
            for x in [i, show] {
                x.target = shared
                x.representedObject = f.id as NSString
                x.image = NSImage(systemSymbolName: symbol(f.known), accessibilityDescription: nil)
                x.toolTip = "\(f.name)\nIn \(f.folder), \(size). Hold Option to show it in the Finder."
                menu.addItem(x)
            }
        }
        let more = max(0, l.artifacts.count - most) + max(0, l.files.count - most)
        if more > 0 { menu.addItem(line("\(more) older")) }
    }

    static func symbol(_ k: LinkWorks.Kind?) -> String {
        switch k {
        case .pdf: "doc.richtext"
        case .sheet, .table: "tablecells"
        case .slides: "rectangle.on.rectangle"
        case .page: "globe"
        case .picture: "photo"
        default: "doc.text"
        }
    }

    private static func short(_ s: String) -> String { s.count > 60 ? s.prefix(38) + "…" + s.suffix(20) : s }

    // MARK: - A click

    /// Replaced in tests.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    static var show: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    @objc private func openArtifact(_ sender: NSMenuItem) {
        guard let u = (sender.representedObject as? String).flatMap(LinkWorks.artifact) else { NSSound.beep(); return }
        Self.open(u)
    }
    @objc private func openFile(_ sender: NSMenuItem) { file(sender).map(Self.open) ?? NSSound.beep() }
    @objc private func reveal(_ sender: NSMenuItem) { file(sender).map(Self.show) ?? NSSound.beep() }

    /// Still the ordinary document it was when it was listed, and not a link put in its place.
    private func file(_ sender: NSMenuItem) -> URL? {
        guard let p = (sender.representedObject as? String).flatMap(Works.shared.place) else { return nil }
        var s = stat()
        guard WorkRules.real(p.path) == p.path, lstat(p.path, &s) == 0, WorkFile.isPlain(s) else { return nil }
        return URL(fileURLWithPath: p.path)
    }
}
