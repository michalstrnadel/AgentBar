import Foundation

extension PhoneHub.Peer: ComputerViewer {}

/// The phone's side of one-use computers. `openComputer` and `hand` came with a
/// signature from behind Face ID (`LinkAction.needsProof`); closing needs none.
extension PhoneHub {
    func computer(_ action: LinkAction, done: @escaping (Bool, String) -> Void) {
        let c = Computers.shared
        switch action {
        case .openComputer(let project):
            var folder: String?
            if let project {
                guard let f = Self.projectFolder(project, sessions()) else { done(false, "That project is not here any more"); return }
                folder = f
            }
            // Answered now: what it is doing is in the snapshot, and it may take minutes.
            let order = Computers.Order(folder: folder, project: folder.map { ($0 as NSString).lastPathComponent }, via: "phone")
            var why: String?
            let id = c.open(order) { if case .failure(let t) = $0 { why = t.text } }
            done(id != nil, id != nil ? "Opening" : why ?? "It could not be opened")
        case .closeComputer(let id):
            c.close(id, "it was closed on the phone", via: "phone")
            done(true, "Closing")
        case .hand(let id, let h):
            c.byPerson(id, h) { r in
                switch r { case .success: done(true, ""); case .failure(let t): done(false, t.text) }
            }
        default: done(false, "This Mac cannot do that yet")
        }
    }

    /// Only a folder the phone was offered for a task, by the id it was given (`PhoneStart`).
    static func projectFolder(_ project: String, _ sessions: [Session]) -> String? {
        PhoneStart.folders(sessions: sessions, history: HistoryStore.cached(), limit: 200).first { $0.id == project }?.cwd
    }
}
