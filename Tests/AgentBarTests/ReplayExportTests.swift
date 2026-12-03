import AppKit
import AVFoundation
import ImageIO
import Testing
@testable import AgentBar

/// Whether this Mac can encode H.264 at all. A virtual Mac (a CI runner) may
/// have no working video encoder, and GitHub's runners have one that stalls; there
/// the MP4 tests are off rather than hung or failed, and the GIF tests and the
/// frames still run. The probe itself cannot
/// hang: `WrapExport.writeMP4` gives up on an encoder that stops answering.
enum VideoEncoderProbe {
    static let works: Bool = {
        // GitHub's macOS runners are virtual Macs: a tiny clip encodes there, a
        // full-size one stalls past any sensible limit (1.68.0's CI). They run on
        // a real Mac instead — every `swift test` before a release.
        if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" { return false }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("encoder-probe-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        return (try? WrapExport.writeMP4(to: url, size: CGSize(width: 64, height: 64), seconds: 0.5, fps: 4) { _, _, _ in }) != nil
    }()
}

/// A replay leaving the app as a GIF or an MP4: both shapes at their sizes, laid
/// out again rather than letterboxed, a GIF that loops within its budget, a video
/// as long as the clip, and a cancel that leaves nothing behind.
@Suite struct ReplayExportTests {
    private let replay = ReplayDemo.replay(named: false)

    /// A folder of the test's own: the suites run in parallel.
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("replay-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func contents(_ dir: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    }

    // MARK: - Frames

    @Test(arguments: ReplayExport.Aspect.allCases)
    func aFrameIsTheAspectsSize(_ aspect: ReplayExport.Aspect) throws {
        let rep = try #require(ReplayExport.frame(replay, at: replay.duration / 2, aspect: aspect))
        #expect(CGFloat(rep.pixelsWide) == aspect.pixels.width)
        #expect(CGFloat(rep.pixelsHigh) == aspect.pixels.height)
        #expect(aspect == .wide ? rep.pixelsWide * 9 == rep.pixelsHigh * 16 : rep.pixelsWide * 16 == rep.pixelsHigh * 9)
    }

    /// 16:9 is drawn for 16:9: the picture reaches both sides, where a portrait
    /// clip letterboxed into it would leave two bare strips of paper.
    @Test func theWideFrameIsLaidOutNotLetterboxed() throws {
        let rep = try #require(ReplayExport.frame(replay, at: replay.duration * 0.4, aspect: .wide))
        let paper = try #require(WrapStyle.paper.usingColorSpace(.sRGB))
        func bare(_ xs: Range<Int>) -> Bool {
            for x in xs where x % 4 == 0 {
                for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(c.redComponent - paper.redComponent) + abs(c.greenComponent - paper.greenComponent)
                        + abs(c.blueComponent - paper.blueComponent) > 0.1 { return false }
                }
            }
            return true
        }
        let fifth = rep.pixelsWide / 5
        #expect(!bare(0..<fifth))
        #expect(!bare(rep.pixelsWide - fifth..<rep.pixelsWide))
        // And it is not the portrait picture squeezed: the two differ in shape.
        let tall = try #require(ReplayExport.frame(replay, at: replay.duration * 0.4, aspect: .tall))
        #expect(tall.pixelsWide != rep.pixelsWide)
    }

    // MARK: - GIF

    @Test(arguments: ReplayExport.Aspect.allCases)
    func aGIFLoopsAtItsSizeAndLength(_ aspect: ReplayExport.Aspect) throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("replay.gif")
        var last = 0.0
        let plan = try ReplayExport.writeGIF(replay, to: url, aspect: aspect) { last = $0 }
        #expect(last == 1)
        #expect(plan == ReplayExport.gifPlans[0], "a demo turn fits the first plan")

        let bytes = try Data(contentsOf: url)
        #expect(bytes.starts(with: Array("GIF89a".utf8)))
        #expect(bytes.count <= ReplayExport.gifBudget)
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let count = CGImageSourceGetCount(src)
        #expect(count > 10, "a moving clip, not a still")
        #expect(count <= Int(replay.duration * plan.fps) + 1)

        let props = CGImageSourceCopyProperties(src, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        #expect(gif?[kCGImagePropertyGIFLoopCount] as? Int == 0, "loops forever")

        let first = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let size = plan.pixels(aspect)
        #expect(first?[kCGImagePropertyPixelWidth] as? Int == Int(size.width))
        #expect(first?[kCGImagePropertyPixelHeight] as? Int == Int(size.height))

        var total = 0.0
        for i in 0..<count {
            let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let g = p?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            total += (g?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (g?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0
        }
        #expect(abs(total - replay.duration) < 0.5, "plays for \(total) s, the clip is \(replay.duration) s")
        #expect(contents(dir) == ["replay.gif"], "no working files left beside it")
    }

    /// Over budget, the GIF steps down — fewer pixels, fewer frames — until it fits.
    @Test func aTightBudgetStepsTheGIFDown() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("small.gif")
        let roomy = dir.appendingPathComponent("roomy.gif")
        try ReplayExport.writeGIF(replay, to: roomy, aspect: .wide)
        let full = try Data(contentsOf: roomy).count
        let budget = full / 2
        let plan = try ReplayExport.writeGIF(replay, to: url, aspect: .wide, budget: budget)
        #expect(plan != ReplayExport.gifPlans[0])
        #expect(plan.scale < ReplayExport.gifPlans[0].scale)
        #expect(try Data(contentsOf: url).count <= budget)
    }

    @Test func aBudgetNothingFitsWritesNothing() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("never.gif")
        #expect(throws: (any Error).self) { try ReplayExport.writeGIF(replay, to: url, aspect: .tall, budget: 1) }
        #expect(contents(dir).isEmpty)
    }

    // MARK: - MP4

    @Test(.enabled(if: VideoEncoderProbe.works, "no H.264 encoder on this Mac"),
          arguments: ReplayExport.Aspect.allCases)
    func aVideoIsAsLongAsTheClipAndItsShape(_ aspect: ReplayExport.Aspect) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("replay.mp4")
        try ReplayExport.writeMP4(replay, to: url, aspect: aspect)
        #expect(contents(dir) == ["replay.mp4"])

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let frames = Double(Int(replay.duration * Double(ReplayExport.videoFPS)))
        #expect(abs(duration - frames / Double(ReplayExport.videoFPS)) < 0.05,
                "\(duration) s for a \(replay.duration) s clip")
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(size == aspect.pixels)
        let fps = try await track.load(.nominalFrameRate)
        #expect(abs(Double(fps) - Double(ReplayExport.videoFPS)) < 0.5)
        let codec = try await track.load(.formatDescriptions).first.map(CMFormatDescriptionGetMediaSubType)
        #expect(codec == kCMVideoCodecType_H264)
    }

    // MARK: - Cancel

    @Test(.enabled(if: VideoEncoderProbe.works, "no H.264 encoder on this Mac"))
    func aCancelledVideoLeavesNoFile() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cut.mp4")
        let cancel = ReplayExport.Cancel()
        #expect(throws: CancellationError.self) {
            try ReplayExport.writeMP4(replay, to: url, aspect: .wide, cancel: cancel) { p in
                if p > 0.3 { cancel.cancel() }
            }
        }
        #expect(contents(dir).isEmpty)
    }

    @Test func aCancelledGIFLeavesNoFile() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cut.gif")
        let cancel = ReplayExport.Cancel()
        #expect(throws: CancellationError.self) {
            try ReplayExport.writeGIF(replay, to: url, aspect: .tall, cancel: cancel) { p in
                if p > 0.3 { cancel.cancel() }
            }
        }
        #expect(contents(dir).isEmpty)
    }

    /// Saving over a file and then cancelling keeps the file that was there.
    @Test func aCancelKeepsWhatWasThere() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("kept.gif")
        try Data("before".utf8).write(to: url)
        let cancel = ReplayExport.Cancel()
        cancel.cancel()
        #expect(throws: CancellationError.self) {
            try ReplayExport.writeGIF(replay, to: url, aspect: .wide, cancel: cancel)
        }
        #expect(try Data(contentsOf: url) == Data("before".utf8))
        #expect(contents(dir) == ["kept.gif"])
    }
}
