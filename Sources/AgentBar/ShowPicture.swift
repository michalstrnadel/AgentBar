import CoreGraphics
import Foundation
import ImageIO

/// A picture an agent handed over, made safe to keep and to send: read by ImageIO as one
/// of four kinds, drawn again, and written out new. What comes out has the pixels and
/// nothing else of the file: no place, camera, comment or trailing bytes.
enum ShowPicture {
    struct Made: Equatable { var data: Data; var ext: String; var width: Int; var height: Int }

    static let fileLimit = 30 * 1_048_576
    /// Read from the header, before anything is decoded.
    static let pixelLimit = 100_000_000
    /// What is kept: enough to zoom into on a phone, small enough to hold in its memory.
    static let keepPixels = 12_000_000, keepSide = 8_000
    static let sharp = 3 * 1_048_576

    private static let kinds: Set<String> = ["public.png", "public.jpeg", "public.heic", "org.webmproject.webp"]

    static func make(from data: Data) -> Result<Made, ShowRequest.Refusal> {
        guard data.count <= fileLimit else { return .failure(.init("The picture is over 30 MB")) }
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let kind = CGImageSourceGetType(src) as String?, kinds.contains(kind)
        else { return .failure(.init("That is not a PNG, JPEG, HEIC or WebP picture")) }
        guard whole(data, kind), CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete,
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { return .failure(.init("The picture is damaged or cut short")) }
        guard w <= 60_000, h <= 60_000, w * h <= pixelLimit else { return .failure(.init("The picture is too large")) }
        let fit = fitted(w, h)
        // A thumbnail, because it is turned upright and scaled while decoding.
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(fit.0, fit.1), kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return .failure(.init("The picture is damaged or cut short")) }
        return make(from: image)
    }

    static func make(from image: CGImage) -> Result<Made, ShowRequest.Refusal> {
        let failed = Result<Made, ShowRequest.Refusal>.failure(.init("The picture could not be kept"))
        let (w, h) = fitted(image.width, image.height)
        let clear = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard w > 0, h > 0, let png = draw(image, w, h, opaque: !clear).flatMap({ encode($0, "public.png", nil) }) else { return failed }
        if png.count <= sharp { return .success(Made(data: png, ext: "png", width: w, height: h)) }
        // Softer first, then smaller: grain that will not compress is no reason to refuse it.
        var (sw, sh) = (w, h)
        for q in [0.85, 0.6, 0.6, 0.6, 0.6] {
            guard let flat = draw(image, sw, sh, opaque: true), let jpeg = encode(flat, "public.jpeg", q) else { return failed }
            if jpeg.count <= sharp * 2 { return .success(Made(data: jpeg, ext: "jpg", width: sw, height: sh)) }
            if q < 0.8 { sw = max(1, sw * 2 / 3); sh = max(1, sh * 2 / 3) }
        }
        return failed
    }

    /// ImageIO calls a file cut in half complete and draws the rest of it grey, so the end
    /// is looked for here.
    private static func whole(_ d: Data, _ kind: String) -> Bool {
        switch kind {
        case "public.png": return d.range(of: Data("IEND".utf8), options: .backwards) != nil
        case "public.jpeg": return d.range(of: Data([0xFF, 0xD9]), options: .backwards) != nil
        case "org.webmproject.webp":
            let b = [UInt8](d.prefix(8))
            return b.count == 8 && d.count >= 8 + (Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24)
        case "public.heic":
            // Boxes after one another, each with its length in front.
            let b = [UInt8](d)
            var at = 0
            while at < b.count {
                guard at + 8 <= b.count else { return false }
                var size = b[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
                if size == 0 { return true } // the last one, up to the end
                if size == 1 {
                    guard at + 16 <= b.count, b[at + 8] == 0 else { return false }
                    size = b[at + 8..<at + 16].reduce(0) { $0 << 8 | Int($1) }
                }
                guard size >= 8, size <= b.count - at else { return false }
                at += size
            }
            return true
        default: return false
        }
    }

    static func fitted(_ w: Int, _ h: Int) -> (Int, Int) {
        let s = min(1, Double(keepSide) / Double(max(w, h, 1)), (Double(keepPixels) / Double(max(w * h, 1))).squareRoot())
        return s == 1 ? (w, h) : (max(1, Int(Double(w) * s)), max(1, Int(Double(h) * s)))
    }

    private static func draw(_ image: CGImage, _ w: Int, _ h: Int, opaque: Bool) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        if opaque { c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(r) }
        c.interpolationQuality = .high
        c.draw(image, in: r)
        return c.makeImage()
    }

    private static func encode(_ image: CGImage, _ type: String, _ quality: Double?) -> Data? {
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary })
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }
}
