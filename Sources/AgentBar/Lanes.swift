import Foundation

/// Lanes: one colliding session moved into a git worktree of its own.
///
/// Collision Radar says two sessions are on one file, or piling changes into one
/// checkout. The way out people already know is a worktree each, and this is that,
/// done once, on one click, for the session the person picked. AgentBar orchestrates
/// nothing: it does not watch for a second agent, does not move anyone on its own,
/// does not merge, and does not stop the session it moved.
///
/// What the click does, and the reasons it is safe:
///
/// - `git worktree add -b lane/<agent>-<id> <path> HEAD`, and nothing else in the
///   repository. A new branch and a new directory; no existing ref, file, index or
///   stash is touched. Both names are picked so they do not exist yet — and git
///   refuses an existing branch or a non-empty directory anyway.
/// - The worktree starts at the last commit. **Uncommitted work stays where it is**:
///   copying a shared checkout's changes would take the other agent's edits along
///   (on the very file they collided on), and moving them would take them from it.
///   The files this session edited are listed in the prompt instead, so the new
///   session can bring over what is its own — after the person read that and
///   pressed Return.
/// - It lives beside the repository, in `<repo>-lanes/`, not under AgentBar's own
///   folder: a worktree holds work, and work must outlive AgentBar being removed;
///   it stays on the repository's disk, where an editor and Finder find it.
/// - Then the launcher opens in it, with the same agent and a prompt that says why
///   (`LauncherPanel`). Return is the person's, as always (rule 3).
///
/// The planning half is pure and pinned against the CLI's (`agentbar lane`) by
/// `Tests/Fixtures/lane-plan`.
enum Lanes {
    /// Where the lane goes and what it is called.
    struct Place: Equatable {
        let path: String
        let branch: String
    }

    struct Plan: Equatable {
        /// The repository's working tree the session is in (`--show-toplevel`).
        let top: String
        let place: Place
        /// The session's edited files inside `top`, relative, newest first.
        let files: [String]
        /// The commit the lane starts from, short.
        let head: String
    }

    /// Branches go under this, so `git branch --list 'lane/*'` finds every one.
    static let branchPrefix = "lane/"

    // MARK: - Planning (pure)

    /// `.` and `..` resolved, trailing slash gone — spelling only. Not
    /// `standardizingPath`, which also drops `/private` when the shorter path exists,
    /// and the CLI's half has no such rule.
    static func std(_ p: String) -> String {
        guard p.hasPrefix("/") else { return p }
        return URL(fileURLWithPath: p).standardized.path
    }

    /// `<parent>/<repo>-lanes`, or the folder a lane already sits in: a lane of a
    /// lane goes beside it rather than one level deeper.
    static func folder(top: String) -> String {
        let t = std(top)
        let parent = (t as NSString).deletingLastPathComponent
        let name = (t as NSString).lastPathComponent
        if (parent as NSString).lastPathComponent.hasSuffix("-lanes") { return parent }
        return (parent as NSString).appendingPathComponent(name + "-lanes")
    }

    /// `claude-3f2a91`: the agent, then the session id's first six letters or digits.
    /// Lowercase ASCII and dashes only, so it is a safe ref and a safe folder name.
    static func slug(agent: String, session: String) -> String {
        func clean(_ s: String) -> String {
            var out = ""
            for ch in s.lowercased().unicodeScalars {
                if ("a"..."z").contains(ch) || ("0"..."9").contains(ch) {
                    out.unicodeScalars.append(ch)
                } else if !out.hasSuffix("-") {
                    out += "-"
                }
            }
            return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        let a = String(clean(agent).prefix(20)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let id = String(clean(session).replacingOccurrences(of: "-", with: "").prefix(6))
        return (a.isEmpty ? "agent" : a) + "-" + (id.isEmpty ? "session" : id)
    }

    /// The first free place: the slug, then `-2`, `-3`, … — free meaning no branch of
    /// that name and nothing at that path. Nil after 99 tries.
    static func place(top: String, agent: String, session: String,
                      branches: Set<String>, exists: (String) -> Bool) -> Place? {
        let dir = folder(top: top)
        let base = slug(agent: agent, session: session)
        for n in 1...99 {
            let name = n == 1 ? base : "\(base)-\(n)"
            let p = Place(path: (dir as NSString).appendingPathComponent(name), branch: branchPrefix + name)
            if !branches.contains(p.branch), !exists(p.path) { return p }
        }
        return nil
    }

    /// The files of `edits` (absolute, newest last, as the row carries them) that
    /// are inside `top`, relative to it, newest first, each once.
    static func files(edits: [String], top: String) -> [String] {
        let root = std(top)
        var seen = Set<String>()
        var out: [String] = []
        for p in edits.reversed() {
            let p = std(p)
            guard p.hasPrefix(root + "/") else { continue }
            let rel = String(p.dropFirst(root.count + 1))
            if !rel.isEmpty, seen.insert(rel).inserted { out.append(rel) }
        }
        return out
    }

    /// One line for the launcher's field: why the session is here, what it was
    /// doing, and where its uncommitted work still is.
    static func prompt(for s: Session, plan: Plan) -> String {
        let project = s.project.isEmpty ? (plan.top as NSString).lastPathComponent : s.project
        var why = "another agent was working in the same checkout"
        if let m = s.collision {
            why = m.kind == .file ? "another agent was editing \(m.name) in the same checkout"
                                  : "another agent was working in the same checkout"
        }
        var out = "You are now in a git worktree of your own (branch \(plan.place.branch), "
            + "from commit \(plan.head) of \(project)) because \(why)."
        let task = Handoff.clip(s.prompt, 140)
        out += task.isEmpty ? "" : " The task was: “\(task)”."
        let recap = Handoff.clip(s.recap, 120)
        if !recap.isEmpty { out += " Last update: “\(recap)”." }
        if plan.files.isEmpty {
            out += " Uncommitted work stays in \(plan.top); check `git -C \(plan.top) status` before redoing anything."
        } else {
            let shown = plan.files.prefix(5).joined(separator: ", ")
            let more = plan.files.count > 5 ? " and \(plan.files.count - 5) more" : ""
            out += " Your uncommitted edits stay in \(plan.top) (\(shown)\(more)): read "
                + "`git -C \(plan.top) diff -- <file>` and bring over only your own changes, "
                + "since the other agent edits there too."
        }
        out += " Do not change \(plan.top) itself. Then carry on here."
        return out
    }

    // MARK: - Offering

    /// Whether the row can be offered a lane at all: a collision on it, a local
    /// checkout that exists, and a git this Mac can run without a dialog.
    static func canMove(_ s: Session) -> Bool {
        guard s.collision != nil, s.entrypoint != "cloud", !DemoApproval.isDemo(s), !s.cwd.isEmpty,
              WorkDiff.tool != nil else { return false }
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: s.cwd, isDirectory: &dir), dir.boolValue else { return false }
        return Collisions.toplevel(Collisions.canonical(s.cwd)) != nil
    }

    // MARK: - Doing (git)

    enum Failure: Error, Equatable {
        case noGit
        case notARepository
        case noCommit
        case noFreeName
        case git(String)

        var message: String {
            switch self {
            case .noGit: return "git is not installed on this Mac."
            case .notARepository: return "The session's folder is not inside a git repository."
            case .noCommit: return "The repository has no commit yet, so there is nothing to start a worktree from."
            case .noFreeName: return "Every lane name for this session is already taken."
            case .git(let why): return why.isEmpty ? "git refused to create the worktree." : why
            }
        }
    }

    /// Reads the repository (three read-only git calls) and works out the lane.
    static func plan(for s: Session) -> Result<Plan, Failure> {
        plan(cwd: s.cwd, agent: s.agentID, id: s.id, edits: s.edits)
    }

    /// The same for a session that has not started yet (`Desks`), named by `id`.
    static func plan(cwd: String, agent: String, id: String, edits: [WorkSpans.Edit] = []) -> Result<Plan, Failure> {
        guard WorkDiff.tool != nil else { return .failure(.noGit) }
        let cwd = Collisions.canonical(cwd)
        guard let rawTop = WorkDiff.git(["rev-parse", "--show-toplevel"], in: cwd)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !rawTop.isEmpty
        else { return .failure(.notARepository) }
        let top = Collisions.canonical(rawTop)
        guard let head = WorkDiff.git(["rev-parse", "--verify", "--short", "HEAD^{commit}"], in: top)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !head.isEmpty
        else { return .failure(.noCommit) }
        let branches = Set((WorkDiff.git(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: top) ?? "")
            .split(separator: "\n").map(String.init))
        guard let place = place(top: top, agent: agent, session: id, branches: branches,
                                exists: { FileManager.default.fileExists(atPath: $0) })
        else { return .failure(.noFreeName) }
        let edits = edits.map { Collisions.canonical($0.path) }
        return .success(Plan(top: top, place: place, files: files(edits: edits, top: top), head: head))
    }

    /// The same folder inside the lane, when `cwd` is below the repository's top and the
    /// commit has it; otherwise the lane itself.
    static func inside(_ plan: Plan, cwd: String) -> String {
        let cwd = Collisions.canonical(cwd)
        guard cwd.hasPrefix(plan.top + "/") else { return plan.place.path }
        let path = plan.place.path + cwd.dropFirst(plan.top.count)
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue ? path : plan.place.path
    }

    /// `git worktree add -b <branch> <path> HEAD` in the repository. The only write.
    static func create(_ plan: Plan, timeout: TimeInterval = 120) -> Result<Void, Failure> {
        guard let tool = WorkDiff.tool else { return .failure(.noGit) }
        let args = ["-C", plan.top, "worktree", "add", "-b", plan.place.branch, plan.place.path, "HEAD"]
        let (code, output) = runCapturing(tool, args, timeout: timeout)
        guard code == 0 else {
            let line = output.split(separator: "\n").map(String.init)
                .last { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") } ?? output
            return .failure(.git(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return .success(())
    }

    /// Runs `tool`, stdout and stderr together, killed at the deadline (exit -1).
    private static func runCapturing(_ tool: String, _ args: [String], timeout: TimeInterval) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        let end = ProcessEnd(p)
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        var data = Data()
        let lock = NSLock()
        let done = DispatchSemaphore(value: 0)
        let reader = Thread {
            let read = pipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); data = read; lock.unlock()
            done.signal()
        }
        reader.start()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = done.wait(timeout: .now() + 1)
            return (-1, "git took longer than \(Int(timeout)) seconds and was stopped.")
        }
        end.wait()
        lock.lock(); defer { lock.unlock() }
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
