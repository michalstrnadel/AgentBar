import Cocoa

/// The edge island drawn to files, stage by stage and frame by frame, so its shape
/// and its motion can be looked at without a screen to put it on.
enum EdgeRender {
    private static let canvas = NSSize(width: 640, height: 500)
    /// Strips look closer: the same island in a smaller window.
    private static let closeUp = NSSize(width: 330, height: 370)
    private static let scale: CGFloat = 2
    private static let frame: CGFloat = 1.0 / 60

    /// Writes a sheet of every stage per side, the cards' edge cases, and a strip
    /// for each move. False if any file could not be written.
    static func renderForVerification(to dir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var ok = true
        func write(_ name: String, _ cells: [Cell], columns: Int) {
            ok = sheet(cells, columns: columns, to: dir.appendingPathComponent(name + ".png")) && ok
        }
        for side in [IslandPlacement.right, .left] {
            write("stages-\(side.rawValue)", stages(side), columns: 4)
        }
        write("cards", cards(), columns: 4)
        for side in [IslandPlacement.right, .left] {
            write("motion-open-\(side.rawValue)", opening(side), columns: 6)
        }
        write("motion-slide", sliding(), columns: 6)
        write("motion-full", unfolding(), columns: 4)
        write("motion-close", closing(), columns: 6)
        write("motion-interrupted", interrupted(), columns: 6)
        return film(to: dir.appendingPathComponent("film")) && ok
    }

    // MARK: - Scenes

    private struct Cell { let caption: String; let image: NSImage }

    private static let ids = ["claude", "codex", "copilot"]

    private static func colours(_ ids: [String]) -> [NSColor] {
        ids.map { IconRenderer.legibleOnDark(Agent.byID($0).brand) }
    }

    private static func clawd(_ scene: ClawdScene, _ i: Int = 0) -> NSImage? {
        let loop = IconRenderer.shared.sprite(for: Agent.byID("claude")).scenes[scene]?.color ?? []
        return loop.isEmpty ? nil : loop[i % loop.count]
    }

    private static func view(_ side: IslandPlacement, waiting: Bool = false,
                             agents: [String] = ids, canvas: NSSize = canvas) -> EdgeRailView {
        let view = EdgeRailView(side: side)
        view.reduceMotion = { false }
        view.frame = NSRect(origin: .zero, size: canvas)
        view.setDots(colours(agents))
        view.setNub(mark: clawd(waiting ? .approve : .type, 3), count: 5, waiting: waiting)
        let used: [Double?] = [73, 21, nil, 84, 97, 0, nil, 50, 12]
        view.setRings(agents.enumerated().map { i, id in
            let waits = waiting && i == 0
            let used = used[i % used.count]
            return EdgeRing(agentID: id, name: Agent.byID(id).name, usedPercent: used,
                            caption: waits ? "approve?" : used.map(EdgeRing.percent) ?? "idle", waiting: waits)
        })
        for id in agents {
            let sprite = IconRenderer.shared.sprite(for: Agent.byID(id))
            let mark = id == "claude" ? clawd(waiting ? .approve : .type, 3)
                : waiting ? sprite.colorFrames[3] : sprite.restingColor
            if let mark { view.setMark(mark, for: id) }
        }
        return view
    }

    private static func usage(_ id: String, pinned: Bool = false) -> EdgeUsageCard {
        let now = Date()
        let claude = id == "claude"
        let reading = UsageCenter.Reading(provider: "", text: "", windows: [
            UsageWindow(name: "5h", usedPercent: claude ? 73 : 21, resetsAt: now.addingTimeInterval(7_200)),
            UsageWindow(name: "weekly", usedPercent: claude ? 39 : 12, resetsAt: now.addingTimeInterval(4 * 86_400)),
        ])
        return EdgeUsageCard(name: Agent.byID(id).name, model: claude ? "Opus 5.5" : "GPT-6.3 Astra",
                             reading: reading, stateLine: "Working", pinned: pinned, onPin: {})
    }

    /// A stand-in of a given size, with its own edge drawn so a bad clip shows.
    private static func block(_ size: NSSize, _ words: String) -> NSView {
        let view = NSTextField(wrappingLabelWithString: words)
        view.textColor = .white
        view.font = .systemFont(ofSize: 13)
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        host.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        host.layer?.borderWidth = 1
        view.frame = host.bounds.insetBy(dx: 20, dy: 16)
        host.addSubview(view)
        return host
    }

    private static func show(_ view: EdgeRailView, _ stage: EdgeRailView.Stage, _ card: NSView? = nil,
                             animated: Bool = false) {
        view.setStage(stage, card: card, cardSize: card?.frame.size ?? .zero, animated: animated)
    }

    private static func stages(_ side: IslandPlacement) -> [Cell] {
        [false, true].flatMap { dark -> [Cell] in
            func cell(_ caption: String, _ view: EdgeRailView, _ stage: EdgeRailView.Stage, _ card: NSView? = nil) -> Cell {
                show(view, stage, card)
                return Cell(caption: caption, image: picture(view, dark: dark, side: side))
            }
            let none = view(side)
            none.setDots([])
            let approval = NSSize(width: 356, height: 178)
            return [
                cell("dot, one agent", view(side, agents: ["claude"]), .dot),
                cell("dot, three agents", view(side), .dot),
                cell("dot, nothing running", none, .dot),
                cell("nub", view(side), .nub),
                cell("nub, waiting", view(side, waiting: true), .nub),
                cell("rail", view(side), .rail),
                cell("card", view(side), .card(agentID: "claude"), usage("claude")),
                cell("card, middle ring, pinned", view(side), .card(agentID: "codex"), usage("codex", pinned: true)),
                cell("approval", view(side, waiting: true), .card(agentID: "claude"), block(approval, "356 × 178")),
                cell("full, taller than the rail", view(side), .full,
                     block(NSSize(width: 460, height: 380), "460 × 380")),
                cell("full, taller than the window", view(side), .full,
                     block(NSSize(width: 460, height: 900), "460 × 900")),
                cell("every agent", view(side, agents: Agent.all.map(\.id)), .rail),
            ]
        }
    }

    private static func cards() -> [Cell] {
        let now = Date()
        func window(_ name: String, _ used: Double, _ hours: Double?) -> UsageWindow {
            UsageWindow(name: name, usedPercent: used, resetsAt: hours.map { now.addingTimeInterval($0 * 3600) })
        }
        func cell(_ caption: String, _ name: String, _ model: String?, _ reading: UsageCenter.Reading?,
                  state: String = "Idle for 12 min") -> Cell {
            let v = view(.right)
            show(v, .card(agentID: "copilot"), EdgeUsageCard(name: name, model: model, reading: reading,
                                                             stateLine: state, pinned: false, onPin: {}))
            return Cell(caption: caption, image: picture(v, dark: false, side: .right))
        }
        typealias R = UsageCenter.Reading
        return [
            cell("one window", "Codex", "GPT-6.3", R(provider: "", text: "", windows: [window("5h", 0, 4)])),
            cell("first expired", "Claude", "Opus 5.5",
                 R(provider: "", text: "", windows: [window("5h", 90, -1), window("weekly", 100, 90)])),
            cell("no limit", "Copilot", nil, R(provider: "", text: "2.4 AIU today")),
            cell("no limit, and why", "Claude", "Sonnet 5",
                 R(provider: "", text: "~654k tok this 5h block · resets 12:00", note: "waiting on Keychain permission")),
            cell("no reading", "Gemini", "gemini-3-pro", nil),
            cell("long name and model", "Antigravity Enterprise Preview", "gemini-3.1-pro-experimental-0914",
                 R(provider: "", text: "", windows: [window("5h", 12, nil), window("weekly", 4, 30)])),
            cell("long sentence", "My own agent", nil, nil,
                 state: "Waiting for the integration tests of the payments service to finish on the build machine"),
        ]
    }

    // MARK: - Strips

    /// Steps `view` and keeps every `stride`th frame, until it rests.
    private static func run(_ view: EdgeRailView, dark: Bool, side: IslandPlacement = .right,
                            stride: Int = 3, limit: Int = 60) -> [Cell] {
        var out = [Cell(caption: "0 ms", image: picture(view, dark: dark, side: side))]
        for i in 1...limit {
            view.advance(by: frame)
            if i % stride == 0 || !view.moving {
                out.append(Cell(caption: "\(Int((CGFloat(i) * frame * 1000).rounded())) ms"
                                    + (view.moving ? "" : ", at rest"),
                                image: picture(view, dark: dark, side: side)))
            }
            if !view.moving { break }
        }
        return out
    }

    private static func opening(_ side: IslandPlacement) -> [Cell] {
        [false, true].flatMap { dark -> [Cell] in
            let v = view(side, canvas: closeUp)
            show(v, .dot)
            show(v, .nub, animated: true)
            var cells = run(v, dark: dark, side: side, stride: 2)
            show(v, .rail, animated: true)
            cells += run(v, dark: dark, side: side)
            show(v, .card(agentID: "codex"), usage("codex"), animated: true)
            return cells + run(v, dark: dark, side: side)
        }
    }

    private static func sliding() -> [Cell] {
        [false, true].flatMap { dark -> [Cell] in
            let v = view(.right, canvas: closeUp)
            show(v, .card(agentID: "claude"), usage("claude"))
            show(v, .card(agentID: "codex"), usage("codex"), animated: true)
            return run(v, dark: dark, stride: 1)
        }
    }

    /// A click on a ring: the card becomes the full panel.
    private static func unfolding() -> [Cell] {
        let v = view(.right)
        show(v, .card(agentID: "codex"), usage("codex"))
        show(v, .full, block(NSSize(width: 460, height: 380), "460 × 380"), animated: true)
        return run(v, dark: false, stride: 2)
    }

    private static func closing() -> [Cell] {
        [false, true].flatMap { dark -> [Cell] in
            let v = view(.right, canvas: closeUp)
            show(v, .card(agentID: "codex"), usage("codex"))
            show(v, .dot, animated: true)
            return run(v, dark: dark, stride: 1)
        }
    }

    /// Opened, changed its mind halfway, and opened again.
    private static func interrupted() -> [Cell] {
        let v = view(.right, canvas: closeUp)
        show(v, .nub)
        show(v, .card(agentID: "codex"), usage("codex"), animated: true)
        var cells = run(v, dark: false, stride: 2, limit: 10)
        show(v, .nub, animated: true)
        cells += run(v, dark: false, stride: 1, limit: 4)
        show(v, .card(agentID: "claude"), usage("claude"), animated: true)
        return cells + run(v, dark: false, stride: 2)
    }

    // MARK: - Film

    /// One visit to the edge as numbered frames, 30 a second, for ffmpeg: the pointer
    /// arrives, the rail opens, the card goes from one agent to the next, all closes.
    private static func film(to dir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = NSSize(width: 520, height: 400)
        let v = view(.right, canvas: size)
        show(v, .dot)
        let claude = usage("claude")
        let codex = EdgeUsageCard(name: "Codex", model: nil, reading: UsageCenter.Reading(
            provider: "", text: "", windows: [
                UsageWindow(name: "5h", usedPercent: 21, resetsAt: Date().addingTimeInterval(9_000)),
                UsageWindow(name: "weekly", usedPercent: 12, resetsAt: Date().addingTimeInterval(4 * 86_400)),
            ]), stateLine: "Working", pinned: false, onPin: {})
        claude.identifier = NSUserInterfaceItemIdentifier("claude")
        codex.identifier = NSUserInterfaceItemIdentifier("codex")
        let layout = EdgeLayout(size: size, rings: ids.count)
        // A little under each mark, so the arrow does not cover it.
        let rings = ids.indices.map { NSPoint(x: size.width - 30, y: layout.ringHeight($0) - 14) }
        let away = NSPoint(x: 210, y: 90)
        let path: [(at: Double, to: NSPoint)] = [
            (0, away), (1.0, away), (1.7, NSPoint(x: 508, y: 200)), (2.5, NSPoint(x: 508, y: 200)),
            (2.9, rings[0]), (4.7, rings[0]), (5.1, rings[1]), (6.9, rings[1]), (7.6, away), (8.8, away),
        ]
        var cues: [(at: Double, run: () -> Void)] = [
            (1.6, { show(v, .nub, animated: true) }),
            (2.2, { show(v, .rail, animated: true) }),
            (2.95, { show(v, .card(agentID: "claude"), claude, animated: true) }),
            (5.1, { show(v, .card(agentID: "codex"), codex, animated: true) }),
            (7.4, { show(v, .dot, animated: true) }),
        ]
        var ok = true
        for i in 0..<Int(path.last!.at * 60) {
            let t = Double(i) / 60
            while let cue = cues.first, cue.at <= t { cue.run(); cues.removeFirst() }
            if i % 8 == 0, let mark = clawd(.type, i / 8) {
                v.setMark(mark, for: "claude")
                v.setNub(mark: mark, count: 3, waiting: false)
            }
            if v.moving { v.advance(by: frame) }
            guard i % 2 == 0 else { continue }
            let next = path.firstIndex { $0.at > t } ?? path.count - 1
            let a = path[next - 1], b = path[next]
            let k = CGFloat((t - a.at) / (b.at - a.at)), e = k * k * (3 - 2 * k)
            let pointer = NSPoint(x: a.to.x + (b.to.x - a.to.x) * e, y: a.to.y + (b.to.y - a.to.y) * e)
            let shot = picture(v, dark: false, side: .right, plain: true, pointer: pointer)
            let data = (shot.representations.first as? NSBitmapImageRep)?.representation(using: .png, properties: [:])
            let url = dir.appendingPathComponent(String(format: "%04d.png", i / 2))
            ok = data.map { (try? $0.write(to: url)) != nil } ?? false && ok
        }
        return ok
    }

    // MARK: - Pictures

    private static func bitmap(_ size: NSSize) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                   pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = size
        return rep
    }

    /// The view over a page of text, as its layers would be composited. It sits in
    /// a window that is never ordered in, so AppKit fills the layers of its text.
    private static func picture(_ view: EdgeRailView, dark: Bool, side: IslandPlacement,
                                plain: Bool = false, pointer: NSPoint? = nil) -> NSImage {
        let canvas = view.frame.size
        let image = NSImage(size: canvas)
        guard let rep = bitmap(canvas), let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        if view.window == nil {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: canvas), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = EdgeMark.dark
            window.contentView?.addSubview(view)
        }
        view.window?.displayIfNeeded()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        if plain {
            NSColor(srgbRed: 0.66, green: 0.70, blue: 0.78, alpha: 1).setFill()
            NSRect(origin: .zero, size: canvas).fill()
        } else {
            page(dark: dark, size: canvas)
        }
        view.layoutSubtreeIfNeeded()
        view.layer?.render(in: context.cgContext)
        if let pointer {
            let arrow = NSCursor.arrow
            arrow.image.draw(at: NSPoint(x: pointer.x - arrow.hotSpot.x,
                                         y: pointer.y - arrow.image.size.height + arrow.hotSpot.y),
                             from: .zero, operation: .sourceOver, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(rep)
        return image
    }

    private static func page(dark: Bool, size: NSSize) {
        (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        let ink = NSColor(white: dark ? 0.6 : 0.35, alpha: 1)
        for row in 0..<24 {
            ("let session = try await store.verify(token, expires: .now + \(row * 7)) // keep the last one"
                as NSString).draw(at: NSPoint(x: 14, y: CGFloat(row) * 21 + 4), withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: ink])
        }
    }

    private static func sheet(_ cells: [Cell], columns: Int, to url: URL) -> Bool {
        let gap: CGFloat = 12, line: CGFloat = 20, shrink: CGFloat = 0.75
        let cell = cells.first?.image.size ?? canvas
        let w = cell.width * shrink, h = cell.height * shrink
        let rows = (cells.count + columns - 1) / columns
        let size = NSSize(width: gap + CGFloat(columns) * (w + gap),
                          height: gap + CGFloat(rows) * (h + line + gap))
        guard let rep = bitmap(size), let context = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        for (i, cell) in cells.enumerated() {
            let x = gap + CGFloat(i % columns) * (w + gap)
            let y = size.height - CGFloat(i / columns + 1) * (h + line + gap)
            cell.image.draw(in: NSRect(x: x, y: y + line, width: w, height: h))
            (cell.caption as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.darkGray])
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
