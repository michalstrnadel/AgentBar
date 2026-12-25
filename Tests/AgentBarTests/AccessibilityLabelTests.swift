import AppKit
import Testing
@testable import AgentBar

/// What VoiceOver reads for the drawn controls: the words, never the glyphs.
@MainActor
@Suite struct AccessibilityLabelTests {
    @Test func approvalButtonsAreReadWithoutTheirGlyph() {
        #expect(ApprovalButtonsRow.spoken("✓ Allow") == "Allow")
        #expect(ApprovalButtonsRow.spoken("✕ Deny") == "Deny")
        #expect(ApprovalButtonsRow.spoken("⌨ Terminal") == "Terminal")
        #expect(ApprovalButtonsRow.spoken("⧉ Claude app") == "Claude app")
        #expect(ApprovalButtonsRow.spoken("Allow") == "Allow")
    }

    /// A row's words and its control are two views, so the control is told its name.
    @Test func aRowNamesItsControls() {
        final class Sink: NSObject { @objc func go(_ s: Any?) {} }
        let sink = Sink(), go = #selector(Sink.go(_:))
        let toggle = SettingsChrome.toggle(target: sink, action: go)
        _ = SettingsChrome.row("Let my iPhone connect", "Closed test.", control: toggle)
        #expect(toggle.accessibilityLabel() == "Let my iPhone connect" && toggle.accessibilityHelp() == "Closed test.")

        let popup = NSPopUpButton(); popup.addItems(withTitles: ["Always", "Never"])
        _ = SettingsChrome.row("When", control: popup)
        #expect(popup.accessibilityLabel() == "When")
        #expect(popup.accessibilityValue() as? String == "Always" || popup.cell?.accessibilityValue() as? String == "Always", "\(String(describing: popup.accessibilityValue())) \(String(describing: popup.cell?.accessibilityValue()))")

        // A button already says what it does; the row says what for.
        let button = SettingsChrome.smallButton("Change…", target: sink, action: go)
        _ = SettingsChrome.row("Relay", "Off.", control: button)
        button.title = "Done"
        #expect(button.accessibilityLabel() != "Relay" && button.accessibilityHelp() == "Relay. Off.")

        let chord = ShortcutRecorder(defaultsKey: "test-no-such-key", fallback: .defaultQueue)
        _ = SettingsChrome.row("Open the queue", control: chord)
        #expect(chord.accessibilityLabel() == "Open the queue" && chord.accessibilityValue() as? String == chord.title)

        // Inside a stack, and never over a name somebody gave.
        let own = SettingsChrome.toggle(target: sink, action: go), field = NSTextField(string: "5")
        own.setAccessibilityLabel("Wire AgentBar into Codex")
        _ = SettingsChrome.row("Codex", control: NSStackView(views: [NSTextField(labelWithString: "ready"), own, field]))
        #expect(own.accessibilityLabel() == "Wire AgentBar into Codex" && field.accessibilityLabel() == "Codex")
    }

    /// The pages as they are: no switch, menu or field without a name.
    @Test func noSettingIsWithoutAName() {
        func check(_ v: NSView, _ page: String) {
            if v is NSSwitch || v is NSPopUpButton || v is NSSlider || (v as? NSTextField)?.isEditable == true {
                #expect(!(v.accessibilityLabel() ?? "").isEmpty, "\(type(of: v)) on \(page)")
            }
            v.subviews.forEach { check($0, page) }
        }
        let phone = PhoneAppPage()
        phone.reload()
        phone.list([(id: "a", name: "Test iPhone", connected: true)], on: true)
        phone.show(.paired, more: true)
        phone.views.forEach { check($0, "iPhone App") }
    }

    @Test func aSidebarPageIsAButtonNamedAfterThePage() throws {
        final class Sink: NSObject { @objc func go(_ s: Any?) {} }
        let sink = Sink()
        let page = try #require(SettingsWindow.Page.allCases.first)
        let item = SidebarItem(page: page, target: sink, action: #selector(Sink.go(_:)))
        #expect(item.isAccessibilityElement())
        #expect(item.accessibilityRole() == .button)
        #expect(item.accessibilityLabel() == page.title)
        item.isSelected = true
        #expect(item.isAccessibilitySelected())
    }
}
