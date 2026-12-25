import Foundation

/// What the person drew on a picture an agent showed, on its way back to that agent: a
/// signed prompt from the paired iPhone that names one file with the marked picture.
///
/// It is held to every rule of a prompt (`PhonePrompts`): its switch, its text, one at a
/// time, the ledger. The session is the one that showed the picture and is looked up
/// here, never named by the phone. The picture is drawn again before it is kept
/// (`ShowPicture`), in `marks/` for this user only, and goes if the prompt was not taken.
enum ShowMarks {
    /// Well inside a frame from the phone (1 MB), once it is base64 twice over.
    static let limit = 480_000
    static let keep = 40
    static let maxAge: TimeInterval = 7 * 86_400
    static var folder: URL { AgentBarHome.url("marks", isDirectory: true) }

    /// The person's words, then where the picture is. The show's own title stays out: it
    /// is an agent's text, and this goes in as the person's.
    static func words(_ text: String, _ path: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return PhonePrompts.clean((t.isEmpty ? "I marked something on the picture you showed me. Look at it and act on it." : t)
            + "\n\nThe picture with my marks: " + path)
    }

    static func send(show id: String, text: String, picture: Data, id command: String, folder: URL = ShowMarks.folder,
                     words: @escaping (String, String) -> String? = ShowMarks.words, ended: String = "The session that showed it has ended",
                     sessions: @escaping () -> [Session],
                     owner: @escaping (String) -> String? = { id in ShowStore.shared.shows.first { $0.id == id }?.session },
                     block: @escaping (Session) -> String? = { PauseSwitch.shared.isPaused ? DeskHub.stopped : PhonePrompts.block(for: $0) },
                     deliver: @escaping (String, String, String, @escaping (Bool) -> Void) -> Void = { PhonePrompts.send($0, to: $1, id: $2, done: $3) },
                     record: @escaping ([String: Any], String) -> Void = { PhoneHub.record($0, id: $1) },
                     done: @escaping (Bool, String) -> Void) {
        /// The session, or why not. Asked twice: drawing the picture takes a moment.
        func find() -> Result<Session, ShowRequest.Refusal> {
            guard let sid = owner(id), let s = sessions().first(where: { $0.id == sid }) else { return .failure(.init(ended)) }
            if let why = block(s) { return .failure(.init(why)) }
            return PhonePrompts.sending.contains(sid) ? .failure(.init("One is still on its way")) : .success(s)
        }
        if case .failure(let why) = find() { done(false, why.text); return }
        guard picture.count <= limit else { done(false, "The picture is too large"); return }
        let name = ShowStore.newID()
        guard words(text, folder.appendingPathComponent(name + ".jpg").path) != nil else {
            done(false, text.count > PhonePrompts.limit - 300 ? "Too long for one message" : "A prompt cannot start with ! or /"); return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let made = keep(picture, name, folder)
            DispatchQueue.main.async {
                let file: URL
                switch made { case .success(let f): file = f; case .failure(let why): done(false, why.text); return }
                func gone(_ why: String) { try? FileManager.default.removeItem(at: file); done(false, why) }
                switch find() {
                case .failure(let why): gone(why.text)
                case .success(let s):
                    guard let words = words(text, file.path) else { gone("Too long for one message"); return }
                    deliver(words, s.id, command) { taken in
                        guard taken else { gone("The session did not pick it up. Try again"); return }
                        record(["kind": "prompt", "top": s.cwd, "session": s.id, "text": String(words.prefix(300))], command)
                        done(true, "Sent to \(s.agent.name)")
                    }
                }
            }
        }
    }

    /// Drawn again and written for this user only. Off the main queue.
    static func keep(_ picture: Data, _ name: String, _ folder: URL) -> Result<URL, ShowRequest.Refusal> {
        ShowPicture.make(from: picture).flatMap { m in
            let file = folder.appendingPathComponent(name + "." + m.ext)
            guard OwnFile.folder(folder), OwnFile.write(m.data, to: file) else { return .failure(.init("The Mac could not keep the picture")) }
            prune(folder)
            return .success(file)
        }
    }

    /// The newest forty, none for longer than a week, and nothing that is not ours.
    static func prune(_ folder: URL, now: Date = Date()) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { ["png", "jpg"].contains($0.pathExtension) && ShowStore.validID($0.deletingPathExtension().lastPathComponent) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (i, f) in files.enumerated() where i >= keep || now.timeIntervalSince(f.1) > maxAge { try? FileManager.default.removeItem(at: f.0) }
    }
}
