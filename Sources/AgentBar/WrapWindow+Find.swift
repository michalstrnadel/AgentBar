import AppKit

/// Old conversations, in Your Day's window: one field, what was found, and the conversation
/// itself at the line that matched. Opened by a click or ⌘F in the launcher, never by itself
/// (CLAUDE.md rule 2). It reads; there is nothing here to answer, resume or change.
extension WrapWindow {
    func showFind(_ words: String = "") {
        let page = FindPage()
        let field = NSSearchField()
        field.placeholderString = "What was said, or a project"
        field.stringValue = words
        field.controlSize = .regular
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        field.target = page
        field.action = #selector(FindPage.typed(_:))
        // Looked for as it is typed; the field itself waits for a pause.
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = false
        let pane = showPage(page, title: "Old Conversations") { $0.controls.addArrangedSubview(field) }
        page.pane = pane
        page.look(words)
        pane.window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (words as NSString).length, length: 0)
    }

    @objc func openFindFromMenu(_ sender: Any?) { showFind() }
}

extension MenuBuilder {
    static func findRow() -> NSMenuItem {
        let item = NSMenuItem(title: "Search Old Conversations…", action: #selector(WrapWindow.openFindFromMenu(_:)), keyEquivalent: "")
        item.target = WrapWindow.shared
        item.image = NSImage(systemSymbolName: "text.magnifyingglass", accessibilityDescription: nil)
        item.toolTip = "Find what you or an agent said, in any project"
        return item
    }
}

final class FindPage: WrapDrawnPage {
    weak var pane: WrapPagePane?
    var found: LinkFound? { didSet { needsDisplay = true } }
    /// The conversation being read, and which of the found ones it is.
    private(set) var open: LinkOldHit?
    private(set) var talk: LinkOldTalk?
    private(set) var asked = ""
    private var search: OldTalks.Search?
    private let talks: OldTalks
    private let body = NSTextView(frame: .zero)
    private var reading = false

    init(_ talks: OldTalks = .shared) {
        self.talks = talks
        super.init(frame: .zero)
        body.isEditable = false
        body.isSelectable = true
        body.drawsBackground = false
        body.textContainerInset = .zero
        body.textContainer?.lineFragmentPadding = 0
        body.textContainer?.widthTracksTextView = true
        body.isVerticallyResizable = false
        body.isHidden = true
        addSubview(body)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The window was given back to another page.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { search?.cancel(); search = nil }
    }

    // MARK: - Looking

    @objc func typed(_ sender: NSSearchField) {
        guard sender.stringValue == asked else { look(sender.stringValue); return }
        // Return on words already looked for opens the first.
        if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.keyCode == 36, talk == nil, let h = found?.hits.first { read(h) }
    }

    func look(_ words: String) {
        search?.cancel(); search = nil
        asked = words
        close()
        guard LinkWords.enough(words) else { found = nil; pane?.relayout(); return }
        found = LinkFound(words: words)
        search = talks.search(words) { [weak self] f in
            guard let self, f.words == self.asked else { return }
            self.found = f
            self.pane?.relayout()
        }
    }

    // MARK: - Reading

    func read(_ h: LinkOldHit, _ ask: LinkOldAsk? = nil) {
        guard !reading else { return }
        reading = true
        let ask = ask ?? LinkOldAsk(id: h.id, at: h.at), talks = self.talks, words = asked
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let page = talks.page(ask)
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                // Something else is looked for by now.
                if words == self.asked { self.show(page, of: h) }
            }
        }
    }

    /// A page of it, or the next one joined to what is there. Internal for the tests.
    func show(_ p: LinkOldTalk, of h: LinkOldHit) {
        let first = open != h || talk == nil
        open = h
        talk = first ? p : talk?.joined(p) ?? p
        body.isHidden = false
        body.textStorage?.setAttributedString(Self.words(talk!, h, asked))
        pane?.relayout()
        needsDisplay = true
        guard first else { return }
        guard let r = foundRange(), let l = body.layoutManager, let c = body.textContainer else { scroll(.zero); return }
        l.ensureLayout(for: c)
        let box = l.boundingRect(forGlyphRange: l.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: c)
        scroll(NSPoint(x: 0, y: max(0, body.frame.minY + box.minY - 120)))
    }

    private func close() {
        open = nil; talk = nil
        body.isHidden = true
        body.string = ""
        scroll(.zero)
    }

    @objc private func back() { close(); pane?.relayout(); needsDisplay = true }

    private static let foundKey = NSAttributedString.Key("AgentBarFound")
    private func foundRange() -> NSRange? {
        var r: NSRange?
        body.textStorage?.enumerateAttribute(Self.foundKey, in: NSRange(location: 0, length: body.textStorage?.length ?? 0)) { v, at, stop in
            if v != nil { r = at; stop.pointee = true }
        }
        return r
    }

    /// Who said it over what was said; the work between as quiet lines, its output left out.
    static func words(_ t: LinkOldTalk, _ h: LinkOldHit, _ asked: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var who: LinkTalk.Line.Kind?
        func add(_ s: String, _ font: NSFont, _ colour: NSColor, before: CGFloat, _ more: [NSAttributedString.Key: Any] = [:]) {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = before
            p.lineSpacing = 2
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour, .paragraphStyle: p]
            a.merge(more) { $1 }
            out.append(NSAttributedString(string: s + "\n", attributes: a))
        }
        for l in t.lines {
            switch l.kind {
            case .you, .said:
                if who != l.kind {
                    let when = l.ts.map { ", " + WrapDrawnPage.when(Date(timeIntervalSince1970: $0)) } ?? ""
                    add((l.kind == .you ? "You" : h.agentName) + when, .systemFont(ofSize: 11.5, weight: .semibold), WrapStyle.secondary, before: who == nil ? 0 : 18)
                }
                let from = out.length
                add(l.text, .systemFont(ofSize: 13), WrapStyle.ink, before: 4, l.id == t.found ? [foundKey: true] : [:])
                if l.id == t.found {
                    for r in LinkWords.ranges(of: asked, in: l.text) {
                        let n = NSRange(r, in: l.text)
                        out.addAttribute(.backgroundColor, value: WrapStyle.ink.withAlphaComponent(0.14), range: NSRange(location: from + n.location, length: n.length))
                    }
                }
                who = l.kind
            case .tool:
                add(l.verb + " " + (l.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""), .monospacedSystemFont(ofSize: 11, weight: .regular), WrapStyle.tertiary, before: 6)
            case .failed: add("That failed", .systemFont(ofSize: 11.5), WrapStyle.secondary, before: 2)
            case .output: break
            }
        }
        return out
    }

    // MARK: - Height

    private static let row: CGFloat = 78
    private static let top: CGFloat = 8

    override func fittingHeight(width: CGFloat) -> CGFloat {
        let w = width - margin * 2
        guard let t = talk else { return max(480, Self.top + 70 + CGFloat(found?.hits.count ?? 0) * Self.row + 60) }
        guard let l = body.layoutManager, let c = body.textContainer else { return 480 }
        body.setFrameSize(NSSize(width: w, height: 10))
        l.ensureLayout(for: c)
        let h = ceil(l.usedRect(for: c).height)
        body.frame = NSRect(x: margin, y: Self.top + (t.earlier == nil ? 92 : 122), width: w, height: h)
        return max(480, body.frame.maxY + (t.later == nil ? 40 : 76))
    }

    // MARK: - Drawing

    override func drawPage(width w: CGFloat) {
        defer { window?.invalidateCursorRects(for: self) }
        if let open, let talk { conversation(open, talk, w); return }
        var y = Self.top
        y += text("Old conversations", .systemFont(ofSize: 22, weight: .semibold), WrapStyle.ink, y: y, width: w)
        y += 8
        guard let f = found else {
            text("Search what you and your agents have said on this Mac. Accents and capitals do not matter.", .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w)
            return
        }
        y += text(Self.said(f), .systemFont(ofSize: 12), WrapStyle.secondary, y: y, width: w)
        y += 18
        for h in f.hits {
            let rect = CGRect(x: margin - 10, y: y - 8, width: w + 20, height: Self.row - 6)
            if hovered == hotspots.count {
                WrapStyle.hairline.withAlphaComponent(0.6).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            }
            hotspots.append((rect, { [weak self] in self?.read(h) }))
            let bold = NSFont.systemFont(ofSize: 13, weight: .semibold), when = WrapDrawnPage.day(h.ts), ww = textWidth(when, .systemFont(ofSize: 12))
            let name = h.project.isEmpty ? h.agentName : h.project, nw = min(textWidth(name, bold), w - ww - 150)
            text(name, bold, WrapStyle.ink, y: y, width: nw + 2, oneLine: true)
            if !h.project.isEmpty { text(h.agentName, .systemFont(ofSize: 12), WrapStyle.secondary, x: margin + nw + 10, y: y + 1, width: 130, oneLine: true) }
            text(when, .systemFont(ofSize: 12), WrapStyle.secondary, y: y + 1, width: w, align: .right, oneLine: true)
            line(h, f.words, y: y + 21, width: w)
            y += Self.row
        }
    }

    static func said(_ f: LinkFound) -> String {
        if let m = f.missing { return m }
        let n = f.hits.count
        if n == 0 { return f.done ? (f.short ? "Nothing yet, and it was taking long. Try a rarer word." : "Not said in any conversation on this Mac.") : "Looking…" }
        if f.done, f.short { return "The latest \(n). Add a word to narrow it down." }
        return "\(n) conversation\(n == 1 ? "" : "s")" + (f.done ? "" : ", still looking…")
    }

    private func line(_ h: LinkOldHit, _ words: String, y: CGFloat, width: CGFloat) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        let s = NSMutableAttributedString(string: (h.mine ? "You: " : "") + h.line, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: WrapStyle.secondary, .paragraphStyle: p])
        for r in LinkWords.ranges(of: words, in: h.line) {
            let n = NSRange(r, in: h.line)
            s.addAttributes([.foregroundColor: WrapStyle.ink, .font: NSFont.systemFont(ofSize: 12, weight: .semibold)], range: NSRange(location: n.location + (h.mine ? 5 : 0), length: n.length))
        }
        s.draw(with: NSRect(x: margin, y: y, width: width, height: 34), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func conversation(_ h: LinkOldHit, _ t: LinkOldTalk, _ w: CGFloat) {
        link("‹ All results", y: Self.top) { [weak self] in self?.back() }
        text(h.project.isEmpty ? h.agentName : h.project, .systemFont(ofSize: 22, weight: .semibold), WrapStyle.ink, y: Self.top + 26, width: w, oneLine: true)
        text(t.missing ?? "\(h.agentName), \(WrapDrawnPage.day(h.ts))", .systemFont(ofSize: 12), WrapStyle.secondary, y: Self.top + 58, width: w, oneLine: true)
        if let e = t.earlier { link("Earlier", y: Self.top + 90) { [weak self] in self?.read(h, LinkOldAsk(id: h.id, at: e, part: .before)) } }
        if let l = t.later { link("Later", y: body.frame.maxY + 18) { [weak self] in self?.read(h, LinkOldAsk(id: h.id, at: l, part: .after)) } }
    }

    private func link(_ s: String, y: CGFloat, _ go: @escaping () -> Void) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium), wide = textWidth(s, font)
        text(s, font, hovered == hotspots.count ? WrapStyle.ink : WrapStyle.secondary, y: y, width: wide + 4, oneLine: true)
        hotspots.append((CGRect(x: margin - 8, y: y - 6, width: wide + 20, height: 28), go))
    }
}

extension WrapDrawnPage {
    /// "14:02" today, "Thu 18 Dec" before, with the year once it is another one.
    static func day(_ ts: Double, now: Date = Date()) -> String {
        let d = Date(timeIntervalSince1970: ts), c = Calendar.current
        if c.isDate(d, inSameDayAs: now) { return clock.string(from: d) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = c.isDate(d, equalTo: now, toGranularity: .year) ? "EEE d MMM" : "d MMM yyyy"
        return f.string(from: d)
    }
}
