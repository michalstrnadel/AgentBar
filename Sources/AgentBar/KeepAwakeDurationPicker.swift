import Cocoa

/// "Other…": hours and minutes, asked inside the click that chose it. A small
/// alert rather than a window, because it is one question with one answer and it
/// closes the moment it has it (CLAUDE.md rule 2: nothing stays on screen).
enum KeepAwakeDurationPicker {
    /// The span picked, in minutes, or nil when cancelled. `minutes` is what the
    /// fields start at — the last span picked.
    static func ask(minutes: Int) -> Int? {
        let start = min(max(minutes, KeepAwakePrefs.customRange.lowerBound), KeepAwakePrefs.customRange.upperBound)
        let hours = field(value: start / 60, max: 24)
        let mins = field(value: start % 60, max: 59)
        let row = NSStackView(views: [hours, label("h"), mins, label("min")])
        row.orientation = .horizontal
        row.spacing = 6
        row.frame = NSRect(x: 0, y: 0, width: 220, height: 26)

        let alert = NSAlert()
        alert.messageText = "Keep the Mac awake for…"
        alert.informativeText = "Up to 24 hours. It ends by itself, then the Mac sleeps as usual."
        alert.accessoryView = row
        alert.addButton(withTitle: "Start")
        alert.addButton(withTitle: "Cancel")
        // An app with no Dock icon is not frontmost when its menu is clicked; the
        // alert must come up in front of whatever the person was looking at.
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = hours
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return Self.minutes(hours: hours.integerValue, minutes: mins.integerValue)
    }

    /// The span the two fields say, or nil outside what "Other…" allows.
    static func minutes(hours: Int, minutes: Int) -> Int? {
        let total = max(0, hours) * 60 + max(0, minutes)
        return KeepAwakePrefs.customRange.contains(total) ? total : nil
    }

    private static func field(value: Int, max: Int) -> NSTextField {
        let f = NSTextField(string: "\(value)")
        f.alignment = .right
        let formatter = NumberFormatter()
        formatter.minimum = 0
        formatter.maximum = NSNumber(value: max)
        formatter.allowsFloats = false
        f.formatter = formatter
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: 44).isActive = true
        return f
    }

    private static func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.textColor = .secondaryLabelColor
        return l
    }
}
