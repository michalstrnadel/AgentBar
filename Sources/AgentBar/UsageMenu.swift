import Cocoa

/// The meters' right-click, the way the cup's right-click gives its modes: every
/// limit with its reset and pace, the spend for today, 7 and 30 days, where most of
/// it went, and the way into the full report. Reading rows are enabled items with
/// no action, so they keep full contrast and a click on one only closes the menu.
enum UsageMenu {
    static func make(readings: [UsageCenter.Reading],
                     buckets: [CostLedger.Key: CostLedger.Bucket],
                     trouble: [ProviderStatus.Status],
                     target: AnyObject, openReport: Selector,
                     now: Date = Date()) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        for s in trouble {
            menu.addItem(row("\(s.provider): \(s.description)", symbol: "exclamationmark.triangle"))
        }
        if !trouble.isEmpty { menu.addItem(.separator()) }

        for r in readings where !r.windows.isEmpty {
            menu.addItem(header(r.provider))
            for w in r.windows {
                var line = "\(UsagePage.windowTitle(w.name)) · \(Int(w.usedPercent.rounded()))% used"
                if let at = w.resetsAt, at > now { line += " — resets \(UsagePage.relative(at, now: now))" }
                menu.addItem(row(line))
                if let e = UsagePace.even(w, now: now) {
                    menu.addItem(row(UsagePace.describe(e, now: now), quiet: true))
                }
            }
        }

        let today = CostSummary.make(buckets, days: 1, now: now)
        let week = CostSummary.make(buckets, days: 7, now: now)
        let month = CostSummary.make(buckets, days: 30, now: now)
        if month.hasData {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            menu.addItem(header("Spend at API prices"))
            menu.addItem(columns("Today", today.spent))
            menu.addItem(columns("Last 7 days", week.spent))
            menu.addItem(columns("Last 30 days", month.spent))
            if month.unpricedTokens > 0 {
                menu.addItem(row("\(UsageCenter.compact(month.unpricedTokens)) tokens have no known price", quiet: true))
            }
            let top = [month.projects.first.map { "\($0.name) \($0.spent)" },
                       month.models.first.map { ModelPrices.displayName($0.name) }].compactMap { $0 }
            if !top.isEmpty { menu.addItem(row("Most: " + top.joined(separator: " · "), quiet: true)) }
        }

        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let open = NSMenuItem(title: "Usage Report…", action: openReport, keyEquivalent: "")
        open.target = target
        open.image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: nil)
        menu.addItem(open)
        return menu
    }

    private static func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func row(_ text: String, quiet: Bool = false, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = true
        if quiet {
            item.attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor])
            item.indentationLevel = 1
        }
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    /// A label and a figure, the figure on a tab stop so the column lines up.
    private static func columns(_ label: String, _ figure: String) -> NSMenuItem {
        let item = row(label + "\t" + figure)
        let p = NSMutableParagraphStyle()
        p.tabStops = [NSTextTab(textAlignment: .right, location: 190)]
        item.attributedTitle = NSAttributedString(string: label + "\t" + figure, attributes: [
            .font: NSFont.menuFont(ofSize: 0), .paragraphStyle: p])
        return item
    }
}
