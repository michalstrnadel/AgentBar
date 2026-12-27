import Foundation

/// Notes for the paired iPhones in the person's own iCloud (`LinkCloud`): how a notification
/// gets there with no push key and no relay. One place for each phone that asked for it, made
/// when it asks and deleted with the pairing or the switch. It only writes; who hears what is
/// decided in `PhonePush`.
///
/// Main queue only.
final class PhoneNotes {
    var present: () -> Bool = { CloudMail.isPresent }
    var box: (String) -> MailBox? = { CloudMail(zone: $0, wakes: false) }
    var onChange: () -> Void = {}
    /// Seconds between two tries.
    var pause = 2.0

    /// Zones still to be deleted. Their names come from a key and say nothing.
    private(set) var owed: [String] { didSet { if keeps { UserDefaults.standard.set(owed, forKey: "phoneNotesOwed") } } }
    private var turn: Int { didSet { if keeps { UserDefaults.standard.set(turn, forKey: "phoneNotesTurn") } } }
    private let keeps: Bool
    private var desks: [String: Desk] = [:]

    init(keeps: Bool = true) {
        self.keeps = keeps
        owed = keeps ? UserDefaults.standard.stringArray(forKey: "phoneNotesOwed") ?? [] : []
        turn = keeps ? UserDefaults.standard.integer(forKey: "phoneNotesTurn") : 0
    }

    private final class Desk {
        let key: Data, notes: MailBox, quiet: MailBox
        var isUp = false, over = false, tries = 0
        var trouble: MailTrouble?
        /// What lies where: whose word it is and until when it means something.
        var left: [String: (id: String, until: Date)] = [:]
        /// Taken back lately, the newest last. Each word replaces the one before, which the
        /// phone may not have heard.
        var gone: [String] = []
        init(key: Data, notes: MailBox, quiet: MailBox) { self.key = key; self.notes = notes; self.quiet = quiet }
    }

    func isUp(_ phone: String) -> Bool { desks[phone]?.isUp == true }
    var isUp: Bool { desks.values.contains { $0.isUp } }
    var trouble: MailTrouble? { isUp ? nil : desks.values.compactMap(\.trouble).first }

    /// Exactly these phones and no other.
    func sync(_ phones: [PhonePairing]) {
        guard present() else { return }
        let want = Dictionary(phones.map { ($0.id, LinkPushSeal.key(pairing: $0.key)) }, uniquingKeysWith: { a, _ in a })
        var moved = false
        for (id, d) in desks where want[id] != d.key {
            d.over = true; desks[id] = nil; moved = true
            owed += [LinkCloud.notes(d.key), LinkCloud.quiet(d.key)].filter { !owed.contains($0) }
        }
        let kept = Set(want.values.flatMap { [LinkCloud.notes($0), LinkCloud.quiet($0)] })
        if owed.contains(where: kept.contains) { owed.removeAll(where: kept.contains) }
        for (id, key) in want where desks[id] == nil {
            guard let n = box(LinkCloud.notes(key)), let q = box(LinkCloud.quiet(key)) else { continue }
            let d = Desk(key: key, notes: n, quiet: q)
            desks[id] = d; moved = true
            open(d)
        }
        settle()
        if moved { onChange() }
    }

    private func open(_ d: Desk) {
        guard !d.over else { return }
        d.notes.make { [weak self] t in
            guard let self, !d.over else { return }
            if let t { self.failed(d, t); return }
            d.quiet.make { [weak self] t in
                guard let self, !d.over else { return }
                if let t { self.failed(d, t); return }
                d.isUp = true; d.trouble = nil; d.tries = 0
                self.onChange()
            }
        }
    }
    private func failed(_ d: Desk, _ t: MailTrouble) {
        let news = d.isUp || d.trouble != t
        d.isUp = false; d.trouble = t
        d.tries = min(d.tries + 1, 6)
        var s = pause * 5 * pow(2, Double(d.tries))
        if case .busy(let b) = t { s = max(s, b) }
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in self?.open(d) }
        if news { onChange() }
    }
    private func settle() {
        for zone in owed {
            box(zone)?.clear { [weak self] t in
                guard let self else { return }
                if t == nil { self.owed.removeAll { $0 == zone }; return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in if self?.owed.contains(zone) == true { self?.settle() } }
            }
        }
    }

    // MARK: - Writing

    /// Leaves it there, which makes Apple tell the phone. With it goes what is over: by itself
    /// a deletion would be told as well.
    func leave(_ note: LinkPushNote, for phone: String, now: Date, done: @escaping (MailTrouble?) -> Void) {
        guard let d = desks[phone], d.isUp, let sealed = LinkPushSeal.seal(note, key: d.key) else { done(.gone); return }
        d.gone.removeAll { $0 == note.id }
        let place = String(turn % LinkCloud.places)
        turn = (turn + 1) % LinkCloud.places
        let old = d.left.filter { $0.key != place && $0.value.until <= now }.map(\.key)
        for o in old { d.left[o] = nil }
        d.left[place] = (note.id, now.addingTimeInterval(LinkCloud.life(note)))
        write(d, d.notes, [place: Data(sealed.utf8)], old, done: done)
    }

    /// Without a sound: `note.gone` means nothing any more.
    func takeBack(_ note: LinkPushNote, for phone: String) {
        guard let d = desks[phone], d.isUp else { return }
        d.gone = (d.gone.filter { !note.gone.contains($0) } + note.gone).suffix(20)
        for (k, v) in d.left where note.gone.contains(v.id) { d.left[k]?.until = .distantPast }
        var n = note; n.gone = d.gone
        guard let sealed = LinkPushSeal.seal(n, key: d.key) else { return }
        write(d, d.quiet, [LinkCloud.quietPlace: Data(sealed.utf8)], []) { _ in }
    }

    /// The same bytes in the same place each time, so a try that did arrive is not a second note.
    private func write(_ d: Desk, _ box: MailBox, _ items: [String: Data], _ drop: [String], tries: Int = 0, done: @escaping (MailTrouble?) -> Void) {
        box.put(items, drop: drop) { [weak self] t in
            guard let self, let t else { done(t); return }
            guard !d.over else { done(.gone); return }
            guard t == .offline || t.isBusy else { self.failed(d, t); done(t); return }
            guard tries < 3 else { done(t); return }
            var s = self.pause * pow(2, Double(tries))
            if case .busy(let b) = t { s = max(s, min(b, 30)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let self, !d.over else { done(.gone); return }
                self.write(d, box, items, drop, tries: tries + 1, done: done)
            }
        }
    }

    // MARK: - In words

    static func words(_ t: MailTrouble) -> String {
        switch t {
        case .signedOut: "Your Mac is not signed in to iCloud. Sign in there with the Apple Account of your iPhone"
        case .full: "Your iCloud storage is full, and notifications go through it"
        case .absent: "Apple does not let this copy of AgentBar use iCloud"
        case .gone, .offline, .busy: "iCloud does not answer your Mac right now. It keeps trying"
        }
    }
}
