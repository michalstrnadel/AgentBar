import Cocoa

/// **Move to Its Own Worktree…** — the one item every surface shows for a colliding
/// row (`Lanes`). The click creates the worktree off the main queue, then opens the
/// launcher in it with the same agent and a prompt that says why; Return there is
/// still the person's. The session that was moved is not stopped or told anything.
final class LaneMenu: NSObject {
    static let shared = LaneMenu()

    static let title = "Move to Its Own Worktree…"

    /// The item for `s`, or nil when it cannot be moved (`Lanes.canMove`).
    func item(for s: Session) -> NSMenuItem? {
        guard Lanes.canMove(s) else { return nil }
        let item = NSMenuItem(title: Self.title, action: #selector(moveClicked(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = s
        item.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
        item.toolTip = Self.tooltip(s)
        return item
    }

    /// `menu` with the item appended (after a separator when it already has items).
    func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard let item = item(for: s) else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        out.addItem(item)
        return out
    }

    static func tooltip(_ s: Session) -> String {
        "Creates a git worktree beside \(s.project.isEmpty ? "the project" : s.project) on a new branch "
            + "from the last commit, then opens the launcher there with \(s.agent.name) and a prompt that "
            + "says why. Nothing in the current checkout changes, uncommitted work stays where it is, and "
            + "this session keeps running. Return starts the new one."
    }

    private var busy = Set<String>()

    @objc func moveClicked(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? Session else { return }
        move(s)
    }

    func move(_ s: Session) {
        guard busy.insert(s.id).inserted else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Lanes.plan(for: s).flatMap { plan in Lanes.create(plan).map { plan } }
            DispatchQueue.main.async {
                self.busy.remove(s.id)
                switch result {
                case .success(let plan):
                    let prompt = Lanes.prompt(for: s, plan: plan)
                    // An agent that takes no prompt on its command line gets it on the
                    // clipboard, as a handoff does.
                    if !s.agent.takesPrompt {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(prompt, forType: .string)
                    }
                    LauncherPanel.shared.show(
                        prefill: URLCommands.Prefill(cwd: plan.place.path, agent: s.agentID,
                                                     prompt: prompt),
                        handedFrom: s.agent.name, lane: plan.place.branch)
                case .failure(let why):
                    let alert = NSAlert()
                    alert.messageText = "Could not move \(s.agent.name) to its own worktree"
                    alert.informativeText = why.message
                        + (why == .noFreeName || why == .noGit || why == .notARepository || why == .noCommit
                           ? "\n\nNothing was changed." : "")
                    alert.alertStyle = .informational
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            }
        }
    }
}
