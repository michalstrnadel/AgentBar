import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A replay leaving the app: a frame as a PNG, or the clip as an MP4 or a GIF,
/// every frame from `ReplayRenderer` through `WrapExport`'s writers — the one
/// drawing the window shows, at another size.
enum ReplayExport {
    typealias Shape = WrapExport.Shape

    /// The clip's shape. Not a crop or a letterbox: `ReplayRenderer` lays the
    /// moment out again for each.
    enum Aspect: String, CaseIterable {
        /// 16:9 — a post, a README, a slide.
        case wide
        /// 9:16 — stories and shorts.
        case tall

        var pixels: CGSize {
            self == .wide ? CGSize(width: 1920, height: 1080) : CGSize(width: 1080, height: 1920)
        }

        var title: String {
            self == .wide ? "16:9 — 1920 × 1080" : "9:16 — 1080 × 1920, for stories"
        }

        /// What a saved file's name ends in.
        var suffix: String { self == .wide ? "" : " 9x16" }
    }

    /// Set from the main thread, read by the render between frames.
    final class Cancel: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
        func cancel() { lock.lock(); flag = true; lock.unlock() }
    }

    static let videoFPS = 30
    /// A GIF a post will take: "typical" is a whole clip, and a clip is at most
    /// `ReplayLevel.maxSeconds`.
    static let gifBudget = 8_000_000

    /// How a GIF is drawn: a fraction of the clip's pixels and a frame rate.
    struct GIFPlan: Equatable {
        let scale: CGFloat
        let fps: Double
        func pixels(_ a: Aspect) -> CGSize {
            CGSize(width: (a.pixels.width * scale).rounded(), height: (a.pixels.height * scale).rounded())
        }
    }

    /// Tried in order until one fits the budget: half size at 15 fps first, then
    /// smaller and slower. A GIF's delays are in hundredths, so every rate here
    /// is a whole number of them.
    static let gifPlans: [GIFPlan] = [
        GIFPlan(scale: 0.5, fps: 15),
        GIFPlan(scale: 0.4, fps: 12.5),
        GIFPlan(scale: 1.0 / 3, fps: 10),
        GIFPlan(scale: 0.25, fps: 10),
    ]

    static func frame(_ r: Replay, at t: Double, shape: Shape) -> NSBitmapImageRep? {
        ReplayRenderer.bitmap(at: t, replay: r, pixels: shape.pixels)
    }

    static func frame(_ r: Replay, at t: Double, aspect: Aspect) -> NSBitmapImageRep? {
        ReplayRenderer.bitmap(at: t, replay: r, pixels: aspect.pixels)
    }

    /// The clip as H.264 at 30 fps, full size. `url` gets the finished file or,
    /// on a cancel or a failure, nothing at all.
    static func writeMP4(_ r: Replay, to url: URL, aspect: Aspect = .wide, cancel: Cancel? = nil,
                         progress: (Double) -> Void = { _ in }) throws {
        try WrapExport.writeAtomically(to: url) { tmp in
            try WrapExport.writeMP4(to: tmp, size: aspect.pixels, seconds: r.duration, fps: videoFPS,
                                    isCancelled: { cancel?.isCancelled ?? false },
                                    progress: progress) { t, size, ctx in
                ReplayRenderer.draw(at: t, replay: r, size: size, in: ctx)
            }
        }
    }

    /// The clip as a looping GIF under `budget` bytes: the first of `gifPlans`
    /// whose sampled frames say it will fit, and if the whole clip still comes out
    /// over, the next one. No dither: flat pixels compress well and dither would
    /// only add grain to them. Like the video, all or nothing at `url`.
    @discardableResult
    static func writeGIF(_ r: Replay, to url: URL, aspect: Aspect = .wide, budget: Int = gifBudget,
                         cancel: Cancel? = nil, progress: (Double) -> Void = { _ in }) throws -> GIFPlan {
        let isCancelled = { cancel?.isCancelled ?? false }
        var plans = gifPlans[...]
        while let first = plans.first, plans.count > 1,
              estimatedGIFBytes(r, aspect: aspect, plan: first) > Double(budget) * 0.9 {
            if isCancelled() { throw CancellationError() }
            plans = plans.dropFirst()
        }
        var last: GIFPlan?
        try WrapExport.writeAtomically(to: url) { tmp in
            for plan in plans {
                last = plan
                let size = plan.pixels(aspect)
                try WrapExport.writeGIF(to: tmp, seconds: r.duration, fps: plan.fps, isCancelled: isCancelled,
                                        progress: progress) { t in
                    ReplayRenderer.bitmap(at: t, replay: r, pixels: size)
                }
                let bytes = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
                if bytes <= budget { return }
                try? FileManager.default.removeItem(at: tmp)
            }
            throw WrapExport.ExportError("the GIF would be larger than \(budget / 1_000_000) MB")
        }
        return last ?? gifPlans[0]
    }

    /// A GIF's size from a handful of its frames, each encoded alone: every
    /// frame of a replay moves (the camera follows Clawd), so the clip is about
    /// its frame count times the average. A little over, if anything — a frame
    /// alone carries its own palette.
    static func estimatedGIFBytes(_ r: Replay, aspect: Aspect, plan: GIFPlan, samples: Int = 6) -> Double {
        let size = plan.pixels(aspect)
        var total = 0
        var n = 0
        for i in 0..<samples {
            let t = r.duration * (Double(i) + 0.5) / Double(samples)
            guard let cg = ReplayRenderer.bitmap(at: t, replay: r, pixels: size)?.cgImage else { continue }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(dest, cg, nil)
            guard CGImageDestinationFinalize(dest) else { continue }
            total += data.length
            n += 1
        }
        guard n > 0 else { return 0 }
        return Double(total) / Double(n) * r.duration * plan.fps
    }

    // MARK: - Verification

    /// Frames across the clip in both shapes, the share-safe twin, the clip as a
    /// GIF (and an MP4 with `video`), and the window, into `dir`. Offscreen.
    static func renderForVerification(to dir: URL, video: Bool) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let replay = ReplayDemo.replay(named: true)
        var ok = true
        func write(_ rep: NSBitmapImageRep?, _ name: String) {
            guard let rep, let data = WrapExport.png(rep) else { ok = false; return }
            ok = (try? data.write(to: dir.appendingPathComponent(name))) != nil && ok
        }
        let n = 8
        for i in 0..<n {
            let t = replay.duration * Double(i) / Double(n - 1) * 0.999
            write(ReplayRenderer.bitmap(at: t, replay: replay, pixels: CGSize(width: 540, height: 960)),
                  String(format: "replay-%04.1fs.png", t))
        }
        for b in replay.level.beats {
            write(ReplayRenderer.bitmap(at: (b.arrive + b.leave) / 2, replay: replay,
                                        pixels: CGSize(width: 540, height: 960)),
                  String(format: "beat-%04.1fs.png", (b.arrive + b.leave) / 2))
        }
        if let bubble = replay.level.bubbles.first {
            write(frame(replay, at: (bubble.from + bubble.to) / 2, shape: .story), "replay-story-bubble.png")
        }
        write(frame(replay, at: replay.duration * 0.55, shape: .square), "replay-square.png")
        write(frame(replay.shareSafe(), at: replay.duration * 0.55, shape: .story), "replay-shared.png")
        for i in 0..<n {
            let t = replay.duration * Double(i) / Double(n - 1) * 0.999
            write(frame(replay, at: t, aspect: .wide), String(format: "wide-%04.1fs.png", t))
        }
        if let bubble = replay.level.bubbles.first {
            write(frame(replay, at: (bubble.from + bubble.to) / 2, aspect: .wide), "replay-wide-bubble.png")
        }
        do {
            for a in Aspect.allCases {
                try writeGIF(replay, to: dir.appendingPathComponent("replay-\(a.rawValue).gif"), aspect: a)
                if video { try writeMP4(replay, to: dir.appendingPathComponent("replay-\(a.rawValue).mp4"), aspect: a) }
            }
        } catch {
            FileHandle.standardError.write(Data("replay video: \(error)\n".utf8))
            ok = false
        }
        ok = WrapWindow.shared.renderReplayForVerification(replay, at: replay.duration * 0.4,
                                                           to: dir.appendingPathComponent("replay-window.png")) && ok
        return ok
    }
}

/// A made-up turn for the verification render and the tests: a bug found, a
/// test that fails, a wait on you, a fix, a pass.
enum ReplayDemo {
    static func turn(start: TimeInterval = 1_790_000_000) -> ReplayTurn {
        func tool(_ dt: TimeInterval, _ name: String, _ arg: String) -> TimelinePeek.Entry {
            .init(at: start + dt, item: .tool(name, arg))
        }
        func said(_ dt: TimeInterval, _ text: String) -> TimelinePeek.Entry {
            .init(at: start + dt, item: .said(text))
        }
        return ReplayTurn(entries: [
            said(3, "Let me look at how the hook handles a timeout."),
            tool(4, "Read", "permission.js"),
            tool(9, "Grep", "timeoutMs"),
            tool(14, "Read", "HookWiring.swift"),
            tool(16, "Read", "Session.swift"),
            said(40, "Found it: the prompt fires before the timer is cleared."),
            tool(42, "Edit", "permission.js"),
            tool(70, "Bash", "swift test --filter Permission"),
            said(98, "One test still fails; the fixture expects the old order."),
            tool(102, "Edit", "PermissionTests.swift"),
            tool(480, "Bash", "swift test"),
            tool(530, "WebFetch", "developer.apple.com"),
            said(560, "All tests pass. The hook now times out quietly."),
        ], failures: [
            ReplayLevel.Failure(at: start + 92, tests: true),
        ], prompted: start)
    }

    static func segments(start: TimeInterval = 1_790_000_000) -> [SessionTimeline.Segment] {
        [
            .init(phase: .working, start: start, end: start + 300),
            .init(phase: .waiting, start: start + 300, end: start + 430),
            .init(phase: .working, start: start + 430, end: start + 565),
        ]
    }

    static func replay(named: Bool) -> Replay {
        Replay(turn: turn(), segments: segments(), project: "agentbar", named: named)
    }
}
