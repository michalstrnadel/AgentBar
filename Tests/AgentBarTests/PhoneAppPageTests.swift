import Cocoa
import Testing
@testable import AgentBar

/// Settings ▸ iPhone App and Settings ▸ Sharing & Computers: each step shows what it is
/// about and nothing else, and keeps inside the window.
@Suite @MainActor struct PhoneAppPageTests {
    private static let room = SettingsChrome.maxWindowHeight - SettingsChrome.titleBand - SettingsChrome.Space.page * 2
    private static let phone = [(id: "a", name: "Test iPhone", connected: true)]

    private func column(_ views: [NSView]) -> NSStackView {
        let stack = SettingsChrome.column()
        for v in views {
            stack.addArrangedSubview(v)
            if !(v is NSTextField) { v.widthAnchor.constraint(equalToConstant: SettingsChrome.cardWidth).isActive = true }
        }
        return stack
    }

    /// What can be read on a page as it is now.
    private func words(_ v: NSView) -> String {
        guard !v.isHidden else { return "" }
        let own = (v as? NSTextField)?.stringValue ?? (v as? NSButton)?.title ?? ""
        return ([own] + v.subviews.map(words)).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func page(_ step: PhoneAppPage.Step, more: Bool = false, phones: [(id: String, name: String, connected: Bool)]? = nil, gone: NtfyGone = .none) -> NSStackView {
        // Only the test runner's own settings: an earlier run left it on there, and the page
        // then asks the real Keychain, which puts a question on the person's screen.
        UserDefaults.standard.set(false, forKey: PhonePairings.someKey)
        let page = PhoneAppPage(gone: gone)
        page.reload()
        page.list(phones ?? (step == .paired ? Self.phone : []), on: step != .off)
        page.show(step, more: more)
        let s = column(page.views)
        s.layoutSubtreeIfNeeded()
        objc_setAssociatedObject(s, "page", page, .OBJC_ASSOCIATION_RETAIN)
        return s
    }

    @Test func eachStepShowsOnlyItsOwn() {
        let off = words(page(.off)), pair = words(page(.pair)), code = words(page(.code)), paired = words(page(.paired))
        #expect(off.contains("Let my iPhone connect") && !off.contains("ntfy"))
        // A lost one can be removed without letting it in first.
        let kept = words(page(.off, phones: Self.phone))
        #expect(kept.contains("Test iPhone") && kept.contains("Remove…") && !kept.contains("Get the app") && !kept.contains("Pair your iPhone"))
        for later in ["Memory", "Relay", "push key", "from anywhere"] { #expect(!off.contains(later)) }
        #expect(pair.contains("Pair an iPhone…") && !pair.contains("Memory on the iPhone"))
        #expect(code.contains("Scan this") && code.contains("Copy as Text") && !code.contains("Advanced"))
        #expect(paired.contains("Test iPhone") && paired.contains("Remove…") && paired.contains("Prompts and tasks from the iPhone"))
        #expect(!paired.contains("Apple push key") && !paired.contains("Change…") && !paired.contains("Tailscale") && !paired.contains("Merging from"))
        // `swift test` has no iCloud, and the switch stands there and says so.
        #expect(pair.contains("Reach this Mac from anywhere") && paired.contains("built without iCloud") && !code.contains("from anywhere"))
        let more = words(page(.paired, more: true))
        #expect(more.contains("Apple push key") && more.contains("Relay") && more.contains("Merging from the iPhone") && more.contains("Hide"))
    }

    /// Both steps until an iPhone is paired, and neither after.
    @Test func gettingTheAppAndPairingAreTwoStepsUntilOneIsPaired() {
        for s in [PhoneAppPage.Step.off, .pair, .code, .paired] {
            let text = words(page(s)), steps = s == .off || s == .pair
            #expect(text.contains("1. Get the app") == steps && text.contains("2. Pair your iPhone") == steps, "\(s)")
            #expect(!text.contains("test for now"), "\(s)")
        }
        #expect(PhoneAppPage.appStore == "https://apps.apple.com/app/id6852015698")
    }

    /// Who answered through ntfy reads that it is gone, until they close it or pair an iPhone.
    @Test func whoHadNtfyIsToldUntilTheyCloseItOrPair() throws {
        let gone = NtfyGone.none
        gone.defaults.set(true, forKey: NtfyGone.toldKey)
        for (step, told) in [(PhoneAppPage.Step.off, true), (.pair, true), (.code, false), (.paired, false)] {
            let p = page(step, gone: gone), text = words(p)
            #expect(text.contains("ntfy is gone") == told && text.contains("Android") == told, "\(step)")
            #expect(p.fittingSize.height <= Self.room && p.fittingSize.width <= SettingsChrome.cardWidth, "\(step) \(p.fittingSize)")
        }
        #expect(gone.isToSay)
        func close(_ v: NSView) -> NSButton? { (v as? NSButton)?.title == "Close" ? v as? NSButton : v.subviews.lazy.compactMap(close).first }
        let p = page(.off, gone: gone)
        let b = try #require(close(p))
        #expect(NSApplication.shared.sendAction(try #require(b.action), to: b.target, from: b))
        #expect(!gone.isToSay && !words(p).contains("ntfy") && !words(page(.off, gone: gone)).contains("ntfy"))
    }

    /// The page never lets an iPhone in by itself: until the switch is on there is nothing to press.
    @Test func pairingWaitsForTheSwitch() {
        func pairs(_ v: NSView) -> [NSButton] {
            guard !v.isHidden else { return [] }
            return ((v as? NSButton)?.title == "Pair an iPhone…" ? [v as! NSButton] : []) + v.subviews.flatMap(pairs)
        }
        let on = PhoneHub.Prefs.enabled
        #expect(pairs(page(.off)).map(\.isEnabled) == [false] && pairs(page(.pair)).map(\.isEnabled) == [true])
        #expect(PhoneHub.Prefs.enabled == on)
    }

    @Test func theyFitTheWindow() {
        // The longest it may say under the switch.
        let long = page(.paired)
        (objc_getAssociatedObject(long, "page") as? PhoneAppPage)?.draw(anywhere: PhoneAppPage.anywhere(there: true, on: true, paired: true, trouble: nil, missing: "brew install cloudflared"))
        long.layoutSubtreeIfNeeded()
        #expect(long.fittingSize.height <= Self.room, "\(long.fittingSize.height)")
        for step in [PhoneAppPage.Step.off, .pair, .code, .paired] { #expect(page(step).fittingSize.height <= Self.room, "\(step) \(page(step).fittingSize.height) of \(Self.room)") }
        #expect(sharing(tool: nil, .init(on: true)).fittingSize.height <= Self.room)
        for p in [page(.paired, more: true), sharing(tool: nil, .init(on: true, engines: ["OrbStack", "Docker"]))] {
            #expect(p.fittingSize.width <= SettingsChrome.cardWidth)
        }
    }

    private func sharing(tool: String?, _ look: ComputerSettings.Look) -> NSStackView {
        let page = SharingPage()
        page.reload(tool: tool)
        ComputerSettings.shared.draw(look)
        let s = column(page.views)
        s.layoutSubtreeIfNeeded()
        objc_setAssociatedObject(s, "page", page, .OBJC_ASSOCIATION_RETAIN)
        return s
    }

    @Test func whatIsMissingIsSaidWithItsCommand() {
        let bare = words(sharing(tool: nil, .init()))
        #expect(bare.contains("Needs cloudflared") && bare.contains("brew install cloudflared"))
        #expect(bare.contains("Needs OrbStack or Docker") && bare.contains("brew install orbstack"))
        #expect(bare.contains("Neither needs an iPhone") && !bare.contains("Agents may open"))
        let ready = words(sharing(tool: "/x", .init(on: true, engines: ["OrbStack"], engine: "OrbStack")))
        #expect(!ready.contains("Needs ") && !ready.contains("Runs in") && ready.contains("Agents may open one-use computers"))
        let two = words(sharing(tool: "/x", .init(on: true, engines: ["OrbStack", "Docker"])))
        #expect(two.contains("Runs in"))
        #expect(words(sharing(tool: "/x", .init(on: true, engines: ["Docker"], block: "Start Docker on the Mac first"))).contains("Start Docker"))
    }

    /// On with nobody able to open one would be a dead end, so it is said.
    @Test func whoCanOpenAComputerIsSaid() {
        #expect(ComputerSettings.how(.init(on: true, agents: true)).contains("agentbar computer help"))
        #expect(ComputerSettings.how(.init(on: true)).contains("Switch this on"))
        #expect(ComputerSettings.how(.init(on: true, phone: true)).contains("your iPhone"))
    }

    @Test func theStateIsSaidPlainly() {
        let ready = LinkPushState(ready: true, problem: ""), no = LinkPushState(ready: false, problem: PushRoute(key: nil).missing)
        let now = Date(timeIntervalSince1970: 1_800_000_000), wish = LinkPushWish(token: "ab")
        func line(_ w: [LinkPushWish], state s: LinkPushState? = nil, on: Bool = true, paired: Int = 1) -> String { PhonePushCard.line(on: on, state: s ?? ready, paired: paired, wishes: w, now: now) }
        #expect(line([wish], on: false).hasPrefix("Notifications on the iPhone"))
        #expect(line([wish], state: no).contains("add an Apple push key"))
        #expect(line([], paired: 0).contains("once an iPhone is paired"))
        #expect(line([]).contains("on your iPhone") && line([wish]).contains("while you are away"))
        var always = wish; always.onlyAway = false
        #expect(line([wish, always]).contains("also while you are at this Mac"))
        var muted = wish; muted.mutedUntil = 1_800_000_060
        #expect(line([muted]).hasPrefix("Muted on your iPhone until") && !line([muted, wish]).hasPrefix("Muted"))
        muted.mutedUntil = 1_799_999_000
        #expect(!line([muted]).hasPrefix("Muted"))
        var none = wish; none.kinds = []
        #expect(line([none]).contains("Nothing is chosen"))
        // Through iCloud, with no key: ready once the phone has asked Apple.
        let cloud = LinkPushState(cloud: true)
        var asked = LinkPushWish(); asked.cloud = true
        var asks = LinkPushWish(); asks.cloud = false
        #expect(line([asked], state: cloud).contains("while you are away") && line([asks], state: cloud).contains("Open AgentBar on your iPhone"))
        #expect(line([asked], state: LinkPushState(problem: PhoneNotes.words(.signedOut), cloud: false)).contains("Sign in"))
    }

    /// To be looked at: PHONE_PAGES_OUT names a folder. Nothing opens.
    @Test func thePagesAreDrawn() throws {
        guard let out = ProcessInfo.processInfo.environment["PHONE_PAGES_OUT"] else { return }
        for dark in [false, true] {
            let look = NSAppearance(named: dark ? .darkAqua : .aqua)
            func save(_ v: NSView, _ name: String) throws {
                let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
                v.cacheDisplay(in: v.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
            let pages: [(String, () -> NSStackView)] = [
                ("app-off", { self.page(.off) }), ("app-pair", { self.page(.pair) }), ("app-off-ntfy-gone", {
                    let gone = NtfyGone.none
                    gone.defaults.set(true, forKey: NtfyGone.toldKey)
                    return self.page(.off, gone: gone)
                }), ("app-off-paired", { self.page(.off, phones: Self.phone) }), ("app-code", { self.page(.code) }),
                ("app-paired", { self.page(.paired) }), ("app-more", { self.page(.paired, more: true) }),
                ("sharing-bare", { self.sharing(tool: nil, .init()) }),
                ("sharing-on", { self.sharing(tool: "/x", .init(on: true, engines: ["OrbStack"], engine: "OrbStack")) }),
            ]
            for (name, make) in pages {
                let stack = make()
                let page = objc_getAssociatedObject(stack, "page")
                if name == "app-code" {
                    (page as? PhoneAppPage)?.draw(code: QRCode.image("agentbar://pair?an-example-that-pairs-nothing"))
                }
                let size = stack.fittingSize, room = NSRect(x: 0, y: 0, width: size.width + 48, height: size.height + 48)
                let window = NSWindow(contentRect: room, styleMask: .borderless, backing: .buffered, defer: true)
                window.appearance = look
                let ground = NSBox(frame: room)
                ground.boxType = .custom; ground.borderWidth = 0; ground.fillColor = .textBackgroundColor
                stack.translatesAutoresizingMaskIntoConstraints = true
                stack.frame = NSRect(x: 24, y: 24, width: size.width, height: size.height)
                window.contentView?.addSubview(ground); window.contentView?.addSubview(stack)
                let all = try #require(window.contentView)
                all.layoutSubtreeIfNeeded()
                try save(all, name)
            }
            NSApplication.shared.appearance = look
            for p in [SettingsWindow.Page.phoneApp, .sharing] {
                #expect(SettingsWindow.shared.renderPageForVerification(p, to: URL(fileURLWithPath: out).appendingPathComponent("window-\(p.rawValue)-\(dark ? "dark" : "light").png")))
            }
        }
        NSApplication.shared.appearance = nil
    }
}
