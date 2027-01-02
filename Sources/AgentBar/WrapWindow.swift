import AppKit
import UniformTypeIdentifiers

/// Your Day: the recap, as one card in a small window of its own.
///
/// A window the person opens — from **Your Day…** in either menu or an
/// `agentbar://day` link — and nothing else ever does: a recap nobody asked for
/// would be a window unfolding on its own (CLAUDE.md rule 2). The card builds once
/// when it opens and then holds still; its clock runs only for those two seconds.
///
/// **Year** is AgentBar Wrapped (`WrappedView`): the same window, a run of slides
/// instead of one card, played once from the click or `agentbar://year` link that
/// opened it and stopped on the summary.
final class WrapWindow: NSObject, NSWindowDelegate {
    static let shared = WrapWindow()

    private var window: NSWindow?
    private var player: WrapCardView!
    private var wrapped: WrappedView!
    /// Wrapped is on screen rather than a day, a week or a month.
    private(set) var showingYear = false
    private var rangeControl: NSSegmentedControl!
    /// Which year, beside **Year**, once there is more than one.
    private var yearPicker: NSPopUpButton!
    private var pickedYear: Int?
    private var status: NSTextField!
    private var copyButton: NSButton!
    private var shareButton: NSButton!
    /// Off by default: a card you post should not name your private repositories.
    private var includeNames = false
    /// Off by default as well: what you spent is nobody's business but yours.
    private var includeSpend = false
    private var loading = 0

    private(set) var range: DayWrap.Range = .today

    /// More rows for the Share menu, built from the recap on screen — the hook a
    /// later feature (Replay of the longest run, `DayWrap.Longest.sessionId`)
    /// hangs its item on without this window knowing what it does. Each item is
    /// still only a click the person makes; nothing here opens on its own.
    var moreItems: ((DayWrap) -> [NSMenuItem])?

    private static let ranges: [DayWrap.Range] = [.today, .week, .month]

    func show(_ range: DayWrap.Range = .today) {
        leaveReplay()   // WrapWindow+Replay.swift
        leaveRewind()   // WrapWindow+Rewind.swift
        leaveUsage()    // WrapWindow+Usage.swift
        leavePage()     // WrapPage.swift
        if window == nil { build() }
        self.range = range
        showingYear = false
        rangeControl.selectedSegment = Self.ranges.firstIndex(of: range) ?? 0
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(player)
    }

    /// AgentBar Wrapped: this year, as far as the record goes, or the one picked beside it.
    func showYear() {
        leaveReplay()   // WrapWindow+Replay.swift
        leaveRewind()   // WrapWindow+Rewind.swift
        leaveUsage()    // WrapWindow+Usage.swift
        leavePage()     // WrapPage.swift
        if window == nil { build() }
        showingYear = true
        pickedYear = nil
        rangeControl.selectedSegment = Self.ranges.count
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(wrapped)
    }

    @objc func openFromMenu(_ sender: Any?) { show(.today) }

    /// The window, built if it was not yet — for the replay mode to borrow
    /// (WrapWindow+Replay.swift).
    var hostWindow: NSWindow {
        if window == nil { build() }
        return window!
    }

    /// The recap is read off the main queue — the transcripts behind the agent
    /// time can be megabytes — and the card builds once it is in.
    private func reload() {
        loading += 1
        let ticket = loading, range = self.range
        say("")
        player.isHidden = showingYear
        wrapped.isHidden = !showingYear
        let buckets = CostLedger.shared.snapshot
        let years = Wrapped.years(buckets: buckets), picked = pickedYear ?? years[0]
        yearPicker.isHidden = !showingYear || years.count < 2
        yearPicker.removeAllItems()
        yearPicker.addItems(withTitles: years.reversed().map(String.init))
        yearPicker.selectItem(withTitle: String(picked))
        if showingYear {
            player.stop()
            wrapped.load(.placeholder(year: picked))
            wrapped.stop()
            DispatchQueue.global(qos: .userInitiated).async {
                let year = Wrapped.load(.year(picked), buckets: buckets)
                DispatchQueue.main.async { [weak self] in
                    guard let self, ticket == self.loading else { return }
                    self.wrapped.load(year)
                    self.wrapped.play()
                }
            }
            return
        }
        wrapped.stop()
        player.load(.placeholder(range))
        player.finish()
        DispatchQueue.global(qos: .userInitiated).async {
            let wrap = DayWrap.load(range, buckets: buckets)
            DispatchQueue.main.async { [weak self] in
                guard let self, ticket == self.loading else { return }
                self.player.load(wrap)
                self.player.build()
            }
        }
    }

    // MARK: - Build

    private static let barHeight: CGFloat = 60

    private func build() {
        let size = WrapCardView.size
        let barHeight = Self.barHeight
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height + barHeight),
                         styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Your Day"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.backgroundColor = WrapStyle.paper
        w.appearance = NSAppearance(named: .aqua)
        w.delegate = self
        w.center()

        player = WrapCardView(frame: NSRect(origin: NSPoint(x: 0, y: barHeight), size: size))
        player.autoresizingMask = [.width, .height]
        wrapped = WrappedView(frame: player.frame)
        wrapped.autoresizingMask = [.width, .height]
        wrapped.isHidden = true

        // The bar: which recap on the left, what to do with it on the right — two
        // buttons, with every way out of the window behind the second.
        rangeControl = NSSegmentedControl(labels: ["Today", "Week", "Month", "Year"], trackingMode: .selectOne,
                                          target: self, action: #selector(rangeChanged))
        rangeControl.segmentStyle = .rounded
        rangeControl.controlSize = .regular
        rangeControl.setWidth(52, forSegment: 0)
        rangeControl.setWidth(48, forSegment: 1)
        rangeControl.setWidth(52, forSegment: 2)
        rangeControl.setWidth(44, forSegment: 3)
        rangeControl.setToolTip("The last 30 days", forSegment: 2)
        rangeControl.setToolTip("AgentBar Wrapped: a year, from where AgentBar's record begins", forSegment: 3)

        yearPicker = NSPopUpButton(frame: .zero, pullsDown: false)
        yearPicker.controlSize = .regular
        yearPicker.target = self
        yearPicker.action = #selector(yearChanged)
        yearPicker.toolTip = "Which year"
        yearPicker.setAccessibilityLabel("Which year")
        yearPicker.isHidden = true

        copyButton = NSButton(title: "Copy", target: self, action: #selector(copyCard))
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .regular
        copyButton.toolTip = "Copy the card as an image (⌘C)"
        shareButton = NSButton(title: "Share", image: NSImage(systemSymbolName: "square.and.arrow.up",
                                                              accessibilityDescription: nil)!,
                               target: self, action: #selector(showShareMenu(_:)))
        shareButton.imagePosition = .imageLeading
        shareButton.bezelStyle = .rounded
        shareButton.controlSize = .regular
        shareButton.toolTip = "Save the card or a video of it, or send it somewhere"

        status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [rangeControl, yearPicker, status, spacer, copyButton, shareButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.setCustomSpacing(12, after: yearPicker)
        bar.translatesAutoresizingMaskIntoConstraints = false

        // A hairline between the card and the bar, the card's own.
        let line = NSBox(frame: NSRect(x: 16, y: barHeight - 1, width: size.width - 32, height: 1))
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = WrapStyle.hairline
        line.autoresizingMask = [.width]

        let content = NSView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height + barHeight))
        content.addSubview(player)
        content.addSubview(wrapped)
        content.addSubview(bar)
        content.addSubview(line)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: barHeight),
        ])
        w.contentView = content
        w.contentAspectRatio = NSSize(width: size.width, height: size.height + barHeight)
        window = w
        player.onCopy = { [weak self] in self?.copyCard() }
        wrapped.onCopy = { [weak self] in self?.copyCard() }
    }

    /// Everything that takes the card somewhere, in one menu.
    @objc private func showShareMenu(_ sender: NSButton) {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, _ symbol: String, _ shape: String? = nil) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            i.representedObject = shape
            menu.addItem(i)
        }
        item("Share…", #selector(shareCard), "square.and.arrow.up")
        menu.addItem(.separator())
        if showingYear {
            item("Save Card…", #selector(saveWrappedCard), "photo")
            item("Save Wrapped as Video…", #selector(saveWrappedVideo), "film")
            item("Save Agent Arena…", #selector(saveArena), "chart.bar.xaxis")
            menu.addItem(.separator())
            menu.addItem(namesItem())
            menu.addItem(spendItem())
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
            return
        }
        item("Save Image…", #selector(saveImageShape(_:)), "photo", "story")
        item("Save Square Image…", #selector(saveImageShape(_:)), "square", "square")
        item("Save Video…", #selector(saveVideo), "film")
        item("Save GIF…", #selector(saveGIF), "sparkles.rectangle.stack")
        menu.addItem(.separator())
        // The Trust Receipt: the same recap as a till slip — what the agents did,
        // what was decided, what was stopped.
        item("Save Receipt…", #selector(saveReceipt), "doc.plaintext")
        item("Copy Receipt", #selector(copyReceipt), "doc.on.doc")
        item("Save Agent Arena…", #selector(saveArena), "chart.bar.xaxis")
        if let more = moreItems?(player.wrap), !more.isEmpty {
            menu.addItem(.separator())
            more.forEach(menu.addItem)
        }
        menu.addItem(.separator())
        menu.addItem(namesItem())
        menu.addItem(spendItem())
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func namesItem() -> NSMenuItem {
        let names = NSMenuItem(title: "Include Project Names", action: #selector(toggleNames), keyEquivalent: "")
        names.target = self
        names.state = includeNames ? .on : .off
        names.toolTip = "Off by default: a card you post should not name your private repositories."
        return names
    }

    private func spendItem() -> NSMenuItem {
        let spend = NSMenuItem(title: "Include Estimated Spend", action: #selector(toggleSpend), keyEquivalent: "")
        spend.target = self
        spend.state = includeSpend ? .on : .off
        spend.toolTip = "Off by default: the card you share leaves out what your agents' tokens would cost on the API."
        return spend
    }

    @objc private func toggleNames() { includeNames.toggle() }
    @objc private func toggleSpend() { includeSpend.toggle() }

    // MARK: - Window

    func windowWillClose(_ notification: Notification) { player.stop(); wrapped.stop() }
    func windowDidMiniaturize(_ notification: Notification) { player.stop(); wrapped.stop() }

    @objc private func rangeChanged() {
        showingYear = rangeControl.selectedSegment == Self.ranges.count
        if !showingYear {
            range = Self.ranges.indices.contains(rangeControl.selectedSegment)
                ? Self.ranges[rangeControl.selectedSegment] : .today
        }
        reload()
        window?.makeFirstResponder(showingYear ? wrapped : player)
    }

    @objc private func yearChanged() {
        pickedYear = yearPicker.titleOfSelectedItem.flatMap { Int($0) }
        reload()
        window?.makeFirstResponder(wrapped)
    }

    // MARK: - Export

    /// The recap as it leaves the Mac: without project names, tasks and money unless
    /// the menu's two ticks say otherwise.
    private var exported: DayWrap { player.wrap.leaving(names: includeNames, spend: includeSpend) }

    /// Nothing leaves the Mac before the numbers are in: a copied placeholder would
    /// be a recap of nothing.
    private var ready: Bool {
        let pending = showingYear ? wrapped.wrap.pending : player.wrap.pending
        if pending { say("Still adding up — one moment.") }
        return !pending
    }

    /// Wrapped as it leaves the Mac, by the same two.
    private var exportedYear: Wrapped { wrapped.wrap.leaving(names: includeNames, spend: includeSpend) }

    /// The card on screen as a PNG: Your Day's, or Wrapped's summary.
    private func cardPNG() -> Data? {
        let rep = showingYear ? WrappedExport.summaryCard(exportedYear) : WrapExport.card(exported, shape: .story)
        return rep.flatMap(WrapExport.png)
    }

    @objc private func saveWrappedCard() {
        guard ready else { return }
        let year = exportedYear
        save(name: fileName("png"), type: .png) { url in
            guard let rep = WrappedExport.summaryCard(year), let data = WrapExport.png(rep) else {
                throw WrapExport.ExportError("the card could not be drawn")
            }
            try data.write(to: url)
        }
    }

    /// The MP4, and the GIF beside it under the same name.
    @objc private func saveWrappedVideo() {
        guard ready else { return }
        let year = exportedYear
        save(name: fileName("mp4"), type: .mpeg4Movie) { [weak self] url in
            try WrappedExport.writeVideo(year, to: url) { p in
                DispatchQueue.main.async { self?.say("Rendering video and GIF… \(Int(p * 100)) %") }
            }
        }
    }

    /// The Agent Arena over what is on screen: the year's from its day lines; a
    /// day's, a week's or a month's read from the journals when asked for.
    @objc private func saveArena() {
        guard ready else { return }
        let year = showingYear ? wrapped.wrap : nil
        let range = self.range, end = player.wrap.end
        save(name: fileName("png", " arena"), type: .png) { url in
            let arena: AgentArena, title: String, span: String
            if let year {
                arena = year.arena
                title = "Agent Arena · \(year.year)"
                span = year.partial ? "On this Mac, since \(Wrapped.shortDate(year.since ?? year.start, in: year.timeZone))."
                    : "On this Mac, in \(year.year)."
            } else {
                arena = AgentArena.load(range, now: end)
                title = "Agent Arena · " + (range == .today ? "Today" : range == .week ? "Week" : "Month")
                span = range == .today ? "On this Mac, today." : "On this Mac, the last \(range.days) days."
            }
            guard let rep = WrappedExport.arenaCard(arena, title: title, span: span),
                  let data = WrapExport.png(rep) else {
                throw WrapExport.ExportError("the arena could not be drawn")
            }
            try data.write(to: url)
        }
    }

    @objc private func copyCard() {
        guard ready, let data = cardPNG() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        say("Card copied — paste it anywhere.")
    }

    @objc private func saveImageShape(_ sender: NSMenuItem) {
        guard ready else { return }
        let shape: WrapExport.Shape = sender.representedObject as? String == "square" ? .square : .story
        let wrap = exported
        save(name: fileName("png", shape == .square ? "-square" : ""), type: .png) { url in
            guard let rep = WrapExport.card(wrap, shape: shape), let data = WrapExport.png(rep) else {
                throw WrapExport.ExportError("the card could not be drawn")
            }
            try data.write(to: url)
        }
    }

    @objc private func saveReceipt() {
        guard ready else { return }
        let wrap = exported
        save(name: fileName("png", " receipt"), type: .png) { url in
            guard let rep = ReceiptRenderer.bitmap(wrap), let data = WrapExport.png(rep) else {
                throw WrapExport.ExportError("the receipt could not be drawn")
            }
            try data.write(to: url)
        }
    }

    @objc private func copyReceipt() {
        guard ready, let rep = ReceiptRenderer.bitmap(exported), let data = WrapExport.png(rep) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        say("Receipt copied — paste it anywhere.")
    }

    @objc private func saveVideo() {
        guard ready else { return }
        let wrap = exported
        save(name: fileName("mp4"), type: .mpeg4Movie) { [weak self] url in
            try WrapExport.writeMP4(wrap, to: url) { p in
                DispatchQueue.main.async { self?.say("Rendering video… \(Int(p * 100)) %") }
            }
        }
    }

    @objc private func saveGIF() {
        guard ready else { return }
        let wrap = exported
        save(name: fileName("gif"), type: .gif) { [weak self] url in
            try WrapExport.writeGIF(wrap, to: url) { p in
                DispatchQueue.main.async { self?.say("Rendering GIF… \(Int(p * 100)) %") }
            }
        }
    }

    @objc private func shareCard() {
        guard ready, let data = cardPNG() else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName("png"))
        guard (try? data.write(to: url)) != nil else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: shareButton.bounds, of: shareButton, preferredEdge: .minY)
    }

    private func fileName(_ ext: String, _ suffix: String = "") -> String {
        if showingYear { return "AgentBar Wrapped \(wrapped.wrap.year)\(suffix).\(ext)" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: Date(timeIntervalSince1970: player.wrap.end))
        return "AgentBar \(range == .today ? "day" : range.rawValue) \(day)\(suffix).\(ext)"
    }

    /// A save panel, then the work off the main thread, then what happened.
    private func save(name: String, type: UTType, work: @escaping (URL) throws -> Void) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.setBusy(true)
            self?.say("Rendering…")
            DispatchQueue.global(qos: .userInitiated).async {
                let error: Error?
                do { try work(url); error = nil } catch let e { error = e }
                DispatchQueue.main.async {
                    self?.setBusy(false)
                    if let error {
                        self?.say("Not saved: \(error.localizedDescription)")
                    } else {
                        let gif = url.deletingPathExtension().appendingPathExtension("gif")
                        let both = url.pathExtension == "mp4" && self?.showingYear == true
                            && FileManager.default.fileExists(atPath: gif.path)
                        self?.say(both ? "Saved \(url.lastPathComponent) and \(gif.lastPathComponent)"
                                       : "Saved \(url.lastPathComponent)")
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
        }
    }

    private func say(_ s: String) { status?.stringValue = s }

    private func setBusy(_ busy: Bool) {
        copyButton.isEnabled = !busy
        shareButton.isEnabled = !busy
    }

    /// The window with its card finished, drawn to a file without putting it on
    /// screen.
    func renderForVerification(_ wrap: DayWrap, to url: URL) -> Bool {
        if window == nil { build() }
        player.load(wrap)
        player.finish()
        guard let view = window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.wantsLayer = true
        view.layer?.backgroundColor = WrapStyle.paper.cgColor
        view.cacheDisplay(in: view.bounds, to: rep)
        return (try? rep.representation(using: .png, properties: [:])?.write(to: url)) != nil
    }
}

/// The card: it builds when the window opens and then holds. A click — or
/// Space — builds it again; Esc closes; ⌘C copies.
final class WrapCardView: NSView {
    static let size = NSSize(width: 405, height: 720)

    private(set) var wrap = DayWrap.placeholder(.today)
    private var t: Double = WrapRenderer.buildSeconds
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    var onCopy: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var isBuilding: Bool { timer != nil }

    func load(_ w: DayWrap) {
        wrap = w
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(Self.spoken(w))
        needsDisplay = true
    }

    /// What VoiceOver reads: the card's facts as a sentence each.
    static func spoken(_ w: DayWrap) -> String {
        if w.pending { return "\(w.range.title) with agents. Adding it up." }
        guard !w.isEmpty else { return "\(w.range.title) with agents. Nothing has finished yet." }
        var parts = ["\(w.range.title) with agents. You were \(w.persona.title). \(w.persona.reason)"]
        if w.timed > 0 { parts.append("\(HistoryDigest.duration(w.agentSeconds)) of agent time.") }
        for t in WrapRenderer.tileFacts(w).prefix(4) {
            parts.append("\(t.caption): \(t.value)\(t.second.map { " " + $0.0 } ?? ""), \(t.detail).")
        }
        return parts.joined(separator: " ")
    }

    /// Builds the card from nothing — or, under Reduce Motion, shows it finished.
    func build() {
        stop()
        guard !reduceMotion else { return finish() }
        t = 0
        last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        needsDisplay = true
    }

    /// The finished card, at once.
    func finish() {
        stop()
        t = WrapRenderer.buildSeconds
        needsDisplay = true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        t += min(0.1, now - last)
        last = now
        if t >= WrapRenderer.buildSeconds { return finish() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let done = t >= WrapRenderer.buildSeconds
        WrapRenderer.draw(at: t, wrap: wrap, size: bounds.size, in: ctx, still: done)
    }

    override func mouseUp(with event: NSEvent) { build() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: build()                               // Space
        case 53: window?.performClose(nil)             // Esc
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" { onCopy?() }
            else { super.keyDown(with: event) }
        }
    }
}
