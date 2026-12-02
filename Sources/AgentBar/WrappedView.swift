import AppKit

/// Wrapped in Your Day's window: the slides play through once when the year is
/// opened and stop on the summary. A click or → goes to the next slide, ← back one,
/// Space plays it again from the start, Esc closes, ⌘C copies the summary.
///
/// It lives inside a window the person opened, and its clock runs only while it
/// plays — about half a minute, once. Under Reduce Motion nothing moves: each slide
/// is shown finished and the arrows step through them.
final class WrappedView: NSView {
    private(set) var wrap = Wrapped.placeholder()
    private var t: Double = 0
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    var onCopy: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var count: Int { WrappedRenderer.slides(wrap).count }
    /// Where the sequence stops: the summary, fully in.
    private var end: Double { Double(max(0, count - 1)) * WrappedRenderer.slideSeconds + WrappedRenderer.slideSeconds }
    var isPlaying: Bool { timer != nil }
    var slide: Int { WrappedRenderer.index(at: t, count: count) }

    func load(_ w: Wrapped) {
        wrap = w
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(WrappedRenderer.spoken(w))
        needsDisplay = true
    }

    /// From the first slide.
    func play() { go(to: 0, playing: !reduceMotion) }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Slide `i`, settled — or, playing, from the moment it is in and on from there.
    private func go(to i: Int, playing: Bool) {
        stop()
        let i = max(0, min(count - 1, i))
        // Settled: every element of the slide is in, and the next has not started.
        t = playing ? (i == 0 ? 0 : Double(i) * WrappedRenderer.slideSeconds)
            : Double(i) * WrappedRenderer.slideSeconds + WrappedRenderer.slideSeconds - WrappedRenderer.transition - 0.01
        if playing {
            last = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        needsDisplay = true
    }

    private func tick() {
        let now = CACurrentMediaTime()
        t += min(0.1, now - last)
        last = now
        if t >= end - 0.01 {
            t = end - 0.01
            stop()
        }
        needsDisplay = true
    }

    func next() {
        if slide >= count - 1 { return play() }
        go(to: slide + 1, playing: !reduceMotion && isPlaying)
    }

    func previous() { go(to: slide - 1, playing: false) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        WrappedRenderer.draw(at: t, wrap: wrap, size: bounds.size, in: ctx)
    }

    override func mouseUp(with event: NSEvent) { next() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 124: next()                               // →
        case 123: previous()                           // ←
        case 49: play()                                // Space
        case 53: window?.performClose(nil)             // Esc
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" { onCopy?() }
            else { super.keyDown(with: event) }
        }
    }
}
