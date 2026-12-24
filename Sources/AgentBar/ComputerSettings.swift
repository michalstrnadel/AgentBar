import Cocoa

/// Settings ▸ Sharing & Computers, the card about one-use computers. Switching them on is
/// also the yes to a download, so it says how large that is before anything happens.
final class ComputerSettings: NSObject {
    static let shared = ComputerSettings()

    /// What the card shows. Without an engine only the first switch, and what is missing.
    struct Look: Equatable {
        var on = false, agents = false, phone = false
        var engines: [String] = []
        var engine: String?
        var block: String?
        /// The first look for an engine is not back, so nothing is called missing yet.
        var looking = false
    }

    private var on: NSSwitch!, agents: NSSwitch!
    private let engines = NSPopUpButton()
    private let host = SettingsChrome.column()
    private var shown: Look?
    private var asked: Date?

    func card() -> NSView {
        on = SettingsChrome.toggle(target: self, action: #selector(toggleOn))
        agents = SettingsChrome.toggle(target: self, action: #selector(toggleAgents))
        engines.controlSize = .small
        engines.target = self
        engines.action = #selector(pick)
        shown = nil   // new switches, so what is drawn holds the old ones
        return host
    }

    // MARK: - Starting

    private var swept = false, open = false

    /// Off, there is no folder, no watch and no question to an engine. Only what a crash
    /// left behind is looked for, and only where one was ever opened.
    func begin() {
        let used = FileManager.default.fileExists(atPath: Computers.shared.folder.appendingPathComponent(".docker").path)
        if !swept, ComputerPrefs.on || used { swept = true; Computers.shared.start() }
        if !open, ComputerPrefs.on { open = true; ComputerDoor.shared.start() }
    }

    // MARK: - The card

    func reload() {
        guard on != nil else { return }
        let c = Computers.shared
        c.lookAgain()   // an engine may have been installed since
        if asked == nil {
            asked = Date()
            // An answer of "none" changes nothing anybody would be told of.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.reload() }
        }
        engines.removeAllItems()
        for e in c.installed { engines.addItem(withTitle: e.name); engines.lastItem?.representedObject = e.id }
        if let now = c.offer.engine { engines.selectItem(withTitle: now) }
        draw(Look(on: ComputerPrefs.on, agents: ComputerPrefs.agents, phone: PhoneHub.Prefs.enabled,
                  engines: c.installed.map(\.name), engine: c.offer.engine, block: c.offer.block, looking: Date().timeIntervalSince(asked ?? Date()) < 1.5))
    }

    /// Internal for the tests.
    func draw(_ l: Look) {
        on.state = l.on ? .on : .off
        agents.state = l.agents ? .on : .off
        on.isEnabled = !l.engines.isEmpty || l.on
        guard l != shown else { return }
        shown = l
        var rows = [SettingsChrome.row("One-use computers", "A small Linux screen and browser on this Mac, gone after use. "
                                       + "It has none of your sign-ins and cannot reach your home network.", control: on)]
        if l.on {
            rows.append(SettingsChrome.row("Agents may open one-use computers", Self.how(l), control: agents))
        }
        if l.engines.isEmpty {
            if !l.looking {
                rows.append(SettingsChrome.needs("Needs OrbStack or Docker, and neither is installed", "brew install orbstack"))
            }
        } else if l.on, l.engines.count > 1 {
            rows.append(SettingsChrome.row("Runs in", l.block, control: engines))
        } else if l.on, let why = l.block {
            rows.append(SettingsChrome.row("Not ready", why))
        }
        SettingsChrome.fill(host, [SettingsChrome.card(rows)])
    }

    /// Never a switch that is on and leads nowhere: who can open one is said beside it.
    static func how(_ l: Look) -> String {
        if l.agents { return "Ask one to run `agentbar computer help`. It works with a copy of its project." }
        return l.phone ? "Off, only you can open one, from your iPhone." : "Switch this on to use them. Without it, only the iPhone app can open one."
    }

    // MARK: - Clicks

    @objc private func toggleOn() {
        defer { reload() }
        guard on.state == .on else {
            ComputerPrefs.on = false
            Computers.shared.closeAll("it was switched off")
            if open { open = false; ComputerDoor.shared.stop() }
            Computers.shared.onChange?()
            return
        }
        let a = NSAlert()
        a.messageText = "Turn on one-use computers?"
        a.informativeText = "The first one takes a few minutes: AgentBar builds it on this Mac from Debian Linux and Chromium, "
            + "a download of \(ComputerRecipe.download) that takes \(ComputerRecipe.onDisk) on disk. Later ones open in seconds."
        a.addButton(withTitle: "Turn On")
        a.addButton(withTitle: "Cancel")
        ComputerPrefs.on = a.runModal() == .alertFirstButtonReturn
        begin()
        Computers.shared.look()
        Computers.shared.onChange?()
    }

    @objc private func toggleAgents() { ComputerPrefs.agents = agents.state == .on; reload() }

    @objc private func pick() {
        ComputerPrefs.engine = engines.selectedItem?.representedObject as? String
        Computers.shared.look()
    }
}
