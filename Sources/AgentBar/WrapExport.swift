import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// The card leaving the app: a PNG (portrait or square), or the card building
/// itself as a short MP4 or a looping GIF. Every frame comes from `WrapRenderer`,
/// so what is shared is exactly what was on screen.
enum WrapExport {
    enum Shape { case story, square
        var pixels: CGSize { self == .story ? CGSize(width: 1080, height: 1920) : CGSize(width: 1080, height: 1080) }
    }

    /// How long a moving export runs: the build, then the finished card held long
    /// enough to read before it loops.
    static let movingSeconds: Double = 6

    // MARK: - Still

    static func card(_ wrap: DayWrap, shape: Shape) -> NSBitmapImageRep? {
        WrapRenderer.bitmap(at: 0, wrap: wrap, pixels: shape.pixels, still: true)
    }

    static func png(_ rep: NSBitmapImageRep) -> Data? {
        rep.representation(using: .png, properties: [:])
    }

    // MARK: - Moving

    /// The card building, as an H.264 MP4 at 30 fps. `progress` is called on the
    /// calling queue with 0…1.
    static func writeMP4(_ wrap: DayWrap, to url: URL, shape: Shape = .story, fps: Int = 30,
                         progress: (Double) -> Void = { _ in }) throws {
        try writeMP4(to: url, size: shape.pixels, seconds: movingSeconds, fps: fps, progress: progress) { t, size, ctx in
            WrapRenderer.draw(at: t, wrap: wrap, size: size, in: ctx)
        }
    }

    /// Any deterministic drawing as an H.264 MP4: `draw` is called once per frame
    /// with its time, into a flipped context. The card and a replay both go
    /// through here. `isCancelled` is asked before every frame: once it says yes
    /// the writer is abandoned, its file removed, and `CancellationError` thrown.
    static func writeMP4(to url: URL, size: CGSize, seconds: Double, fps: Int = 30,
                         isCancelled: () -> Bool = { false },
                         progress: (Double) -> Void = { _ in },
                         draw: (Double, CGSize, CGContext) -> Void) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ExportError("the video writer did not start") }
        writer.startSession(atSourceTime: .zero)

        let total = Int(seconds * Double(fps))
        for n in 0..<total {
            if isCancelled() {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                throw CancellationError()
            }
            try waitUntilReady(input, writer: writer, url: url)
            guard let pool = adaptor.pixelBufferPool else { throw ExportError("no pixel buffer pool") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let pb = buffer else { throw ExportError("no pixel buffer") }
            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width),
                                   height: Int(size.height), bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                       | CGBitmapInfo.byteOrder32Little.rawValue) {
                drawFlipped(ctx, size: size) { draw(Double(n) / Double(fps), size, ctx) }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            guard adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: CMTimeScale(fps)))
            else { abandon(writer, url); throw writer.error ?? ExportError("the video writer refused a frame") }
            if n % 15 == 0 { progress(Double(n) / Double(total)) }
        }
        input.markAsFinished()
        // The last frame is shown for its whole 1/fps: the clip lasts `total` frames.
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(total), timescale: CMTimeScale(fps)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        // Frames are handed over faster than a software encoder takes them, so
        // finishing may still have most of the clip to encode: the wait grows with it.
        let finishLimit = finishTimeout + Double(total) * finishPerFrame
        guard done.wait(timeout: .now() + finishLimit) == .success else {
            abandon(writer, url)
            throw ExportError("the video did not finish in \(Int(finishLimit)) s")
        }
        guard writer.status == .completed else { throw writer.error ?? ExportError("the video did not finish") }
        progress(1)
    }

    /// How long one frame may wait for the encoder, and the file for its last
    /// write. An encoder that failed never becomes ready again, and one that is
    /// wedged (a virtual Mac without a video encoder, say) never answers: either
    /// way the export ends in an error instead of a spinner that runs forever.
    static let frameTimeout: TimeInterval = 20
    static let finishTimeout: TimeInterval = 60
    static let finishPerFrame: TimeInterval = 1

    private static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter, url: URL) throws {
        let deadline = Date().addingTimeInterval(frameTimeout)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else {
                abandon(writer, url)
                throw writer.error ?? ExportError("the video writer stopped")
            }
            guard Date() < deadline else {
                abandon(writer, url)
                throw ExportError("the video encoder did not answer in \(Int(frameTimeout)) s")
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    private static func abandon(_ writer: AVAssetWriter, _ url: URL) {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }

    /// The card building, as a looping GIF: 540 × 960 at 15 fps — a size a post
    /// will take. Past the build every frame is the same, so the hold is one frame
    /// shown for as long, not dozens of copies.
    static func writeGIF(_ wrap: DayWrap, to url: URL, shape: Shape = .story,
                         progress: (Double) -> Void = { _ in }) throws {
        let size = CGSize(width: shape.pixels.width / 2, height: shape.pixels.height / 2)
        let fps = 15.0
        let building = Int(WrapRenderer.buildSeconds * fps)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                         building + 1, nil)
        else { throw ExportError("the GIF could not be created") }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary:
            [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        func frame(_ delay: Double) -> CFDictionary {
            [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                             kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary
        }
        for n in 0...building {
            let last = n == building
            guard let rep = WrapRenderer.bitmap(at: Double(n) / fps, wrap: wrap, pixels: size, still: last)
            else { continue }
            dither(rep)
            guard let cg = rep.cgImage else { continue }
            CGImageDestinationAddImage(dest, cg, frame(last ? movingSeconds - WrapRenderer.buildSeconds : 1 / fps))
            progress(Double(n + 1) / Double(building + 1))
        }
        guard CGImageDestinationFinalize(dest) else { throw ExportError("the GIF could not be written") }
    }

    /// Any deterministic drawing as a looping GIF: `frame` gives the bitmap for a
    /// moment. A frame that comes out the same as the one before is the one before
    /// shown for longer. Flat pixel art needs no dither; a fade does.
    ///
    /// Frames go to ImageIO as they are drawn — one held back to learn how long it
    /// stays — so a long clip never sits in memory whole. ImageIO writes nothing
    /// to `url` before the last frame is in, so a cancel (`isCancelled`, asked
    /// before every frame, throws `CancellationError`) leaves no file behind.
    static func writeGIF(to url: URL, seconds: Double, fps: Double = 15, dither shouldDither: Bool = false,
                         isCancelled: () -> Bool = { false },
                         progress: (Double) -> Void = { _ in },
                         frame: (Double) -> NSBitmapImageRep?) throws {
        let count = max(1, Int(seconds * fps))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                         count, nil)
        else { throw ExportError("the GIF could not be created") }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary:
            [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var held: (image: CGImage, from: Int, bytes: Data?)?
        var added = 0
        // A GIF counts delays in hundredths: each frame's is its end minus its
        // start, both rounded, so 15 fps alternates 7s and 6s and the clip runs
        // its true length instead of drifting 5 % long.
        func hundredths(_ frame: Int) -> Int { Int((Double(frame) * 100 / fps).rounded()) }
        func flush(until end: Int) {
            guard let h = held else { return }
            let delay = Double(max(2, hundredths(end) - hundredths(h.from))) / 100
            CGImageDestinationAddImage(dest, h.image, [kCGImagePropertyGIFDictionary:
                [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
            added += 1
        }
        for n in 0..<count {
            if isCancelled() { throw CancellationError() }
            guard let rep = frame(Double(n) / fps) else { continue }
            if shouldDither { dither(rep) }
            let bytes = rep.bitmapData.map { Data(bytes: $0, count: rep.bytesPerRow * rep.pixelsHigh) }
            if let bytes, let h = held, bytes == h.bytes {
                // The same picture again: the one held stays up longer.
            } else if let cg = rep.cgImage {
                flush(until: n)
                held = (cg, n, bytes)
            }
            progress(Double(n + 1) / Double(count))
        }
        flush(until: count)
        if isCancelled() { throw CancellationError() }
        guard added > 0, CGImageDestinationFinalize(dest) else { throw ExportError("the GIF could not be written") }
        try markGIF89a(url)
    }

    /// ImageIO heads its GIFs "GIF87a" while writing the frame delays and the
    /// loop, which only 89a defines. Browsers forgive it; a strict decoder plays
    /// such a file once, or as a still. Three bytes say what the file already is.
    static func markGIF89a(_ url: URL) throws {
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        guard try h.read(upToCount: 6) == Data("GIF87a".utf8) else { return }
        try h.seek(toOffset: 3)
        try h.write(contentsOf: Data("89a".utf8))
    }

    /// Writes through `body` into a private folder on `url`'s own volume, then
    /// moves the finished file onto `url` in one step. Whatever `body` throws — a
    /// cancel included — `url` is left as it was: never a half-written file.
    static func writeAtomically(to url: URL, _ body: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = (try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                               appropriateFor: url.deletingLastPathComponent(), create: true))
            ?? fm.temporaryDirectory.appendingPathComponent("agentbar-export-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent(url.lastPathComponent)
        try body(tmp)
        guard fm.fileExists(atPath: tmp.path) else { throw ExportError("nothing was written") }
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
    }

    /// A GIF has 256 colours, and a fading element passes through more than that:
    /// quantised as they are, its edges come out as steps. A fixed 4 × 4 ordered
    /// pattern of ±3 levels breaks the steps up into a grain the eye reads as a
    /// fade — and, being fixed, it does not crawl from frame to frame as noise would.
    static func dither(_ rep: NSBitmapImageRep) {
        guard let data = rep.bitmapData, rep.bitsPerSample == 8, rep.samplesPerPixel >= 3 else { return }
        let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        let spp = rep.samplesPerPixel, row = rep.bytesPerRow
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let d = (bayer[(y & 3) * 4 + (x & 3)] - 8) * 3 / 8
                let p = data + y * row + x * spp
                for c in 0..<3 { p[c] = UInt8(clamping: Int(p[c]) + d) }
            }
        }
    }

    /// Runs `body` with `ctx` flipped (y down) and set as the current AppKit context.
    static func drawFlipped(_ ctx: CGContext, size: CGSize, _ body: () -> Void) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    struct ExportError: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    // MARK: - Verification

    /// The card in both shapes, its share-safe twin, a strip of moments from the
    /// build, and the window, into `dir`. Offscreen: nothing opens.
    static func renderForVerification(to dir: URL, range: DayWrap.Range, demo: Bool, frames: Bool,
                                      video: Bool = false, receipt: Bool = false) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var wrap = demo ? WrapDemo.wrap(range) : DayWrap.load(range, buckets: [:])
        if demo { wrap.spend = WrapDemo.spend(days: range.days, now: Date(timeIntervalSince1970: wrap.end)) }
        var ok = true
        func write(_ rep: NSBitmapImageRep?, _ name: String) {
            guard let rep, let data = png(rep) else { ok = false; return }
            ok = (try? data.write(to: dir.appendingPathComponent(name))) != nil && ok
        }
        for shape in [Shape.story, .square] {
            let name = shape == .story ? "story" : "square"
            write(card(wrap, shape: shape), "card-\(name).png")
            write(card(wrap.shareSafe(), shape: shape), "card-\(name)-shared.png")
        }
        if receipt {
            write(ReceiptRenderer.bitmap(wrap), "receipt.png")
            write(ReceiptRenderer.bitmap(wrap.shareSafe()), "receipt-shared.png")
        }
        if frames {
            for t in [0.2, 0.5, 0.9, 1.3, 1.8, 2.4] {
                write(WrapRenderer.bitmap(at: t, wrap: wrap, pixels: CGSize(width: 540, height: 960)),
                      String(format: "build-%.1fs.png", t))
            }
        }
        if video {
            do {
                // The made-up day's names are nobody's; a real day's leave as they would.
                let moving = demo ? wrap : wrap.shareSafe()
                try writeMP4(moving, to: dir.appendingPathComponent("card.mp4"))
                try writeGIF(moving, to: dir.appendingPathComponent("card.gif"))
            } catch {
                FileHandle.standardError.write(Data("video: \(error)\n".utf8))
                ok = false
            }
        }
        ok = WrapWindow.shared.renderForVerification(wrap, to: dir.appendingPathComponent("window.png")) && ok
        return ok
    }
}
