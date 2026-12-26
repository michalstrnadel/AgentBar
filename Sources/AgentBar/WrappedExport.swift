import AppKit

/// Wrapped leaving the app: the sequence as an MP4 and a looping GIF, the summary
/// slide as a PNG, and the Agent Arena as a card of its own. Every frame comes from
/// `WrappedRenderer`, through the same writers Your Day uses (`WrapExport`).
enum WrappedExport {
    /// 9:16, the shape a story or a reel takes.
    static let pixels = CGSize(width: 1080, height: 1920)
    /// The GIF at half size and a lower frame rate — a size a post will take.
    static let gifPixels = CGSize(width: 540, height: 960)
    static let gifFPS: Double = 12

    static func summaryCard(_ w: Wrapped, pixels: CGSize = WrappedExport.pixels) -> NSBitmapImageRep? {
        let slide = WrappedRenderer.slides(w).last ?? .summary
        return WrappedRenderer.bitmap(pixels: pixels) { ctx in
            WrappedRenderer.drawStill(slide, wrap: w, size: pixels, in: ctx)
        }
    }

    static func arenaCard(_ a: AgentArena, title: String, span: String,
                          pixels: CGSize = WrappedExport.pixels) -> NSBitmapImageRep? {
        WrappedRenderer.bitmap(pixels: pixels) { ctx in
            WrappedRenderer.drawArenaCard(a, title: title, span: span, size: pixels, in: ctx)
        }
    }

    static func writeMP4(_ w: Wrapped, to url: URL, fps: Int = 30, isCancelled: () -> Bool = { false },
                         progress: (Double) -> Void = { _ in }) throws {
        try WrapExport.writeMP4(to: url, size: pixels, seconds: WrappedRenderer.duration(w), fps: fps,
                                isCancelled: isCancelled, progress: progress) { t, size, ctx in
            WrappedRenderer.draw(at: t, wrap: w, size: size, in: ctx)
        }
    }

    /// Flat paper and ink: no dither, so a held slide is one frame shown for as
    /// long, and the file stays small.
    static func writeGIF(_ w: Wrapped, to url: URL, isCancelled: () -> Bool = { false },
                         progress: (Double) -> Void = { _ in }) throws {
        try WrapExport.writeGIF(to: url, seconds: WrappedRenderer.duration(w), fps: gifFPS, dither: false,
                                isCancelled: isCancelled, progress: progress) { t in
            WrappedRenderer.bitmap(pixels: gifPixels) { ctx in
                WrappedRenderer.draw(at: t, wrap: w, size: gifPixels, in: ctx)
            }
        }
    }

    /// "Save Wrapped as Video…": the MP4 at `url`, and the GIF beside it under the
    /// same name. Returns both. Each lands whole or not at all
    /// (`WrapExport.writeAtomically`), so a cancel or a failure never leaves half a file.
    @discardableResult
    static func writeVideo(_ w: Wrapped, to url: URL, isCancelled: () -> Bool = { false },
                           progress: (Double) -> Void = { _ in }) throws -> [URL] {
        let mp4 = url.pathExtension.lowercased() == "mp4" ? url : url.appendingPathExtension("mp4")
        let gif = mp4.deletingPathExtension().appendingPathExtension("gif")
        try WrapExport.writeAtomically(to: mp4) { try writeMP4(w, to: $0, isCancelled: isCancelled) { progress($0 * 0.6) } }
        try WrapExport.writeAtomically(to: gif) {
            try writeGIF(w, to: $0, isCancelled: isCancelled) { progress(0.6 + $0 * 0.4) }
        }
        return [mp4, gif]
    }

    // MARK: - Verification and the README

    /// The made-up year (`WrapDemo.year`) — or this Mac's, without names — as every
    /// slide, the summary card, the arena card, a GIF and an MP4, into `dir`.
    /// Offscreen: nothing opens. With `demo` false it reads (and brings up to date)
    /// `days.jsonl`.
    static func renderForVerification(to dir: URL, demo: Bool, video: Bool) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let w = demo ? WrapDemo.year() : Wrapped.load(buckets: [:]).shareSafe()
        var ok = true
        func write(_ rep: NSBitmapImageRep?, _ name: String) {
            guard let rep, let data = WrapExport.png(rep) else { ok = false; return }
            ok = (try? data.write(to: dir.appendingPathComponent(name))) != nil && ok
        }
        for (i, slide) in WrappedRenderer.slides(w).enumerated() {
            write(WrappedRenderer.bitmap(pixels: pixels) { ctx in
                WrappedRenderer.drawStill(slide, wrap: w, size: pixels, in: ctx)
            }, "slide-\(i + 1)-\(slide).png")
        }
        write(summaryCard(w), "wrapped-card.png")
        if demo {
            var paid = w
            paid.spend = WrapDemo.spend(days: 300, now: Date(timeIntervalSince1970: w.end))
            write(summaryCard(paid), "wrapped-card-spend.png")
        }
        write(arenaCard(w.arena, title: "\(w.year)", span: "On this Mac, in \(w.year)."), "arena.png")
        if video {
            do {
                try writeMP4(w, to: dir.appendingPathComponent("wrapped-\(w.year).mp4"))
                try writeGIF(w, to: dir.appendingPathComponent("wrapped-\(w.year).gif"))
            } catch {
                FileHandle.standardError.write(Data("video: \(error)\n".utf8))
                ok = false
            }
        }
        return ok
    }
}
