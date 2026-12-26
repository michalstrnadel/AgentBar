import Cocoa
import CryptoKit

/// This Mac at the mailbox (`LinkMail`): one for each paired phone, while **Reach this Mac
/// from anywhere** is on. It leaves a door there, waits for somebody to knock, and hands the
/// line to `PhoneHub` like any other connection.
///
/// - **A door is good once.** A knock that comes again, or was put back from an old copy, has
///   no door left to come in by.
/// - **A new line ends the old one,** so what an old one still had on its way is not read.
/// - **Removed means gone:** the mailbox is deleted with everything in it, and if iCloud
///   cannot be reached right now, as soon as it can.
///
/// Main queue only.
final class PhoneMail {
    /// Older than this, a knock is from somebody who has left.
    static let stale: TimeInterval = 120
    /// Nobody is there: how often to look when iCloud wakes us, and when it does not.
    static let woken: TimeInterval = 300, alone: TimeInterval = 30
    /// So often for a while after this Mac told the phone something: the answer may come now.
    static let soon: TimeInterval = 4, expecting: TimeInterval = 300

    var present: () -> Bool = { CloudMail.isPresent }
    var box: (String) -> MailBox? = { CloudMail(zone: $0) }
    /// A line, whose it is, and the half of the handshake it began with.
    var adopt: (MailPipe, String, Prepared) -> Void = { _, _, _ in }
    /// It is here on a better road, so nobody has to look out for it.
    var isNear: (String) -> Bool = { _ in false }
    var onChange: () -> Void = {}
    var pace = MailPipe.Pace()
    /// Mailboxes still to be deleted: a name out of the key, which says nothing.
    var owed: [String] = UserDefaults.standard.stringArray(forKey: "phoneMailOwed") ?? [] {
        didSet { if keeps { UserDefaults.standard.set(owed, forKey: "phoneMailOwed") } }
    }
    private let keeps: Bool
    private var desks: [String: Desk] = [:]
    /// iCloud has woken this Mac in time at least once, so it need not ask all the while.
    fileprivate(set) var isWoken = false

    struct Prepared { var key: Curve25519.KeyAgreement.PrivateKey; var hello: Data }

    init(keeps: Bool = true) { self.keeps = keeps; if !keeps { owed = [] } }

    /// Somebody can come in through it.
    var isUp: Bool { desks.values.contains { $0.isUp } }
    /// Why not, when that is known.
    var trouble: MailTrouble? { isUp ? nil : desks.values.compactMap(\.trouble).first }

    /// Exactly these phones and no other. `clear` is false only when the app quits.
    func sync(_ phones: [PhonePairing]) {
        guard present() else { return }
        let want = Dictionary(phones.map { (MailSeal(pairing: $0.key).zone, $0) }, uniquingKeysWith: { a, _ in a })
        for (zone, d) in desks where want[zone] == nil {
            d.shut()
            desks[zone] = nil
            if !owed.contains(zone) { owed.append(zone) }
        }
        // One that is wanted again is not to be deleted under it.
        if owed.contains(where: { want[$0] != nil }) { owed.removeAll { want[$0] != nil } }
        for (zone, p) in want where desks[zone] == nil {
            guard let b = box(zone) else { continue }
            let d = Desk(phone: p.id, seal: MailSeal(pairing: p.key), box: b, mail: self)
            desks[zone] = d
            d.open()
        }
        settle()
        onChange()
    }

    /// Deletes what is still owed, now and until it works.
    private func settle() {
        for zone in owed {
            guard let b = box(zone) else { continue }
            b.clear { [weak self] t in
                guard let self else { return }
                if t == nil { self.owed.removeAll { $0 == zone }; return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in if self?.owed.contains(zone) == true { self?.settle() } }
            }
        }
    }

    /// iCloud says something came.
    func pushed() {
        isWoken = true
        desks.values.forEach { $0.lookNow() }
    }
    /// A notification went to that phone, and what the person does about it comes through here.
    func expects(_ phone: String) {
        for d in desks.values where d.phone == phone { d.expected = pace.clock(); d.lookNow() }
    }
    /// The Mac woke, or the network changed.
    func lookNow() { desks.values.forEach { $0.lookNow() } }

    // MARK: - One phone's

    fileprivate final class Desk {
        let phone: String
        private let seal: MailSeal, box: MailBox
        private unowned let mail: PhoneMail
        private var door: (id: String, mine: Prepared)?
        private var last: String?
        private(set) var pipe: MailPipe?
        private(set) var isUp = false
        private(set) var trouble: MailTrouble?
        private var over = false, looking = false, again = false
        private var turn = 0, tries = 0
        var expected = -Double.infinity

        init(phone: String, seal: MailSeal, box: MailBox, mail: PhoneMail) { self.phone = phone; self.seal = seal; self.box = box; self.mail = mail }

        func open() {
            guard !over else { return }
            box.make { [weak self] t in
                guard let self, !self.over else { return }
                if let t { self.failed(t); return }
                self.hang { self.next(0) }
            }
        }

        private func failed(_ t: MailTrouble) {
            isUp = false
            if trouble != t { trouble = t; mail.onChange() }
            tries = min(tries + 1, 6)
            // Signed out or full is for the person to mend; the rest mends itself.
            var s = mail.pace.retry * 5 * pow(2, Double(tries))
            if case .busy(let b) = t { s = max(s, b) }
            turn += 1
            let my = turn
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in if let self, self.turn == my { self.open() } }
        }

        /// A new door in the place of the old one.
        private func hang(_ then: @escaping () -> Void = {}) {
            let key = Curve25519.KeyAgreement.PrivateKey()
            let hello = LinkProtocol.encode(LinkHandshake.ServerHello(v: LinkProtocol.version, key: key.publicKey.rawRepresentation))
            let id = Base64URL.encode(LinkRandom.bytes(9)), name = seal.name("door")
            door = (id, Prepared(key: key, hello: hello))
            guard let d = seal.seal(MailDoor(id: id, hello: hello, last: last), as: name) else { return }
            box.put([name: d], drop: []) { [weak self] t in
                guard let self, !self.over else { return }
                if let t { self.failed(t); return }
                self.tries = 0
                let news = !self.isUp || self.trouble != nil
                self.isUp = true; self.trouble = nil
                if news { self.mail.onChange() }
                then()
            }
        }

        func shut() {
            over = true; turn += 1
            pipe?.close(); pipe = nil
        }

        func lookNow() { if isUp { looking ? (again = true) : next(0) } }

        private func next(_ s: TimeInterval? = nil) {
            turn += 1
            let my = turn
            let quiet = mail.isNear(phone) ? PhoneMail.woken : mail.pace.clock() - expected < PhoneMail.expecting ? PhoneMail.soon : mail.isWoken ? PhoneMail.woken : ProcessInfo.processInfo.isLowPowerModeEnabled ? PhoneMail.alone * 4 : PhoneMail.alone
            let busy = pipe.map { mail.pace.clock() - $0.heard < 20 ? mail.pace.look : mail.pace.look * 2 }
            DispatchQueue.main.asyncAfter(deadline: .now() + (s ?? busy ?? quiet * mail.pace.retry)) { [weak self] in
                if let self, self.turn == my { self.look() }
            }
        }

        private func look() {
            guard !over, !looking else { return }
            // Before anything is read: after a night's sleep the line is over, whatever came.
            if let p = pipe, mail.pace.clock() - p.heard > MailPipe.silence { p.close() }
            looking = true
            box.look { [weak self] r in
                guard let self else { return }
                self.looking = false
                guard !self.over else { return }
                switch r {
                case .success(let items): self.read(items)
                case .failure(.gone):
                    // Emptied from outside: made again, without who was in it.
                    self.pipe?.close(); self.isUp = false; self.box.lookAgain(); self.failed(.gone); return
                case .failure(let t) where t == .offline || t.isBusy: break
                case .failure(let t): self.pipe?.close(); self.failed(t); return
                }
                let more = self.again
                self.again = false
                self.next(more ? 0 : nil)
            }
        }

        private func read(_ items: [MailItem]) {
            var junk: [String] = [], notes: [(MailNote, String)] = [], missed = false
            for i in items where i.name != seal.name("door") {
                guard let n = seal.open(MailNote.self, i) else { junk.append(i.name); continue }
                if !n.mac, n.n == 0, let d = n.door, n.line != pipe?.line {
                    guard let mine = door, d == mine.id, i.age < PhoneMail.stale else { missed = missed || i.age < PhoneMail.stale; junk.append(i.name); continue }
                    begin(n.line, mine.mine)
                }
                notes.append((n, i.name))
            }
            for (n, name) in notes {
                if n.line != pipe?.line { junk.append(name) } else if !n.mac { pipe?.take(n, name: name) }
            }
            if !junk.isEmpty { box.put([:], drop: junk) { _ in } }
            // Knocked at a door that is no more: a new one tells it to come again.
            if missed { hang() }
        }

        private func begin(_ line: String, _ mine: Prepared) {
            pipe?.close()
            let p = MailPipe(box: box, seal: seal, line: line, pace: mail.pace)
            pipe = p
            last = line
            door = nil
            mail.adopt(p, phone, mine)
            let theirs = p.onClose
            p.onClose = { [weak self, weak p] why in
                theirs?(why)
                guard let self, self.pipe === p else { return }
                self.pipe = nil
                // The next look sees everything and sweeps out what is left of it.
                self.box.lookAgain()
            }
            hang()
        }
    }
}
