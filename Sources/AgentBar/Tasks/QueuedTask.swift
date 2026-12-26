import Foundation

/// A task lined up for an agent, as this Mac keeps it.
struct QueuedTask: Codable, Equatable, Identifiable {
    var id = ShowStore.newID()
    var text: String
    var agent: String
    /// The folder it starts in, and the name a person knows it by.
    var cwd: String
    var project: String
    /// The session it goes into; nil for one that starts its own.
    var follows: String?
    var model: String?
    var lane = false
    /// The picture's file name among `TaskStore.photos`.
    var photo: String?
    var when: LinkTaskWhen = .next
    /// "phone" or "mac": which hands wrote it.
    var via = "mac"
    var state: LinkTask.State = .waiting
    var why = ""
    var addedAt: Double = 0
    var startedAt: Double?
    var endedAt: Double?
    var rev = 1
    /// `LinkTaskDraft.ref`
    var ref: String?
    /// The refill it waits for, when it waits for one.
    var refill: TaskRefill?
    /// Names this one handing-over, in the request and in whatever proves that it arrived.
    var token: String?
    /// When the session it goes into was last heard of, before that.
    var before: Double?
    /// Its agent was seen at work since.
    var began = false
    var desk: String?
    var session: String?
    var result: String?
    var branch: String?

    var isOpen: Bool { !state.isOver }
    var isRunning: Bool { state == .handing || state == .working || state == .needsYou }

    func link(_ session: (String) -> Bool) -> LinkTask {
        LinkTask(id: id, text: state == .waiting || state.holds ? text : PhoneSnapshot.cut(text, 300), agent: agent, agentName: Agent.byID(agent).name,
                 project: PhoneStart.id(cwd), projectName: project, follows: follows, model: model, lane: lane, hasPhoto: photo == nil ? nil : true,
                 when: when, state: state, why: why, addedAt: addedAt, startedAt: startedAt, endedAt: endedAt,
                 session: self.session.flatMap { session($0) ? $0 : nil }, result: result, branch: branch, rev: rev)
    }
}

/// The list on disk: one file, whole or not at all, for this user only. A task is written
/// down as being handed over before anything is handed over, so a crash can lose the
/// answer but never the question.
final class TaskStore {
    struct Page: Codable {
        var v = 1
        var tasks: [QueuedTask] = []
        /// How many were started since the person was last seen (`TaskQueue.most`).
        var alone = 0
    }

    static let version = 1
    let folder: URL
    var photos: URL { folder.appendingPathComponent("photos", isDirectory: true) }
    private var file: URL { folder.appendingPathComponent("tasks.json") }
    /// What the file holds was written by a newer AgentBar: left alone, and nothing is
    /// added to it.
    private(set) var isForeign = false

    init(folder: URL = AgentBarHome.url("tasks.d", isDirectory: true)) { self.folder = folder }

    func load() -> Page {
        guard let d = OwnFile.read(file, limit: 4_000_000) else { return Page() }
        struct Mark: Codable { var v: Int }
        if let m = try? JSONDecoder().decode(Mark.self, from: d), m.v > Self.version { isForeign = true; return Page() }
        if let p = try? JSONDecoder().decode(Page.self, from: d) { return p }
        // Not guessed at, and not thrown away either.
        rename(file.path, file.path + ".unreadable")
        return Page()
    }

    func save(_ p: Page) -> Bool {
        guard !isForeign, let d = try? JSONEncoder().encode(p) else { return false }
        return OwnFile.folder(folder) && OwnFile.write(d, to: file)
    }

    /// Draws the picture again and keeps it for as long as its task is on the list.
    func keep(_ picture: Data) -> Result<String, ShowRequest.Refusal> {
        guard picture.count <= ShowMarks.limit else { return .failure(.init("The picture is too large")) }
        return ShowPicture.make(from: picture).flatMap { m in
            let name = ShowStore.newID() + "." + m.ext
            guard OwnFile.folder(folder), OwnFile.folder(photos), OwnFile.write(m.data, to: photos.appendingPathComponent(name))
            else { return .failure(.init("The Mac could not keep the picture")) }
            return .success(name)
        }
    }

    /// Pictures whose task is gone.
    func prune(_ kept: Set<String>) {
        for n in (try? FileManager.default.contentsOfDirectory(atPath: photos.path)) ?? [] where !kept.contains(n) {
            try? FileManager.default.removeItem(at: photos.appendingPathComponent(n))
        }
    }
}
