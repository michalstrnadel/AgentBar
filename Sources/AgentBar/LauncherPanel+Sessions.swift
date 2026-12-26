import Cocoa

/// The launcher's other half: the sessions already running, listed under the field
/// and filtered by what is typed in it (`SessionSwitch`). ↓ walks into the list,
/// Return on a picked row brings that session's terminal forward — the same jump a
/// row click on the island or in the menu makes, waiting prompt handed back to its
/// terminal included. Nothing here answers anything.
extension LauncherPanel {
    /// Rebuilds the list from the live sessions and the field. A panel a link or a
    /// handoff filled in lists nothing: it is there to start one task, and a list
    /// that changes what the arrows do is the last thing a prompt to be read needs.
    func refreshSessions() {
        let all = (fromLink || handedFrom != nil || line != nil) ? [] : Self.sessions()
        let branches = Dictionary(all.map { ($0.id, $0.gitBranch) }, uniquingKeysWith: { a, _ in a })
        let picked = SessionSwitch.filter(all.map { SessionSwitch.Candidate($0, branch: branches[$0.id] ?? nil) },
                                          query: field.stringValue)
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        listed = picked.compactMap { byID[$0.id] }
        if let i = selectedSession, !listed.indices.contains(i) { selectedSession = nil }

        sessionList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, s) in listed.enumerated() {
            let row = LauncherSessionRow(session: s, branch: branches[s.id] ?? nil,
                                         ports: AgentPortsCache.shared.ports(for: s)) { [weak self] in
                self?.jump(to: s)
            }
            row.toolTip = s.cwd.isEmpty ? nil : s.cwd
            sessionList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sessionList.widthAnchor).isActive = true
            row.selected = i == selectedSession
        }
        sessionList.isHidden = listed.isEmpty
        fitToContent()
    }

    func moveSessionSelection(by delta: Int) {
        selectedSession = SessionSwitch.step(selectedSession, by: delta, count: listed.count)
        for case let (i, row as LauncherSessionRow) in sessionList.arrangedSubviews.enumerated() {
            row.selected = i == selectedSession
        }
        syncHint()
    }

    /// The jump: the panel closes first, so the terminal coming forward is not
    /// immediately covered, then the session is focused exactly as a row click
    /// focuses it.
    func jump(to s: Session) {
        close()
        AgentActions.focus(s, requests: Self.requests())
    }

    /// What Return will do with a session picked, said before it is pressed —
    /// including that a waiting prompt goes back to its terminal.
    static func jumpHint(_ s: Session) -> String {
        let name = s.project.isEmpty ? s.agent.name : s.project
        if s.entrypoint == "cloud" { return "⏎ opens \(name) where it runs" }
        return "⏎ jumps to \(name)" + (s.state.waitsOnHuman ? " — what it asks goes back to its terminal" : "")
    }

    // MARK: - Old conversations

    /// Not a list under the field: that would read every transcript at each letter of a task.
    func findButton() -> NSButton {
        let b = NSButton(title: "Search old conversations  ⌘F", target: self, action: #selector(findOld))
        b.isBordered = false
        b.font = .systemFont(ofSize: 11)
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = "Look for these words in what you and your agents have said"
        return b
    }

    /// With what is typed, unless somebody else wrote it.
    @objc func findOld() {
        let words = fromLink || handedFrom != nil || line != nil ? "" : field.stringValue
        close()
        WrapWindow.shared.showFind(words)
    }
}
