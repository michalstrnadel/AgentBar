import AppKit
import Testing
@testable import AgentBar

/// The iPhone in the island's footer: when it is there, where, and that a click on it
/// switches nothing on.
@MainActor
@Suite(.serialized) struct PhoneInviteTests {
    private func island() -> IslandController {
        _ = NSApplication.shared
        return IslandController(mascot: MascotDriver())
    }

    private static let long = ["Claude", "Codex", "Copilot"].map {
        UsageCenter.Reading(provider: $0, text: "9% left", windows: [
            UsageWindow(name: "5h", usedPercent: 91, resetsAt: Date().addingTimeInterval(7_200)),
            UsageWindow(name: "weekly", usedPercent: 100, resetsAt: Date().addingTimeInterval(400_000)),
        ])
    }

    private func names(_ row: NSView) -> [String] {
        (row as? NSStackView)?.arrangedSubviews.map { $0.accessibilityLabel() ?? "" } ?? []
    }

    /// `someKey` and `hiddenKey` in the test runner's own settings, put back after.
    private func withKeys(_ body: () throws -> Void) rethrows {
        let d = UserDefaults.standard, keys = [PhonePairings.someKey, PhoneInvite.hiddenKey]
        let old = keys.map { d.object(forKey: $0) }, hook = PhoneInvite.onChange
        keys.forEach { d.removeObject(forKey: $0) }
        defer {
            PhoneInvite.onChange = hook
            for (k, v) in zip(keys, old) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
        }
        try body()
    }

    @Test func onlyUntilOneIsPairedOrItIsHidden() {
        #expect(PhoneInvite.shows(paired: false, hidden: false))
        #expect(!PhoneInvite.shows(paired: true, hidden: false))
        #expect(!PhoneInvite.shows(paired: false, hidden: true) && !PhoneInvite.shows(paired: true, hidden: true))
    }

    @Test func hidingItIsRememberedAndDrawnAtOnce() {
        withKeys {
            var drawn = 0
            PhoneInvite.onChange = { drawn += 1 }
            #expect(PhoneInvite.isShown)
            island().hidePhoneInvite(nil)
            #expect(!PhoneInvite.isShown && drawn == 1)
        }
    }

    /// It goes with the first pairing and comes back when the last one ends, with no restart.
    @Test func pairingAndRemovingRedrawIt() throws {
        let name = "agentbar-invite-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).json"), hook = PhoneInvite.onChange
        defer { d.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: file); PhoneInvite.onChange = hook }
        var seen: [Bool] = []
        PhoneInvite.onChange = { seen.append(d.bool(forKey: PhonePairings.someKey)) }
        func phone(_ id: String) -> PhonePairing { PhonePairing(id: id, name: id, key: Data([1]), signingKey: Data([2]), pairedAt: 0) }
        let pairings = PhonePairings(file: file, known: d)
        pairings.noteAny()
        #expect(seen.isEmpty)
        pairings.add(phone("a")); pairings.add(phone("b")); pairings.remove("a")
        #expect(seen == [true])
        pairings.remove("b")
        #expect(seen == [true, false])
        // Paired before it was written down that there is one.
        pairings.add(phone("a"))
        d.removeObject(forKey: PhonePairings.someKey)
        PhonePairings(file: file, known: d).noteAny()
        #expect(seen == [true, false, true, true])
        // Another list says nothing about this Mac.
        PhonePairings(file: file).add(phone("c"))
        #expect(seen.count == 4)
    }

    @Test func itStandsLeftOfTheCupAndNeverBesideStop() throws {
        for readings in [[], Self.long] {
            let with = names(island().footerRow(readings: readings, screenshot: nil, phoneInvite: true))
            let at = try #require(with.firstIndex(of: PhoneInvite.hint))
            #expect(with[at + 1] == "Keep Mac awake")
            #expect(with.last == "AgentBar menu")
            if let stop = with.firstIndex(of: "Stop all agents") { #expect(stop > at + 1) }
            #expect(!names(island().footerRow(readings: readings, screenshot: nil, phoneInvite: false)).contains(PhoneInvite.hint))
        }
    }

    @Test func itOpensAPageAndItsMenuOnlyHidesIt() throws {
        let island = island()
        let b = PhoneInvite.button(target: island, open: #selector(IslandController.phoneInviteClicked(_:)), hide: #selector(IslandController.hidePhoneInvite(_:)))
        #expect(b.action == #selector(IslandController.phoneInviteClicked(_:)) && b.accessibilityLabel() == PhoneInvite.hint)
        #expect(b.menu?.items.map(\.action) == [#selector(IslandController.hidePhoneInvite(_:))])
    }

    /// With the meters long and everything beside it, the glyphs keep their size and the row its width.
    @Test func itFitsBesideLongMeters() throws {
        let island = island()
        let row = island.footerRow(readings: Self.long, screenshot: nil, phoneInvite: true)
        row.layoutSubtreeIfNeeded()
        #expect(row.fittingSize.width == IslandController.expandedWidth - IslandContentView.hPad * 2)
        let glyph = try #require((row as? NSStackView)?.arrangedSubviews.first { $0.accessibilityLabel() == PhoneInvite.hint })
        #expect(glyph.frame.width >= 14)
    }

    /// To be looked at: PHONE_PAGES_OUT names a folder. Nothing opens.
    @Test func theFooterIsDrawn() throws {
        guard let out = ProcessInfo.processInfo.environment["PHONE_PAGES_OUT"] else { return }
        let island = island()
        let claude = UsageCenter.Reading(provider: "Claude", text: "64% left", windows: [
            UsageWindow(name: "5h", usedPercent: 36, resetsAt: Date().addingTimeInterval(7_200)),
            UsageWindow(name: "weekly", usedPercent: 41, resetsAt: Date().addingTimeInterval(400_000)),
        ])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-invite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func session(_ agent: String, _ project: String, _ label: String) throws -> Session {
            let url = dir.appendingPathComponent("\(project).json"), now = Date().timeIntervalSince1970
            try JSONSerialization.data(withJSONObject: ["agent": agent, "state": "tool", "label": label, "project": project,
                                                        "started": true, "pid": 4242, "ts": now, "started_at": now - 600] as [String: Any]).write(to: url)
            return try #require(Session(fileURL: url))
        }
        let sessions = [try session("claude", "webshop", "Running tests"), try session("codex", "api", "Editing cart.ts")]
        let shot = dir.appendingPathComponent("shot.png")
        try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:])).write(to: shot)

        func draw(_ name: String, _ footer: NSView, hint: Bool = false) throws {
            let ear = IslandShape.earWidth
            let content = IslandContentView(frame: NSRect(x: 0, y: 0, width: IslandShape.panelWidth(body: IslandController.expandedWidth, ear: ear), height: 100))
            content.flushTop = true; content.earWidth = ear; content.collapsedHeight = 30; content.topInset = 10
            content.setFooter(footer)
            content.setRows(sessions.map {
                let row = IslandRowView(session: $0, mark: IconRenderer.shared.sprite(for: $0.agent).restingColor, style: .compact, onClick: { _ in })
                row.translatesAutoresizingMaskIntoConstraints = false
                row.widthAnchor.constraint(equalToConstant: IslandController.expandedWidth - IslandContentView.hPad * 2).isActive = true
                return row
            })
            if hint, let slot = (footer as? NSStackView)?.arrangedSubviews.first as? FooterHintSlot { slot.show(PhoneInvite.hint, animated: false) }
            let size = NSSize(width: content.frame.width, height: content.contentHeight), room = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: room, styleMask: .borderless, backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = content
            content.frame = room
            content.layoutSubtreeIfNeeded()
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = size
            content.cacheDisplay(in: content.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out).appendingPathComponent("footer-\(name).png"))
        }
        try draw("no-iphone", island.footerRow(readings: [claude], screenshot: nil, phoneInvite: true))
        try draw("hint", island.footerRow(readings: [claude], screenshot: nil, phoneInvite: true), hint: true)
        try draw("paired-or-hidden", island.footerRow(readings: [claude], screenshot: nil, phoneInvite: false))
        try draw("long-meters-and-screenshot", island.footerRow(readings: Self.long, screenshot: shot, phoneInvite: true))
        let playing = self.island()
        playing.breakGame = GameChoice.spaceBugs.make()
        try draw("game-put-aside", playing.footerRow(readings: Self.long, screenshot: shot, phoneInvite: true))
    }
}
