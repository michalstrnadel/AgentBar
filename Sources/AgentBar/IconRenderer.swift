import Cocoa

/// Turns an Agent's artwork into ready-to-draw menu bar frames, in both color modes.
/// All decoding/processing happens once per agent and is cached.
final class IconRenderer {
    struct Sprite {
        let colorFrames: [NSImage]     // Color mode animation
        let templateFrames: [NSImage]  // System mode animation (monochrome adaptive)
        let fps: Double
        let restingColor: NSImage      // idle/done mark (markFrames: dot-free)
        let restingTemplate: NSImage
        /// Clawd's working loops, one per scene, in both modes; empty for
        /// everyone else. `colorFrames` is then the walk, the scene with no
        /// picture of its own.
        let scenes: [ClawdScene: Loop]

        struct Loop {
            let color: [NSImage]
            let template: [NSImage]
            /// The scene's first pose, held still — what a surface that must not
            /// move (the menu bar at rest) shows of it.
            var still: (color: NSImage, template: NSImage)?
        }

        init(colorFrames: [NSImage], templateFrames: [NSImage], fps: Double,
             restingColor: NSImage? = nil, restingTemplate: NSImage? = nil,
             scenes: [ClawdScene: Loop] = [:]) {
            self.colorFrames = colorFrames
            self.templateFrames = templateFrames
            self.fps = fps
            self.restingColor = restingColor ?? colorFrames[0]
            self.restingTemplate = restingTemplate ?? templateFrames[0]
            self.scenes = scenes
        }
    }

    static let shared = IconRenderer()
    /// Held around the dictionary only, never while drawing.
    private let cacheLock = NSLock()
    private var cache: [String: Sprite] = [:]

    func sprite(for agent: Agent) -> Sprite {
        // A generic agent's letter comes from the name its writer reports, which
        // can change under the same id; the key carries it so a rename redraws.
        var key = agent.id
        if case .monogram(let letter) = agent.artwork { key += "\u{0}\(letter)" }
        if let s = cacheLock.withLock({ cache[key] }) { return s }
        let s = build(agent)
        cacheLock.withLock { cache[key] = s }
        return s
    }

    private func build(_ agent: Agent) -> Sprite {
        switch agent.artwork {
        case .frames(let pngs, let fps):
            let frames = pngs.compactMap(Self.decode).map { Self.fit($0, height: 17) }
            let color = frames
            let template = frames.map { Self.adaptiveTemplate($0) }
            return Sprite(colorFrames: color, templateFrames: template, fps: fps)

        case .clawd(let pngs, let fps):
            // Every scene shares one canvas, so the mark keeps its width while
            // it works and the words beside it don't shuffle at every cut. The
            // resting mark stays the walk's own first frame, unpadded: the
            // island finds Clawd's eyes in it.
            let walk = pngs.compactMap(Self.decode)
            let pixel = (walk.first?.size.height ?? 36) / CGFloat(ClawdSceneArt.rows)
            let width = max(walk.map(\.size.width).max() ?? 0,
                            CGFloat(ClawdSceneArt.columns) * pixel)
            let strides = walk.map { Self.fit(Self.pad($0, toWidth: width), height: 17) }
            var scenes: [ClawdScene: Sprite.Loop] = [
                .walk: Sprite.Loop(color: strides, template: Self.templates(of: strides)),
            ]
            for scene in ClawdScene.allCases {
                guard let reel = scene.reel else { continue }
                let poses = reel.poses.map {
                    Self.fit(ClawdSceneArt.image($0, pixel: pixel, canvasWidth: width), height: 17)
                }
                let loop = reel.rhythm.map { poses[$0] }
                var templates = Self.templates(of: loop)
                if !scene.keepsColour.isEmpty {
                    let marks = reel.poses.map {
                        Self.fit(ClawdSceneArt.image($0, pixel: pixel, canvasWidth: width,
                                                     only: scene.keepsColour), height: 17)
                    }
                    let inked = Self.templates(of: poses).enumerated().map {
                        Self.ink($0.element, keeping: marks[$0.offset])
                    }
                    templates = reel.rhythm.map { inked[$0] }
                }
                let first = loop.firstIndex { $0 === poses[0] }
                scenes[scene] = Sprite.Loop(color: loop, template: templates,
                                            still: first.map { (loop[$0], templates[$0]) })
            }
            let resting = Self.fit(walk[0], height: 17)
            return Sprite(colorFrames: strides,
                          templateFrames: scenes[.walk]?.template ?? [],
                          fps: fps,
                          restingColor: resting,
                          restingTemplate: Self.adaptiveTemplate(resting),
                          scenes: scenes)

        case .markFrames(let pngs, let fps):
            // Frame 0 is the dot-free resting mark; the working loop is 1…N.
            // The animation canvas reserves width for the dot cluster, so the
            // resting mark is cropped to content width (full height keeps the
            // vertical scale identical between resting and working).
            let decoded = pngs.compactMap(Self.decode)
            let anim = decoded.dropFirst().map { Self.fit($0, height: 17) }
            let resting = Self.fit(Self.trimWidth(decoded[0]), height: 17)
            return Sprite(colorFrames: Array(anim),
                          templateFrames: anim.map { Self.adaptiveTemplate($0) },
                          fps: fps,
                          restingColor: resting,
                          restingTemplate: Self.adaptiveTemplate(resting))

        case .tintedMark(let png):
            let mark = Self.fit(Self.trim(Self.decode(png) ?? NSImage()), height: 15)
            return Self.tintedSprite(mark, brand: agent.brand)

        case .monogram(let letter):
            // Drawn at the size the tinted marks are fitted to, then sent down
            // exactly their path, so Color and System mode treat it the same.
            return Self.tintedSprite(Self.monogram(letter, height: 15), brand: agent.brand)

        case .colorMark(let png):
            let mark = Self.fit(Self.trim(Self.decode(png) ?? NSImage()), height: 15)
            return Sprite(colorFrames: Self.bobFrames(mark),
                          templateFrames: Self.bobFrames(Self.adaptiveTemplate(mark)),
                          fps: 8)

        case .appIconMark(let png):
            let mark = Self.fit(Self.trim(Self.decode(png) ?? NSImage()), height: 15)
            return Sprite(colorFrames: Self.bobFrames(mark),
                          templateFrames: Self.bobFrames(Self.adaptiveTemplate(mark, knockout: true)),
                          fps: 8)
        }
    }

    /// One monochrome mark, brand-tinted for Color mode and solid ink for System.
    private static func tintedSprite(_ mark: NSImage, brand: NSColor) -> Sprite {
        Sprite(colorFrames: bobFrames(tint(mark, with: brand)),
               templateFrames: bobFrames(solidTemplate(mark)),
               fps: 8)
    }

    // MARK: - Building blocks

    /// A filled rounded square with `letter` cut clean through it. A rounded
    /// square rather than a circle: at 13–15pt the vendors' marks beside it are
    /// mostly blocky glyphs, and a circle reads as a status dot, which the menu
    /// already uses for state. The letter is a hole, not paint, so the one alpha
    /// mask tints to the brand in Color mode and lets the bar show through in
    /// System mode.
    static func monogram(_ letter: Character, height: CGFloat) -> NSImage {
        let size = NSSize(width: height, height: height)
        let out = NSImage(size: size)
        out.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: height * 0.24, yRadius: height * 0.24).fill()
        let font = NSFont.systemFont(ofSize: height * 0.66, weight: .heavy)
        let glyph = NSAttributedString(string: String(letter),
                                       attributes: [.font: font, .foregroundColor: NSColor.black])
        let g = glyph.size()
        // Centre on the cap height, not the line box, so the letter sits optically
        // in the middle instead of riding high on the descender's room. A line
        // drawn at `y` has its baseline at `y - descender`.
        let baseline = (height - font.capHeight) / 2
        if let cg = NSGraphicsContext.current?.cgContext {
            cg.saveGState()
            cg.setBlendMode(.destinationOut)
            glyph.draw(at: NSPoint(x: ((height - g.width) / 2).rounded(), y: baseline + font.descender))
            cg.restoreGState()
        }
        out.unlockFocus()
        return out
    }

    static func decode(_ base64: String) -> NSImage? {
        guard let data = Data(base64Encoded: base64), let img = NSImage(data: data) else { return nil }
        return img
    }

    /// Crop transparent margins so differently-padded source canvases all behave the same.
    static func trim(_ src: NSImage) -> NSImage {
        guard let bmp = bitmap(src) else { return src }
        let pw = bmp.pixelsWide, ph = bmp.pixelsHigh
        var minX = pw, minY = ph, maxX = -1, maxY = -1
        for y in 0..<ph {
            for x in 0..<pw where (bmp.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.02 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return src }
        let rect = NSRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cg = bmp.cgImage?.cropping(to: rect) else { return src }
        return NSImage(cgImage: cg, size: NSSize(width: rect.width / 2, height: rect.height / 2))
    }

    /// Crop transparent side margins only, keeping the full canvas height.
    static func trimWidth(_ src: NSImage) -> NSImage {
        guard let bmp = bitmap(src) else { return src }
        let pw = bmp.pixelsWide, ph = bmp.pixelsHigh
        var minX = pw, maxX = -1
        for y in 0..<ph {
            for x in 0..<pw where (bmp.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.02 {
                minX = min(minX, x); maxX = max(maxX, x)
            }
        }
        guard maxX >= minX else { return src }
        let rect = NSRect(x: minX, y: 0, width: maxX - minX + 1, height: ph)
        guard let cg = bmp.cgImage?.cropping(to: rect) else { return src }
        return NSImage(cgImage: cg, size: NSSize(width: rect.width / 2, height: CGFloat(ph) / 2))
    }

    /// Scale to a menu-bar-friendly point height, preserving aspect.
    static func fit(_ src: NSImage, height: CGFloat) -> NSImage {
        guard src.size.height > 0 else { return src }
        let scale = height / src.size.height
        let size = NSSize(width: (src.size.width * scale).rounded(), height: height)
        let out = NSImage(size: size)
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        src.draw(in: NSRect(origin: .zero, size: size))
        out.unlockFocus()
        return out
    }

    /// Recolor every opaque pixel with one color (for monochrome brand marks).
    static func tint(_ src: NSImage, with color: NSColor) -> NSImage {
        let out = NSImage(size: src.size)
        out.lockFocus()
        src.draw(in: NSRect(origin: .zero, size: src.size))
        color.set()
        NSRect(origin: .zero, size: src.size).fill(using: .sourceAtop)
        out.unlockFocus()
        return out
    }

    /// A plain template: alpha kept, ink black, drawn by macOS in the bar's color.
    static func solidTemplate(_ src: NSImage) -> NSImage {
        let out = tint(src, with: .black)
        out.isTemplate = true
        return out
    }

    /// Template that preserves a colorful sprite's depth by mapping brightness to opacity:
    /// bright body stays solid ink, darker shading goes gray, darkest details (eyes,
    /// outlines) drop out as transparent holes. Ported from AI Status Notifier's
    /// crab renderer; thresholds tuned against the crab sprite.
    /// `knockout` inverts the mapping for app-icon marks on an opaque dark plate:
    /// the plate becomes solid ink and the bright artwork is cut out.
    static func adaptiveTemplate(_ src: NSImage, knockout: Bool = false) -> NSImage {
        guard let bmp = bitmap(src), let cgSrc = bmp.cgImage else { return src }
        let pw = bmp.pixelsWide, ph = bmp.pixelsHigh
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8,
                                  bytesPerRow: pw * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return src }
        ctx.draw(cgSrc, in: CGRect(x: 0, y: 0, width: pw, height: ph))
        guard let raw = ctx.data else { return src }
        let px = raw.bindMemory(to: UInt8.self, capacity: pw * ph * 4)

        let darkCut = 0.30, bodyLevel = 0.54, gamma = 1.3
        for i in 0..<(pw * ph) {
            let off = i * 4
            let rawA = px[off + 3]
            guard rawA > 0 else { continue }
            let af = Double(rawA) / 255
            let r = Double(px[off]) / (255 * af)
            let g = Double(px[off + 1]) / (255 * af)
            let b = Double(px[off + 2]) / (255 * af)
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            px[off] = 0; px[off + 1] = 0; px[off + 2] = 0
            let t = lum < darkCut ? 0 : min(1, (lum - darkCut) / (bodyLevel - darkCut))
            let ink = knockout ? 1 - pow(t, gamma) : pow(t, gamma)
            px[off + 3] = UInt8(max(0, min(255, Double(rawA) * ink)))
        }
        guard let outCG = ctx.makeImage() else { return src }
        let img = NSImage(cgImage: outCG, size: src.size)
        img.isTemplate = true
        return img
    }

    /// Gentle vertical bob for single-image mascots: same mark drawn at sine offsets.
    /// A System-mode frame drawn in the bar's ink with `colour` laid over it in
    /// its own colours — the way `withPermissionDot` keeps its dot amber. Drawn
    /// at render time, so the ink follows the bar's appearance.
    static func ink(_ template: NSImage, keeping colour: NSImage) -> NSImage {
        let size = template.size
        let out = NSImage(size: size, flipped: false) { rect in
            template.draw(in: rect)
            NSColor.labelColor.setFill()
            rect.fill(using: .sourceAtop)
            colour.draw(in: rect)
            return true
        }
        out.isTemplate = false
        return out
    }

    /// `src` at the left of a wider transparent canvas, same height.
    static func pad(_ src: NSImage, toWidth width: CGFloat) -> NSImage {
        guard width > src.size.width else { return src }
        let out = NSImage(size: NSSize(width: width, height: src.size.height))
        out.lockFocus()
        src.draw(in: NSRect(origin: .zero, size: src.size))
        out.unlockFocus()
        return out
    }

    /// Templates of a loop that repeats frames, each distinct frame converted once
    /// and repeated where it repeats.
    static func templates(of loop: [NSImage]) -> [NSImage] {
        var done: [ObjectIdentifier: NSImage] = [:]
        return loop.map { frame in
            if let hit = done[ObjectIdentifier(frame)] { return hit }
            let t = adaptiveTemplate(frame)
            done[ObjectIdentifier(frame)] = t
            return t
        }
    }

    static func bobFrames(_ mark: NSImage) -> [NSImage] {
        let steps = 6
        let amplitude: CGFloat = 1.5
        let canvas = NSSize(width: mark.size.width, height: mark.size.height + amplitude * 2)
        return (0..<steps).map { i in
            let phase = Double(i) / Double(steps) * 2 * .pi
            let dy = amplitude + CGFloat(sin(phase)) * amplitude
            let out = NSImage(size: canvas)
            out.lockFocus()
            mark.draw(in: NSRect(x: 0, y: dy, width: mark.size.width, height: mark.size.height))
            out.unlockFocus()
            out.isTemplate = mark.isTemplate
            return out
        }
    }

    /// Amber badge for "awaiting permission", composited onto any frame.
    static let amberDot = NSColor(srgbRed: 0.95, green: 0.73, blue: 0.18, alpha: 1)
    static let questionDot = NSColor(srgbRed: 0.30, green: 0.56, blue: 0.95, alpha: 1)

    static func withPermissionDot(_ src: NSImage, color: NSColor = IconRenderer.amberDot) -> NSImage {
        let dot: CGFloat = 7
        let size = NSSize(width: src.size.width + dot / 2, height: max(src.size.height, 18))
        let wasTemplate = src.isTemplate
        // Drawing handler runs at render time, so labelColor resolves against the
        // menu bar's current appearance — a plain rasterized template would bake in
        // black and stay black on dark bars.
        let out = NSImage(size: size, flipped: false) { _ in
            let imgRect = NSRect(x: 0, y: (size.height - src.size.height) / 2,
                                 width: src.size.width, height: src.size.height)
            src.draw(in: imgRect)
            if wasTemplate {
                NSColor.labelColor.setFill()
                imgRect.fill(using: .sourceAtop) // tint glyph pixels only
            }
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: size.width - dot, y: size.height - dot,
                                        width: dot, height: dot)).fill()
            return true
        }
        out.isTemplate = false // the dot must keep its color even in System mode
        return out
    }

    /// Side-by-side row of marks for the multi-agent bar. Template parts are tinted
    /// with labelColor inside the drawing handler (resolved per appearance at render
    /// time), so the row mixes color dots and adaptive monochrome correctly.
    /// A brand colour picked for a menu bar can be too dark to read on the island's
    /// near-black panel; lift it until it does. Shared, because the chips and the
    /// day's strip both tint by agent and two copies of this drifted apart once.
    static func legibleOnDark(_ c: NSColor) -> NSColor {
        guard let s = c.usingColorSpace(.sRGB) else { return c }
        guard s.brightnessComponent < 0.55 else { return s }
        return NSColor(hue: s.hueComponent, saturation: s.saturationComponent * 0.9,
                       brightness: 0.85, alpha: 1)
    }

    static func compose(_ parts: [NSImage], gap: CGFloat = 7) -> NSImage {
        guard !parts.isEmpty else { return NSImage() }
        let h = parts.map(\.size.height).max() ?? 18
        let w = parts.reduce(0) { $0 + $1.size.width } + gap * CGFloat(parts.count - 1)
        let templates = parts.map(\.isTemplate)
        let out = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
            var x: CGFloat = 0
            for (i, p) in parts.enumerated() {
                let r = NSRect(x: x, y: (h - p.size.height) / 2,
                               width: p.size.width, height: p.size.height)
                p.draw(in: r)
                if templates[i] {
                    NSColor.labelColor.setFill()
                    r.fill(using: .sourceAtop) // tints only this part's pixels
                }
                x += p.size.width + gap
            }
            return true
        }
        out.isTemplate = false
        return out
    }

    private static func bitmap(_ src: NSImage) -> NSBitmapImageRep? {
        guard let tiff = src.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)
    }
}
