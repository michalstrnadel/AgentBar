import Cocoa

/// The welcome window's pages 2 and 4 (`WelcomePage.agents`, `.more`): views only.
/// What they say is `WelcomeAgents` and `WelcomeFeatures`; page 3 is
/// `WelcomeTryPageView`. Rows sit on the same tinted cards Settings uses, laid out to
/// the welcome window's own width.
enum WelcomeTourChrome {
    static let inset: CGFloat = 14

    /// A title, an optional line under it, and a control on the right — Settings'
    /// row, measured to `width` rather than to the Settings window.
    static func row(_ title: String, _ subtitle: String? = nil, place: String? = nil,
                    control: NSView? = nil, width: CGFloat) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let text = NSStackView(views: [label])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let controlRoom = control.map { ceil($0.fittingSize.width) + 12 } ?? 0
        let lineWidth = width - inset * 2 - controlRoom
        for (line, colour) in [(subtitle, NSColor.secondaryLabelColor), (place, NSColor.tertiaryLabelColor)] {
            guard let line, !line.isEmpty else { continue }
            let f = NSTextField(wrappingLabelWithString: line)
            f.font = .systemFont(ofSize: 11.5)
            f.textColor = colour
            f.preferredMaxLayoutWidth = lineWidth
            f.widthAnchor.constraint(lessThanOrEqualToConstant: lineWidth).isActive = true
            text.addArrangedSubview(f)
        }
        var views: [NSView] = [text]
        if let control {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            views += [spacer, control]
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 8, left: inset, bottom: 8, right: inset)
        row.translatesAutoresizingMaskIntoConstraints = false
        // Stated, as Settings' rows state it: a horizontal stack centred on Y does not
        // pin its views to its edges, so its insets alone leave the text on the lines.
        row.heightAnchor.constraint(greaterThanOrEqualTo: text.heightAnchor, constant: 18).isActive = true
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        return row
    }

    static func caption(_ text: String, width: CGFloat) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: text)
        f.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        f.textColor = .secondaryLabelColor
        f.preferredMaxLayoutWidth = width
        return f
    }

    static func column(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let col = NSStackView(views: views)
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = spacing
        return col
    }
}

/// Page 2: the agents found here, each wired or not, and a **Wire…** beside the ones
/// that are not — which opens the changes sheet Settings ▸ Agents' switch opens.
final class WelcomeAgentsPageView: NSStackView {
    var onWire: (WelcomeAgents.Row) -> Void = { _ in }
    var onShowChanges: () -> Void = {}

    private let width: CGFloat
    private let host = NSStackView()
    private let footnote: NSTextField
    private var changesButton: NSButton!
    private var shown: [WelcomeAgents.Row] = []

    init(width: CGFloat) {
        self.width = width
        footnote = WelcomeTourChrome.caption(" ", width: width)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        host.orientation = .vertical
        host.alignment = .leading
        host.translatesAutoresizingMaskIntoConstraints = false
        host.widthAnchor.constraint(equalToConstant: width).isActive = true
        // The install that ran edited files of the user's. Saying which agents it
        // wired is half of being honest about that; the other half is one click to
        // the exact lines, and where the originals went.
        changesButton = SettingsChrome.smallButton("See what changed…", target: self,
                                                   action: #selector(showChanges))
        for v in [host, footnote, changesButton!] as [NSView] { addArrangedSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func reload() {
        let all = Diagnostics.integrations
        let present = Set(all.filter { $0.isPresent() }.map(\.id))
        let model = WelcomeAgents.rows(integrations: all.map { ($0.id, $0.name) }, present: present,
                                       off: WiringPrefs.effectiveDisabled(),
                                       wired: HookInstaller.wired, finished: HookInstaller.finished,
                                       sandbox: AgentBarHome.isSandbox)
        footnote.stringValue = WelcomeAgents.footnote(found: model.found, missing: model.missing,
                                                      sandbox: AgentBarHome.isSandbox)
        // Only once there is something to show: a machine where every file was
        // already wired has no diff, and a button that opens an empty sheet is noise.
        changesButton.isHidden = !FileManager.default.fileExists(atPath: ConfigBackup.defaultLog.path)
        guard model.found != shown || host.arrangedSubviews.isEmpty else { return }
        shown = model.found
        host.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !model.found.isEmpty else { return }
        let rows = model.found.map { row -> NSView in
            let state = NSTextField(labelWithString: row.line)
            state.font = .systemFont(ofSize: 11.5)
            state.textColor = row.status == .wired ? .secondaryLabelColor : .labelColor
            var controls: [NSView] = [state]
            // A sandbox wires nothing (`HookInstaller.setWired` refuses), so it offers nothing.
            if row.offersWire, !AgentBarHome.isSandbox {
                let b = SettingsChrome.smallButton("Wire…", target: self, action: #selector(wire(_:)))
                b.identifier = NSUserInterfaceItemIdentifier(row.id)
                b.toolTip = "Shows what would change in \(row.name)'s settings first; nothing is written until Apply."
                controls.append(b)
            }
            let control = NSStackView(views: controls)
            control.orientation = .horizontal
            control.alignment = .centerY
            control.spacing = 10
            return WelcomeTourChrome.row(row.name, control: control, width: width)
        }
        let card = SettingsChrome.card(rows)
        host.addArrangedSubview(card)
        card.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    @objc private func wire(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let row = shown.first(where: { $0.id == id }) else { return }
        onWire(row)
    }

    @objc private func showChanges() { onShowChanges() }
}

/// Page 4: six things it does, one sentence each and where to find them. A row's
/// **Open** opens that Settings page and does nothing else.
final class WelcomeMorePageView: NSStackView {
    private let showBox: NSButton

    init(width: CGFloat) {
        showBox = NSButton(checkboxWithTitle: "Show this window on launch", target: nil, action: nil)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        let rows = WelcomeFeatures.rows.enumerated().map { i, f -> NSView in
            var control: NSView?
            if f.settings != nil {
                let b = SettingsChrome.smallButton("Open", target: self, action: #selector(open(_:)))
                b.tag = i
                b.toolTip = "Opens \(f.place)"
                control = b
            }
            return WelcomeTourChrome.row(f.title, f.sentence, place: f.place, control: control, width: width)
        }
        let card = SettingsChrome.card(rows)
        addArrangedSubview(card)
        card.widthAnchor.constraint(equalToConstant: width).isActive = true
        showBox.target = self
        showBox.action = #selector(toggleShowOnLaunch)
        addArrangedSubview(showBox)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func reload() {
        showBox.state = WelcomeWindow.showOnLaunch ? .on : .off
    }

    @objc private func open(_ sender: NSButton) {
        guard WelcomeFeatures.rows.indices.contains(sender.tag),
              let page = WelcomeFeatures.rows[sender.tag].settings else { return }
        SettingsWindow.shared.show(page: page)
    }

    @objc private func toggleShowOnLaunch() {
        WelcomeWindow.showOnLaunch = showBox.state == .on
    }
}
