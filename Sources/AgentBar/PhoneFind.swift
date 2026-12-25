import Foundation

/// Old conversations for the paired iPhone: the Mac looks and the phone gets what was found
/// (`OldTalks`). One search for each phone; the next letter or a closed line ends it. Main
/// queue only.
extension PhoneHub.Prefs {
    /// With the prompts' switch: who may tell an agent what to do could have it read them out.
    static var oldTalks: Bool { testing || (enabled && prompts) }
}

enum PhoneFind {
    static let off = "Turn on Prompts and tasks from the iPhone on the Mac: Settings ▸ iPhone App"
    /// Another answer and another Mac's worth of conversations in the tests.
    static var allowed: () -> Bool = { PhoneHub.Prefs.oldTalks }
    static var talks = OldTalks.shared
    private static var searches: [ObjectIdentifier: OldTalks.Search] = [:]
    private static let reading = DispatchQueue(label: "agentbar.phone-find", qos: .userInitiated)

    static func answer(_ m: PhoneMessage, to peer: PhoneHub.Peer) {
        switch m {
        case .wantFound(let words):
            left(peer)
            guard let words else { return }
            guard allowed() else { peer.post.found(LinkFound(words: words, done: true, missing: off)); return }
            guard words.count <= LinkWords.longest else { peer.post.found(LinkFound(words: words, done: true)); return }
            searches[ObjectIdentifier(peer)] = talks.search(words) { [weak peer] f in
                // Switched off while it looked.
                guard let peer, allowed() else { return }
                if f.done { searches[ObjectIdentifier(peer)] = nil }
                peer.post.found(f)
            }
        case .wantOldTalk(let ask):
            guard allowed() else { peer.send(.oldTalk(LinkOldTalk(ask: ask, missing: off))); return }
            let talks = self.talks
            reading.async { [weak peer] in
                let page = talks.page(ask)
                DispatchQueue.main.async { if allowed() { peer?.send(.oldTalk(page)) } }
            }
        default: break
        }
    }

    static func left(_ peer: PhoneHub.Peer) { searches.removeValue(forKey: ObjectIdentifier(peer))?.cancel() }
}
