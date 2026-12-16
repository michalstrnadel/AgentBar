import Cocoa

/// Calls back once per display frame while something on the edge island moves, and
/// does not exist the rest of the time. The display's own link from macOS 14 on, a
/// 60 Hz timer before that.
final class EdgeTicker: NSObject {
    private let onFrame: (CFTimeInterval) -> Void
    private var stopLink: (() -> Void)?
    private var last: CFTimeInterval?

    init(onFrame: @escaping (CFTimeInterval) -> Void) { self.onFrame = onFrame }

    var running: Bool { stopLink != nil }

    func start(in view: NSView) {
        guard !running else { return }
        last = nil
        if #available(macOS 14.0, *) {
            let link = view.displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            stopLink = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick),
                              userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            stopLink = { timer.invalidate() }
        }
    }

    /// Also what lets this object go: the link and the timer both hold on to it.
    func stop() {
        stopLink?()
        stopLink = nil
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        // A display that slept, or a stalled main thread, is not a reason to jump.
        let dt = min(now - (last ?? now - 1.0 / 60), 0.05)
        last = now
        onFrame(dt)
    }
}
