import Cocoa

/// **Verify** beside the record on Settings ▸ Approvals: walks `decisions.jsonl` with
/// the key (`LedgerSeal.verifyAndRecord`, the same check the app makes at launch) and
/// says what it found in the row itself — no window, no sheet. The verdict is also
/// left for `agentbar ledger verify`, exactly as the scheduled check leaves it.
final class LedgerVerifyView: NSView {
    var onResize: (() -> Void)?

    private let title = NSTextField(labelWithString: "Check the record")
    private let result = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "Verify", target: nil, action: nil)
    private let url: URL
    private let seal: LedgerSeal

    init(url: URL = DecisionLedger.fileURL, seal: LedgerSeal = .shared) {
        self.url = url
        self.seal = seal
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 13.5)
        result.font = .systemFont(ofSize: 11.5)
        result.textColor = .secondaryLabelColor
        result.preferredMaxLayoutWidth = SettingsChrome.captionWidth - 40
        result.stringValue = "Every decision, rewind, stop and tripwire is linked to the one before it "
            + "and sealed. Verify reads it back and names the first line that changed."
        button.target = self
        button.action = #selector(verify)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)

        let text = NSStackView(views: [title, result])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        let row = NSStackView(views: [text, NSView(), button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc func verify() {
        button.isEnabled = false
        button.title = "Verifying…"
        let (url, seal) = (url, seal)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            seal.flush()
            let report = seal.verifyAndRecord(url: url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.button.isEnabled = true
                self.button.title = "Verify"
                let (text, tone) = Self.line(report)
                self.result.stringValue = text
                self.result.textColor = tone
                self.onResize?()
            }
        }
    }

    /// The sentence and its colour: the summary, then the head people quote.
    static func line(_ r: LedgerVerify.Report) -> (String, NSColor) {
        switch r.status {
        case .empty: return (r.summary, .secondaryLabelColor)
        case .intact: return ("\(r.summary) Head \(r.shortHead).", .secondaryLabelColor)
        case .partial: return ("\(r.summary) Head \(r.shortHead).", .systemOrange)
        case .broken: return (r.summary, .systemRed)
        }
    }
}
