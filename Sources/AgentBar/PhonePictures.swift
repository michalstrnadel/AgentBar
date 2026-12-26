import Foundation

/// The pictures one phone asked for, one after another and never far ahead of the line: a
/// piece goes when the one before has left. A request waiting on the person overtakes them
/// (`PhonePost`), and a phone that asks and does not read costs this Mac one picture, not
/// all of them. One per connection, main queue only.
final class PhonePictures {
    static let most = 8
    private let backlog: () -> Int
    private let send: (LinkPicture) -> Void
    private let load: (String, @escaping ([LinkPicture]) -> Void) -> Void
    private var wanted: [String] = []
    private var pieces: ArraySlice<LinkPicture> = []
    private var loading = false
    /// The one being read or sent now, and whether its phone has stopped waiting for it.
    private var current: String?
    private var dropped = false

    init(backlog: @escaping () -> Int, send: @escaping (LinkPicture) -> Void,
         load: @escaping (String, @escaping ([LinkPicture]) -> Void) -> Void = PhonePictures.found) {
        self.backlog = backlog; self.send = send; self.load = load
    }

    /// What an agent showed, or something of a one-use computer (`LinkTrail`).
    static func found(_ id: String, _ done: @escaping ([LinkPicture]) -> Void) {
        id.hasPrefix(LinkTrail.prefix) ? Computers.shared.pieces(of: id, done: done) : ShowStore.shared.pieces(of: id, done: done)
    }

    func want(_ id: String) {
        // Asked for again while the one given up is still being read: that one will do.
        if loading, current == id { dropped = false; return }
        guard !wanted.contains(id) else { return }
        guard wanted.count < Self.most else { send(LinkPicture(id: String(id.prefix(64)), chunk: nil, done: true, error: "Too many pictures at once")); return }
        wanted.append(id)
        drained()
    }

    /// Nobody looks at it any more: what has not left yet stays here.
    func drop(_ id: String) {
        wanted.removeAll { $0 == id }
        guard current == id else { return }
        if loading { dropped = true } else { pieces = []; current = nil; drained() }
    }

    /// Bytes have left, or there is something new to send.
    func drained() {
        while !pieces.isEmpty, backlog() < PhonePost.full { send(pieces.removeFirst()) }
        guard pieces.isEmpty, !loading else { return }
        current = nil
        guard !wanted.isEmpty else { return }
        loading = true; dropped = false
        let id = wanted.removeFirst()
        current = id
        load(id) { [weak self] p in
            guard let self else { return }
            self.loading = false
            self.pieces = self.dropped ? [] : p[...]
            self.drained()
        }
    }
}
