import Cocoa

/// Settings ▸ Sharing & Computers: a public link to a local page (`PageShare`) and one-use
/// computers (`ComputerSettings`). Both work on this Mac alone, so they are not on the
/// iPhone's page. Each is off until switched on here, and what it needs is named with the
/// command that installs it; AgentBar installs nothing.
final class SharingPage: NSObject {
    private var shareBox: NSSwitch!
    private let share = SettingsChrome.column()
    private var missing: Bool?
    private(set) lazy var views: [NSView] = build()

    private func build() -> [NSView] {
        shareBox = SettingsChrome.toggle(target: self, action: #selector(toggleShare))
        return [
            SettingsChrome.header("Show somebody a page your agents serve, and let your agents try things on a computer "
                                  + "of their own. Neither needs an iPhone."),
            share,
            ComputerSettings.shared.card(),
        ]
    }

    func reload() { reload(tool: PageShareTool().path) }

    /// Internal for the tests.
    func reload(tool: String?) {
        _ = views
        if missing != (tool == nil) {
            missing = tool == nil
            var rows = [SettingsChrome.row("Sharing local pages", "A public link to a page, for 4 hours at most. Only you can open one: "
                                           + "right-click its session on the island, or look under it in the menu.", control: shareBox)]
            if tool == nil { rows.append(SettingsChrome.needs("Needs cloudflared, which is not installed", "brew install cloudflared")) }
            SettingsChrome.fill(share, [SettingsChrome.card(rows)])
        }
        shareBox.state = PageShare.allowed ? .on : .off
        shareBox.isEnabled = tool != nil || PageShare.allowed
        ComputerSettings.shared.reload()
    }

    @objc private func toggleShare() { PageShare.allowed = shareBox.state == .on }
}
