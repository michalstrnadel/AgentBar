import Foundation

/// Whose hand is on the screen. The person's goes first: once they touch it, an agent's
/// next click or key waits until they have been quiet for a moment. It is then not done but
/// answered, because the screen is not the one the agent had looked at: it has to look
/// again first. Commands, files and pictures go on, they are not in anybody's way.
extension Computers {
    /// What an agent does with the screen itself.
    static let screenActs: Set<String> = ["click", "drag", "type", "key", "scroll", "go"]
    private var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Their keyboard is up on the phone. Nothing signed says so, so it holds an agent off for
    /// a minute and a half at most, until a hand of theirs does something or it was quiet.
    func holds(_ id: String) {
        guard let one = one(id) else { return }
        let since = one.holding.flatMap { clock - $0.last < 30 ? $0.since : nil } ?? clock
        one.holding = (since, clock)
        if clock - since < longestHold { touched(id) }
    }

    /// The person has it, or is about to.
    func touched(_ id: String) {
        guard let one = one(id), one.link.state == .ready else { return }
        one.touched = clock
        // Nobody has to be told who has a computer that only they use.
        if one.order.agent != nil || one.hands > 0, one.link.yours != true { one.link.yours = true; onChange?() }
        guard !one.letting else { return }
        one.letting = true
        letGo(one)
    }

    /// The person's own hand, which takes the screen for as long as it is at work.
    func byPerson(_ id: String, _ h: LinkHand, done: @escaping Done<[String: Any]>) {
        let one = one(id)
        one?.touching += 1
        one?.holding = nil
        touched(id)
        hand(id, h) { [weak self] r in
            one?.touching -= 1
            self?.touched(id)
            done(r)
        }
    }

    private func letGo(_ one: One) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, (one.touched ?? 0) + quiet - clock)) { [weak self, weak one] in
            guard let self, let one else { return }
            guard !self.held(one) else { self.letGo(one); return }
            one.letting = false
            if one.link.yours != nil { one.link.yours = nil; self.onChange?() }
            let w = one.turns
            one.turns = []
            w.forEach { $0() }
        }
    }

    func held(_ one: One) -> Bool { one.touching > 0 || one.touched.map { clock - $0 < quiet } == true }

    /// Nil when an agent may go on with the screen now; otherwise what to tell it, after it
    /// has waited for the person.
    func turn(_ id: String, done: @escaping (ComputerTrouble?) -> Void) {
        let look = ComputerTrouble("The person used the screen, so this was not done. Look at it again with shot, then go on", person: true)
        guard let one = one(id), one.link.state == .ready, let t = one.touched else { done(nil); return }
        guard held(one) else { done((one.looked ?? 0) > t ? nil : look); return }
        var over = false
        let waits = using(id, "Waiting", afterglow: 0)
        let end: (ComputerTrouble) -> Void = { why in
            guard !over else { return }
            over = true
            waits()
            done(why)
        }
        one.turns.append { end(look) }
        DispatchQueue.main.asyncAfter(deadline: .now() + longestTurn) {
            end(ComputerTrouble("The person is using the screen, so this was not done. Try again in a moment, and look with shot first", person: true))
        }
    }

    /// An agent took a picture: what it does next is about the screen as it was then.
    func looks(_ id: String) { one(id)?.looked = clock }

    /// An agent's text, in stretches, so that the person does not have to wait for the end of
    /// a long one.
    func typeForAgent(_ id: String, _ text: String, done: @escaping Done<[String: Any]>) {
        var rest = Substring(text)
        func next(_ last: Result<[String: Any], ComputerTrouble>) {
            guard case .success = last, !rest.isEmpty else { done(last); return }
            if rest.count < text.count, let one = one(id), held(one) {
                done(.failure(ComputerTrouble("The person took over after \(text.count - rest.count) of \(text.count) characters. Look at the screen again with shot, then go on", person: true))); return
            }
            let part = String(rest.prefix(40))
            rest = rest.dropFirst(40)
            hand(id, .text(part), by: .agent, done: next)
        }
        // Checked whole: half of a text that cannot be typed is worse than none.
        guard Self.text(text) != nil else { done(.failure(ComputerTrouble("That text cannot be typed"))); return }
        next(.success([:]))
    }
}
