import Cocoa

/// A living mark for each ring. `MascotDriver` tells one story at a time, and with
/// several agents it draws them side by side; a ring has room for one. So each agent
/// gets a driver of its own, fed only its own sessions, and every scene Clawd has
/// plays in his ring the way it plays in the pill.
///
/// Drivers exist only for the marks on screen. At rest, on the dots, there are none.
final class EdgeMascots {
    private var drivers: [String: MascotDriver] = [:]
    private let onMark: (String, NSImage) -> Void

    init(onMark: @escaping (String, NSImage) -> Void) { self.onMark = onMark }

    var playing: Set<String> { Set(drivers.keys) }

    func show(_ agents: Set<String>, sessions: [Session], systemColor: Bool) {
        for (id, driver) in drivers where !agents.contains(id) {
            driver.sink("edge", nil)
            // No sessions stops every timer it has, all but a one-shot that finds
            // nobody home.
            driver.update(sessions: [], systemColor: systemColor)
            drivers[id] = nil
        }
        for id in agents {
            let mine = sessions.filter { $0.agentID == id }
            guard !mine.isEmpty else {
                let sprite = IconRenderer.shared.sprite(for: Agent.byID(id))
                onMark(id, systemColor ? sprite.restingTemplate : sprite.restingColor)
                continue
            }
            let driver = drivers[id] ?? MascotDriver()
            driver.update(sessions: mine, systemColor: systemColor)
            if drivers[id] == nil {
                drivers[id] = driver
                driver.sink("edge") { [weak self] image, _ in self?.onMark(id, image) }
            }
        }
    }

    func stop() { show([], sessions: [], systemColor: false) }
}
