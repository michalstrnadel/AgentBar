import Cocoa

/// Settings ▸ Protection: what `Protection` found, grouped the way a person asks it —
/// what every agent shares (the stop, rewind, tripwires, decoys), then each agent
/// here with what covers it and, under it, only what gives way.
///
/// It reports and repairs nothing of its own: the one button on a row is the
/// **Re-install hooks** Diagnostics already offers, for the rows whose answer is that.
/// Agents that are not on this Mac share one line instead of a row each, so the page
/// stays as short as the machine it describes.
final class ProtectionView: NSView {
    /// Fired when the content changed height, so the window can re-fit.
    var onResize: (() -> Void)?

    private static let textWidth = SettingsChrome.cardWidth - SettingsChrome.rowInset * 2 - 24

    private let summary = NSTextField(labelWithString: "")
    private let sharedRows = NSStackView()
    private let agentRows = NSStackView()
    private var running = false
    private var repairs: [Diagnostics.Repair] = []
    private(set) var checks: [Diagnostics.Check] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail

        let recheck = NSButton(title: "Re-check", target: self, action: #selector(refresh))
        recheck.bezelStyle = .rounded
        recheck.controlSize = .small
        recheck.font = .systemFont(ofSize: 11)

        let header = NSStackView(views: [summary, NSView(), recheck])
        header.orientation = .horizontal
        header.alignment = .centerY

        for s in [sharedRows, agentRows] {
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = 8
        }
        let sharedTitle = Self.sectionTitle("Every agent")
        let agentsTitle = Self.sectionTitle("Each agent")

        let stack = NSStackView(views: [header, sharedTitle, sharedRows, agentsTitle, agentRows])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: sharedRows)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func sectionTitle(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text.uppercased())
        l.font = .systemFont(ofSize: 9.5, weight: .semibold)
        l.textColor = .tertiaryLabelColor
        return l
    }

    /// Reads every agent's config again, off the main thread.
    @objc func refresh() {
        guard !running else { return }
        running = true
        summary.stringValue = "Checking…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = Protection.run()
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                self.apply(found)
            }
        }
    }

    /// Internal so a test can lay out a report without reading a real home.
    func apply(_ found: [Diagnostics.Check]) {
        checks = found
        repairs.removeAll()
        sharedRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        agentRows.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let groups = Self.group(found)
        for c in groups.shared { sharedRows.addArrangedSubview(row(c)) }
        for g in groups.agents {
            agentRows.addArrangedSubview(row(g.head))
            // Under the agent, only what gives way: a hole that is not there, or a
            // hook nobody changed, is not worth a line.
            for c in g.notes where c.status == .warn || c.status == .fail {
                agentRows.addArrangedSubview(row(c, indent: true))
            }
        }
        if !groups.absent.isEmpty {
            let l = NSTextField(wrappingLabelWithString: "Not on this Mac: \(groups.absent.joined(separator: ", ")).")
            l.font = .systemFont(ofSize: 10)
            l.textColor = .tertiaryLabelColor
            l.preferredMaxLayoutWidth = Self.textWidth
            agentRows.addArrangedSubview(l)
        }
        summary.stringValue = Self.summary(found)
        onResize?()
    }

    struct Groups {
        var shared: [Diagnostics.Check] = []
        var agents: [(head: Diagnostics.Check, notes: [Diagnostics.Check])] = []
        var absent: [String] = []
    }

    /// Rows by what they are about: shared first, then one group per agent here.
    static func group(_ checks: [Diagnostics.Check]) -> Groups {
        let sharedIDs: Set<String> = ["protect.stop", "protect.snapshots", "protect.tripwires", "protect.canaries"]
        var g = Groups()
        for c in checks {
            if sharedIDs.contains(c.id) { g.shared.append(c); continue }
            let parts = c.id.split(separator: ".")
            guard parts.count >= 2 else { continue }
            if parts.count == 2 {
                if c.status == .skipped, c.detail == "Not installed on this Mac." { g.absent.append(c.title); continue }
                g.agents.append((c, []))
            } else if let i = g.agents.lastIndex(where: { $0.head.id == "\(parts[0]).\(parts[1])" }) {
                g.agents[i].notes.append(c)
            }
        }
        return g
    }

    static func summary(_ checks: [Diagnostics.Check]) -> String {
        let open = checks.filter { $0.id.hasSuffix(".failopen") && $0.status != .ok }.count
        let changed = checks.filter { $0.id.hasSuffix(".tamper") && $0.status != .ok }.count
        let unwired = checks.filter { $0.id.split(separator: ".").count == 2 && $0.status == .fail
            && $0.id != "protect.snapshots" }.count
        var parts: [String] = []
        if unwired > 0 { parts.append("\(unwired) not protected") }
        if open > 0 { parts.append("\(open) can fail open") }
        if changed > 0 { parts.append("\(changed) with hooks changed underneath") }
        return parts.isEmpty ? "Every agent here is covered." : parts.joined(separator: " · ")
    }

    private func row(_ check: Diagnostics.Check, indent: Bool = false) -> NSView {
        let (glyph, color): (String, NSColor) = {
            switch check.status {
            case .ok: return ("✓", .systemGreen)
            case .warn: return ("!", .systemOrange)
            case .fail: return ("✕", .systemRed)
            case .skipped: return ("–", .tertiaryLabelColor)
            }
        }()
        let dot = NSTextField(labelWithString: glyph)
        dot.font = .systemFont(ofSize: 11, weight: .bold)
        dot.textColor = color
        dot.widthAnchor.constraint(equalToConstant: 12).isActive = true

        let title = NSTextField(labelWithString: check.title)
        title.font = .systemFont(ofSize: indent ? 10.5 : 11.5, weight: .medium)
        var lines: [NSView] = [title]
        let width = Self.textWidth - (indent ? 18 : 0)
        for (text, tint) in [(check.detail, NSColor.secondaryLabelColor),
                             (check.fix.map { "→ \($0)" }, NSColor.tertiaryLabelColor)] {
            guard let text else { continue }
            let l = NSTextField(wrappingLabelWithString: text)
            l.font = .systemFont(ofSize: 10)
            l.textColor = tint
            l.preferredMaxLayoutWidth = width
            lines.append(l)
        }
        let text = NSStackView(views: lines)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2

        var parts: [NSView] = [dot, text]
        if let repair = check.repair {
            let b = NSButton(title: repair.title, target: self, action: #selector(fix(_:)))
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            b.tag = repairs.count
            repairs.append(repair)
            parts += [NSView(), b]
        }
        let row = NSStackView(views: parts)
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 6
        if indent { row.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0) }
        return row
    }

    @objc private func fix(_ sender: NSButton) {
        guard repairs.indices.contains(sender.tag), !running else { return }
        let repair = repairs[sender.tag]
        sender.isEnabled = false
        sender.title = "Fixing…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let problems = Diagnostics.apply(repair)
            DispatchQueue.main.async {
                sender.isEnabled = true
                sender.title = problems.isEmpty ? repair.title : "Could not"
                sender.toolTip = problems.isEmpty ? nil : problems.joined(separator: "\n")
                self?.refresh()
            }
        }
    }
}
