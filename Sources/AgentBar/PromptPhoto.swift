import Foundation

/// A picture the person sends with a prompt or a new task from the paired iPhone. It goes
/// the way of marks on a picture (`ShowMarks`): the same limits, the same folder for this
/// user only, drawn again before it is kept, and gone when nobody took the words.
enum PromptPhoto {
    /// The person's words, then where the picture is. Nil when they may not be sent.
    static func words(_ text: String, _ path: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return PhonePrompts.clean((t.isEmpty ? "Look at this picture and act on it." : t) + "\n\nThe picture: " + path)
    }

    static func send(session: String, text: String, picture: Data, id: String, sessions: @escaping () -> [Session], done: @escaping (Bool, String) -> Void) {
        ShowMarks.send(show: session, text: text, picture: picture, id: id, words: words, ended: "That session has ended",
                       sessions: sessions, owner: { $0 }, done: done)
    }

    /// Keeps the picture, then starts the task with words that say where it is. `go` is the
    /// start of any task, with all its own checks.
    static func start(agent: String, text: String, picture: Data, folder: URL = ShowMarks.folder,
                      allowed: Bool = PhoneHub.Prefs.prompts, paused: Bool = PauseSwitch.shared.isPaused,
                      go: @escaping (String, @escaping (Bool, String) -> Void) -> Void, done: @escaping (Bool, String) -> Void) {
        guard allowed else { done(false, DeskHub.notAllowed); return }
        guard !paused else { done(false, DeskHub.stopped); return }
        guard Agent.all.contains(where: { $0.id == agent && $0.takesPrompt }) else { done(false, "It takes no picture when it starts"); return }
        guard picture.count <= ShowMarks.limit else { done(false, "The picture is too large"); return }
        let name = ShowStore.newID()
        guard words(text, folder.appendingPathComponent(name + ".jpg").path) != nil else {
            done(false, text.count > PhonePrompts.limit - 300 ? "Too long for one message" : "A task cannot start with ! or /"); return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let made = ShowMarks.keep(picture, name, folder)
            DispatchQueue.main.async {
                switch made {
                case .failure(let why): done(false, why.text)
                case .success(let file):
                    guard let words = words(text, file.path) else { try? FileManager.default.removeItem(at: file); done(false, "Too long for one message"); return }
                    go(words) { ok, said in
                        if !ok { try? FileManager.default.removeItem(at: file) }
                        done(ok, said)
                    }
                }
            }
        }
    }
}
