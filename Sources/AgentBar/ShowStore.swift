import Foundation

/// What the agents have shown lately (`agentbar show`): `shows/<id>.png` or `.jpg`, and
/// beside each a `.json` with its words. The newest forty, none for longer than a week.
/// Main queue only; the bytes are read and written off it.
final class ShowStore {
    static let shared = ShowStore()
    static let keep = 40
    static let maxAge: TimeInterval = 7 * 86_400
    /// Well inside `LinkFrames.limit` once it is base64 in JSON.
    static let piece = 256 * 1_024

    private struct Kept: Codable { var show: LinkShow; var ext: String }

    let dir: URL
    private var kept: [Kept] = []
    private let disk = DispatchQueue(label: "agentbar.shows", qos: .userInitiated)

    /// Something new, or something gone.
    var onChange: () -> Void = { PhoneHub.shared.changed() }
    /// A new picture was put before the person. For a quiet notification; nothing here
    /// shows anything by itself.
    var onShown: ((LinkShow) -> Void)?

    init(dir: URL = AgentBarHome.url("shows", isDirectory: true)) { self.dir = dir }

    /// Newest first.
    var shows: [LinkShow] { kept.map(\.show) }
    func last(session: String) -> LinkShow? { kept.first { $0.show.session == session }?.show }
    func file(_ id: String) -> URL? { kept.first { $0.show.id == id }.map(file) }
    private func file(_ k: Kept) -> URL { dir.appendingPathComponent(k.show.id + "." + k.ext) }
    private func words(_ k: Kept) -> URL { dir.appendingPathComponent(k.show.id + ".json") }

    /// Reads what an earlier run kept, and clears away whatever does not belong together.
    func load(now: Date = Date()) {
        guard OwnFile.folder(dir) else { return }
        let fm = FileManager.default
        let names = Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
        kept = names.filter { $0.hasSuffix(".json") }.compactMap { name in
            guard let d = OwnFile.read(dir.appendingPathComponent(name), limit: 16_384), let k = LinkProtocol.decode(Kept.self, d),
                  k.show.id + ".json" == name, Self.validID(k.show.id), ["png", "jpg"].contains(k.ext),
                  names.contains(k.show.id + "." + k.ext) else { return nil }
            return k
        }.sorted { $0.show.ts > $1.show.ts }
        let mine = Set(kept.flatMap { [file($0).lastPathComponent, words($0).lastPathComponent] })
        for n in names.subtracting(mine) where ["json", "png", "jpg", "tmp"].contains((n as NSString).pathExtension) {
            try? fm.removeItem(at: dir.appendingPathComponent(n))
        }
        prune(now: now)
    }

    static func newID() -> String { UUID().uuidString.lowercased() }
    static func validID(_ s: String) -> Bool { s.count == 36 && UUID(uuidString: s) != nil }

    /// Keeps a finished picture. `done` says whether the disk took it.
    func add(_ show: LinkShow, _ made: ShowPicture.Made, done: @escaping (Bool) -> Void) {
        let k = Kept(show: show, ext: made.ext), picture = file(k), words = words(k), dir = dir
        disk.async {
            let ok = OwnFile.folder(dir) && OwnFile.write(made.data, to: picture) && OwnFile.write(LinkProtocol.encode(k), to: words)
            if !ok { try? FileManager.default.removeItem(at: picture) }
            DispatchQueue.main.async { [self] in
                if ok {
                    kept.insert(k, at: 0)
                    prune()
                    onChange()
                    onShown?(show)
                }
                done(ok)
            }
        }
    }

    /// Past forty, or past a week, a picture goes with its file.
    func prune(now: Date = Date()) {
        let edge = now.timeIntervalSince1970 - Self.maxAge
        let stay = Array(kept.filter { $0.show.ts > edge }.prefix(Self.keep))
        guard stay.count != kept.count else { return }
        let ids = Set(stay.map(\.show.id))
        for k in kept where !ids.contains(k.show.id) {
            try? FileManager.default.removeItem(at: file(k))
            try? FileManager.default.removeItem(at: words(k))
        }
        kept = stay
        onChange()
    }

    /// The picture for the phone, in pieces and in order. Only ever one that is listed:
    /// the id picks from memory and never becomes a path by itself.
    func pieces(of id: String, done: @escaping ([LinkPicture]) -> Void) {
        guard let url = file(id) else {
            done([LinkPicture(id: id, chunk: nil, done: true, error: "That picture is gone")]); return
        }
        disk.async {
            let data = OwnFile.read(url, limit: ShowPicture.sharp * 2 + 1)
            DispatchQueue.main.async {
                guard let data else { done([LinkPicture(id: id, chunk: nil, done: true, error: "The picture could not be read")]); return }
                done(Self.pieces(id, data))
            }
        }
    }

    static func pieces(_ id: String, _ data: Data) -> [LinkPicture] {
        stride(from: 0, to: data.count, by: piece).map { i in
            let end = min(i + piece, data.count)
            return LinkPicture(id: id, chunk: data.subdata(in: i..<end), done: end == data.count, error: nil)
        }
    }
}
