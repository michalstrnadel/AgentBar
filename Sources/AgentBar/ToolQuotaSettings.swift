import Cocoa

/// The Gemini CLI, Cursor and Antigravity switches on Settings ▸ Usage: one row
/// each, off by default, each caption naming the one host it calls and where it
/// borrows the login from, and under them one line per switched-on tool saying
/// what its last attempt came to — one note row rather than three, so the page
/// does not grow by a card's worth of status. `SettingsWindow` hosts it.
final class ToolQuotaSettings: NSObject {
    /// Fired after a switch wrote a preference.
    var onChange: (() -> Void)?

    private struct Row {
        let source: ToolQuotaSource
        let title: String
        let caption: String
        let toggle: NSSwitch
    }

    private var rows: [Row] = []
    private var checkButton: NSButton!
    private let status = SettingsChrome.caption("")

    private(set) lazy var views: [NSView] = build()

    /// What each switch says before it is turned on. Exact: the host, and where
    /// the login is read from.
    static let captions: [String: (title: String, caption: String)] = [
        "Gemini": ("Ask Google for Gemini CLI's quota",
                   "Calls cloudcode-pa.googleapis.com with the login in ~/.gemini/oauth_creds.json."),
        "Cursor": ("Ask Cursor for its usage",
                   "Calls api2.cursor.sh with the login Cursor saved in its own settings store."),
        "Antigravity": ("Ask Google for Antigravity's quota",
                        "Calls daily-cloudcode-pa.googleapis.com (cloudcode-pa for Google Cloud "
                        + "accounts) with the login Antigravity saved in its own settings store."),
    ]

    private func build() -> [NSView] {
        var cardRows: [NSView] = []
        for source in ToolQuota.sources {
            let text = Self.captions[source.provider]
                ?? ("Ask for \(source.tool)'s quota", "Calls \(source.host).")
            let toggle = SettingsChrome.toggle(target: self, action: #selector(toggled(_:)))
            rows.append(Row(source: source, title: text.title, caption: text.caption, toggle: toggle))
            cardRows.append(SettingsChrome.row(text.title, text.caption, control: toggle))
        }
        cardRows.append(SettingsChrome.noteRow(status))
        checkButton = SettingsChrome.smallButton("Check now", target: self, action: #selector(checkNow))
        checkButton.toolTip = "Asks straight away instead of waiting for the next five-minute turn."
        // In a strip, like the Claude card's buttons: customRow stretches what it
        // holds to the row's width, and a lone button drawn that wide reads as a bar.
        let strip = NSStackView(views: [checkButton, NSView()])
        strip.orientation = .horizontal
        strip.alignment = .centerY
        cardRows.append(SettingsChrome.customRow(strip))
        return [
            SettingsChrome.header("These three keep their limits on their own servers. Each "
                                  + "switch borrows the login the tool saved for itself — never a "
                                  + "browser's — and never renews it. Off, nothing is asked."),
            SettingsChrome.card(cardRows),
        ]
    }

    func reload() {
        _ = views
        for row in rows { row.toggle.state = row.source.enabled ? .on : .off }
        say(Self.summary(rows.map(\.source)))
        checkButton.isEnabled = rows.contains { $0.source.enabled }
    }

    /// One line per tool that is on, each naming the tool; a plain sentence when
    /// none is.
    static func summary(_ sources: [ToolQuotaSource], now: Date = Date()) -> String {
        let on = sources.filter(\.enabled)
        guard !on.isEmpty else { return "All off: no call is made for any of them." }
        return on.map { s in
            "\(s.tool): " + ToolQuota.sentence(s.status, tool: s.tool, renew: s.renew,
                                               host: s.host, now: now)
        }.joined(separator: "\n")
    }

    /// Only while the window is open: the status has one reader.
    func attach() {
        for source in ToolQuota.sources {
            source.onStatus = { [weak self] in self?.reload() }
        }
    }

    func detach() {
        for source in ToolQuota.sources { source.onStatus = nil }
    }

    private func say(_ text: String) {
        guard status.stringValue != text else { return }
        status.stringValue = text
        status.fittedHeight?.constant = SettingsChrome.measure(
            status, width: SettingsChrome.cardWidth - SettingsChrome.rowInset * 2)
    }

    @objc private func toggled(_ sender: NSSwitch) {
        guard let row = rows.first(where: { $0.toggle === sender }) else { return }
        row.source.enabled = sender.state == .on
        if row.source.enabled {
            row.source.checkNow { UsageCenter.shared.refresh() }
        } else {
            // Forget the last reading now rather than at the next turn.
            row.source.refreshIfDue { UsageCenter.shared.refresh() }
        }
        UsageCenter.shared.refresh()
        reload()
        onChange?()
    }

    @objc private func checkNow() {
        for row in rows where row.source.enabled {
            row.source.checkNow { UsageCenter.shared.refresh() }
        }
        reload()
    }
}
