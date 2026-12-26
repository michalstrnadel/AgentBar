import CryptoKit
import Foundation

/// The mailbox: how the two talk when neither can open a line to the other. Each leaves
/// sealed notes in the person's own private iCloud database and takes the other's.
///
/// It is a `LinkPipe` like the Wi-Fi, so the handshake, the numbered frames, the
/// signatures and "one command, one time" are the same ones as everywhere else. What this
/// file adds is what a mailbox may do and a wire does not: notes come late, twice, in
/// the wrong order, not at all, or from last week. None of that may change what happens
/// on the Mac; at worst nothing happens and the phone says so.
///
/// Where it is kept is behind `MailBox`: iCloud (`CloudMail`), or memory in the tests.
enum MailTrouble: Error, Equatable {
    /// This copy of the app was built without iCloud.
    case absent
    case signedOut
    /// The person's iCloud storage is full.
    case full
    /// There is no such mailbox: never made, or emptied when the phone was removed.
    case gone
    case offline
    /// Come back after so many seconds.
    case busy(Double)
}

struct MailItem: Equatable {
    var name: String
    var data: Data
    /// Since it was last written, by the server's clock.
    var age: TimeInterval
}

/// One pair's mailbox. Callbacks on the main queue.
protocol MailBox: AnyObject {
    /// Makes it and asks to be woken when something comes. Only the Mac does: a phone
    /// that was removed must find nothing and be unable to make a new one.
    func make(_ done: @escaping (MailTrouble?) -> Void)
    /// What came since the last look; everything there is the first time.
    func look(_ done: @escaping (Result<[MailItem], MailTrouble>) -> Void)
    /// The next look starts from the beginning.
    func lookAgain()
    /// Writing a name again replaces what was there.
    func put(_ items: [String: Data], drop: [String], _ done: @escaping (MailTrouble?) -> Void)
    /// The mailbox with everything in it.
    func clear(_ done: @escaping (MailTrouble?) -> Void)
}

/// A second lock around everything in the mailbox, and names that say nothing. Without it
/// iCloud would hold the phone's id in the clear hello.
struct MailSeal {
    let zone: String
    private let lock: SymmetricKey, names: SymmetricKey

    init(pairing: Data) {
        func derive(_ info: String, _ n: Int = 32) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairing), salt: Data("agentbar.mail.v1".utf8),
                                   info: Data(info.utf8), outputByteCount: n)
        }
        lock = derive("lock"); names = derive("names")
        zone = "m" + derive("zone", 16).withUnsafeBytes { Self.hex($0) }
    }

    func name(_ what: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(what.utf8), using: names)).prefix(16).withUnsafeBytes { Self.hex($0) }
    }
    /// Good only under that name.
    func seal<T: Encodable>(_ v: T, as name: String) -> Data? {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        guard let plain = try? e.encode(v) else { return nil }
        return try? ChaChaPoly.seal(plain, using: lock, authenticating: Data(name.utf8)).combined
    }
    func open<T: Decodable>(_ t: T.Type, _ i: MailItem) -> T? {
        guard let box = try? ChaChaPoly.SealedBox(combined: i.data),
              let plain = try? ChaChaPoly.open(box, using: lock, authenticating: Data(i.name.utf8)) else { return nil }
        return try? PropertyListDecoder().decode(t, from: plain)
    }
    private static func hex(_ b: UnsafeRawBufferPointer) -> String { b.map { String(format: "%02x", $0) }.joined() }
}

/// The Mac's half of the next handshake, left there beforehand so that the phone need not
/// wait for it: its first note already carries something sealed. Good for one connection.
struct MailDoor: Codable, Equatable {
    var id: String
    var hello: Data
    /// The line that came in by the one before.
    var last: String?
}

/// A piece of what one side says on one connection.
struct MailNote: Codable, Equatable {
    var line: String
    var mac: Bool
    var n: Int
    var bytes: Data
    /// The Mac's clock as it wrote this; from the phone, the newest it has read. So the Mac
    /// knows how old the news was that a command answers, and trusts no clock but its own.
    var clock: Double?
    /// On the first: which door it came in by.
    var door: String?
    /// The last one.
    var end: Bool?
}

/// One connection through the mailbox. The phone looks into the box itself; on the Mac
/// `PhoneMail` does, because it also waits for the next one there.
final class MailPipe: LinkPipe {
    var onOpen: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClose: ((String) -> Void)?
    var onDrain: (() -> Void)?
    /// How long it holds back, so that a better road can win without iCloud being asked.
    var wait: TimeInterval = 0
    var frameLimit = LinkFrames.limit

    /// A command that answers something older than this is not done. The phone waits longer
    /// than that before it says "no answer" (`patience`), so what it gave up on never
    /// happens afterwards.
    static let late: TimeInterval = 60
    static let patience: TimeInterval = 80
    /// The other side is silent for so long: it is gone.
    static let silence: TimeInterval = 50
    static let piece = 480 * 1024
    /// Between two pictures of the Mac. What answers the person does not wait for it.
    static let apart: TimeInterval = 3

    /// How the tests make hours pass.
    struct Pace {
        var gather = 0.12, look = 1.2, calm = 4.0, apart = MailPipe.apart, retry = 1.0, giveUp = 40.0
        var clock: () -> Double = MailPipe.clock
    }

    /// It has seen the mailbox, and a door in it.
    private(set) var foundDoor = false
    private(set) var trouble: MailTrouble?
    let line: String
    private let box: MailBox, seal: MailSeal, isMac: Bool, pace: Pace
    private var door: MailDoor?
    private var out = Data(), nOut = 0, sending = false, planned = false
    private var nIn = 0, early: [Int: MailNote] = [:], gapSince: Double?
    private var frames = LinkFrames()
    private var used: [String] = []
    /// Newest of the Mac's clock that this end has read.
    private var clock: Double?
    private(set) var heard: Double
    private var stirred: Double, restUntil = -Double.infinity
    private var started = false, closed = false
    /// What it has written, for whoever tidies up after it.
    private(set) var written: [String] = []

    /// The phone's end.
    init(box: MailBox, seal: MailSeal, pace: Pace = Pace()) {
        self.box = box; self.seal = seal; isMac = false; self.pace = pace
        line = Base64URL.encode(LinkRandom.bytes(12))
        heard = pace.clock(); stirred = heard
    }
    /// The Mac's, for a line a phone has begun.
    init(box: MailBox, seal: MailSeal, line: String, pace: Pace = Pace()) {
        self.box = box; self.seal = seal; isMac = true; self.pace = pace; self.line = line
        heard = pace.clock(); stirred = heard
        frameLimit = 1024 * 1024
    }

    /// Goes on while the machine sleeps: an hour asleep is an hour late.
    static func clock() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }

    func start() {
        guard !started, !closed else { return }
        started = true
        guard !isMac else { return }
        after(wait) { [weak self] in self?.findDoor() }
    }

    private func after(_ s: TimeInterval, _ go: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: go) }

    // MARK: - The phone looks

    private func findDoor(since: Double? = nil) {
        guard !closed else { return }
        let since = since ?? pace.clock()
        box.look { [weak self] r in
            guard let self, !self.closed else { return }
            switch r {
            case .failure(let t): self.again(t, since: since) { self.findDoor(since: since) }
            case .success(let items):
                let name = self.seal.name("door")
                guard let i = items.first(where: { $0.name == name }), let d = self.seal.open(MailDoor.self, i) else {
                    // The mailbox is there, so the door may only not have got here yet.
                    guard self.pace.clock() - since < self.pace.giveUp / 5 else { self.fail(.gone); return }
                    self.box.lookAgain()
                    self.after(self.pace.look) { [weak self] in self?.findDoor(since: since) }
                    return
                }
                self.foundDoor = true
                self.door = d
                self.onOpen?()
                self.lookSoon()
            }
        }
    }

    private func lookSoon() {
        // Quick while something is expected, slower while nobody does anything.
        after(pace.clock() - stirred < 20 ? pace.look : pace.calm) { [weak self] in
            guard let self, !self.closed else { return }
            self.box.look { [weak self] r in
                guard let self, !self.closed else { return }
                switch r {
                case .success(let items): self.read(items)
                case .failure(let t) where t == .offline || t.isBusy: break
                case .failure(let t): self.fail(t); return
                }
                self.lookSoon()
            }
        }
    }

    private func read(_ items: [MailItem]) {
        for i in items {
            if i.name == seal.name("door"), nIn == 0, doorID != nil, let d = seal.open(MailDoor.self, i), d.id != doorID, d.last != line {
                // The door it knocked at was gone already. There is a new one.
                finish("another door"); return
            }
            guard let n = seal.open(MailNote.self, i), n.mac, n.line == line else { continue }
            take(n, name: i.name)
        }
    }

    // MARK: - In

    /// A note of this line. Twice, late or out of order is no matter; a hole that stays is
    /// the end of the line.
    func take(_ note: MailNote, name: String) {
        guard !closed, note.line == line, note.mac != isMac else { return }
        used.append(name)
        guard note.n >= nIn else { return }
        early[note.n] = note
        guard early.count <= 64 else { finish("too much"); return }
        while !closed, let n = early.removeValue(forKey: nIn) {
            nIn += 1
            // The Mac's own clock, sealed into what the phone read last. The first note has
            // none and carries no command: those wait until the Mac has spoken.
            if isMac, nIn > 1 {
                guard let c = n.clock, pace.clock() - c <= Self.late else { finish("late"); return }
            }
            heard = pace.clock(); stirred = heard
            if !isMac, let c = n.clock { clock = max(clock ?? c, c) }
            frames.append(n.bytes)
            do { while !closed, let f = try frames.next(limit: frameLimit) { onFrame?(f) } } catch { finish("bad"); return }
            if n.end == true { finish("closed") }
        }
        guard !early.isEmpty else { gapSince = nil; return }
        guard gapSince == nil else { return }
        gapSince = pace.clock()
        // Perhaps it is there and was only not told of.
        box.lookAgain()
        after(20) { [weak self] in if let self, let g = self.gapSince, self.pace.clock() - g >= 19 { self.finish("a piece is missing") } }
    }

    // MARK: - Out

    /// "Full" while a note is written and in the pause after it, so that only the newest
    /// picture is sent (`PhonePost`). What comes before that still goes along.
    var backlog: Int {
        !sending && pace.clock() >= restUntil ? out.count : max(out.count, 1024 * 1024)
    }

    func send(_ frame: Data) {
        guard !closed else { return }
        if let d = door {
            // The first is the hello, and its answer has been lying here.
            door = nil
            out.append(LinkFrames.frame(frame))
            doorID = d.id
            after(0) { [weak self] in self?.onFrame?(d.hello) }
        } else { out.append(LinkFrames.frame(frame)) }
        stirred = pace.clock()
        plan()
    }
    private var doorID: String?

    private func plan() {
        guard !planned, !sending, !out.isEmpty, !closed else { return }
        planned = true
        after(pace.gather) { [weak self] in self?.planned = false; self?.flush() }
    }

    private func flush(end: Bool = false) {
        guard !sending, !closed, !out.isEmpty || end else { return }
        let bytes = Data(out.prefix(Self.piece))
        var note = MailNote(line: line, mac: isMac, n: nOut, bytes: bytes, clock: isMac ? pace.clock() : clock)
        if end { note.end = true }
        if nOut == 0, !isMac { note.door = doorID }
        // The first is always at the same place: however often a sleeping Mac is asked for,
        // there is one note.
        let name = nOut == 0 && !isMac ? seal.name("knock") : seal.name("\(line)|\(isMac)|\(nOut)")
        guard let data = seal.seal(note, as: name) else { finish("bad"); return }
        nOut += 1
        written.append(name)
        let drop = used
        used = []
        if end { box.put([name: data], drop: drop) { _ in }; return }
        out = Data(out.dropFirst(bytes.count))
        sending = true
        write(name, data, drop, since: pace.clock())
    }

    /// The same note under the same name until it is there; twice there is once read.
    private func write(_ name: String, _ data: Data, _ drop: [String], since: Double) {
        box.put([name: data], drop: drop) { [weak self] t in
            guard let self, !self.closed else { return }
            if let t { self.again(t, since: since) { self.write(name, data, drop, since: since) }; return }
            self.sending = false
            self.stirred = self.pace.clock()
            guard self.out.isEmpty else { self.flush(); return }
            guard self.isMac else { self.onDrain?(); return }
            self.restUntil = self.pace.clock() + self.pace.apart
            self.after(self.pace.apart + 0.01) { [weak self] in if let self, !self.closed, self.backlog == 0 { self.onDrain?() } }
        }
    }

    private func again(_ t: MailTrouble, since: Double, _ go: @escaping () -> Void) {
        guard t == .offline || t.isBusy, pace.clock() - since < pace.giveUp else { fail(t); return }
        trouble = t
        var s = pace.retry
        if case .busy(let b) = t { s = max(s, min(b, 30)) }
        after(s) { [weak self] in if self?.closed == false { go() } }
    }

    // MARK: - The end

    private func fail(_ t: MailTrouble) { trouble = t; finish("\(t)") }

    /// Says goodbye if there was a line, so that the Mac does not go on for a minute.
    func close() {
        guard !closed else { return }
        if nOut > 0, !sending { flush(end: true) }
        finish("closed")
    }

    private func finish(_ why: String) {
        guard !closed else { return }
        closed = true
        early = [:]; out = Data()
        onClose?(why)
    }
}

extension MailTrouble {
    var isBusy: Bool { if case .busy = self { true } else { false } }
}

// MARK: - What it is not for

/// What the mailbox is too slow for: what runs live, and what is large. The phone does not
/// send it there, and the Mac does not answer it from there.
extension PhoneMessage {
    var needsLive: Bool {
        switch self {
        case .wantTalk(let id): return id != nil
        case .wantScreen(let id): return id != nil
        case .wantComputer(let id), .wantTrail(let id): return id != nil
        case .seen, .fetch, .wantPicture, .wantMemories, .wantMemory, .wantChanged, .wantChangedFile, .wantOldTalk, .wantWorks: return true
        case .wantFound(let words): return words != nil
        case .command(let c): return c.action?.needsLive ?? false
        case .pair, .wantDay, .wantUsage, .wantPoints, .wantRewindPreview, .wantLog, .wantMac, .holds, .push, .testPush,
             .takesChanges, .ping, .wantLive, .dropPicture, .wantSince, .wantMachine: return false
        }
    }
}

extension LinkAction {
    var needsLive: Bool {
        switch self {
        // Keys and fingers are useless seconds later, and pictures are large.
        case .type, .hand, .mark, .photo: return true
        case .start(_, _, _, let how): return how.photo != nil
        case .allow, .deny, .answer, .stopAll, .resume, .keepAwake, .keepAwakeOff, .keepAwakeExtend, .prompt, .rewind, .endDesk,
             .showDesk, .control, .saveMemory, .share, .unshare, .openComputer, .closeComputer, .stop, .fixChecks, .fixItself, .merge, .task: return false
        }
    }
}
