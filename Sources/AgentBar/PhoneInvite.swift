import Cocoa

/// The iPhone in the island's footer: how somebody who has only the Mac learns that there
/// is an app for the iPhone, and one click to its Settings page. It is there until an
/// iPhone is paired or the person hides it, and switches nothing on.
enum PhoneInvite {
    static let hint = "Set up AgentBar on your iPhone"
    static let hiddenKey = "islandPhoneHidden"

    /// Both surfaces of the island draw their footers again.
    static var onChange: (() -> Void)?

    static var isShown: Bool {
        shows(paired: UserDefaults.standard.bool(forKey: PhonePairings.someKey),
              hidden: UserDefaults.standard.bool(forKey: hiddenKey))
    }

    static func shows(paired: Bool, hidden: Bool) -> Bool { !paired && !hidden }

    static func hide() {
        UserDefaults.standard.set(true, forKey: hiddenKey)
        onChange?()
    }

    /// As quiet as its neighbours in the footer. A right-click has the one way to be rid of it.
    static func button(target: AnyObject, open: Selector, hide: Selector) -> NSButton {
        let b = PhoneInviteButton(image: NSImage(systemSymbolName: "iphone", accessibilityDescription: hint)!, target: target, action: open)
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        b.contentTintColor = NSColor.white.withAlphaComponent(0.55)
        b.toolTip = hint + " — right-click to hide"
        b.setAccessibilityLabel(hint)
        let menu = NSMenu()
        let item = NSMenuItem(title: "Hide iPhone Setup", action: hide, keyEquivalent: "")
        item.target = target
        menu.addItem(item)
        b.menu = menu
        b.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: item.title) { [weak target] in
                guard let target else { return false }
                return NSApp.sendAction(hide, to: target, from: nil)
            },
        ])
        return b
    }
}

/// Clickable a little beyond the narrow drawing, as wide as the cup's.
private final class PhoneInviteButton: NSButton {
    override var intrinsicContentSize: NSSize { NSSize(width: 16, height: super.intrinsicContentSize.height) }
}
