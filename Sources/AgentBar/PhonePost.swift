import Foundation
import os

/// What one phone was sent last, and so what to send it next: the whole at first, then
/// only what moved, if that phone can take it (`LinkChanges`). On a slow road nothing
/// queues up: while bytes still wait to leave, the newest picture replaces the one that
/// has not been worked out yet. One per connection, main queue only.
final class PhonePost {
    static let signs = OSSignposter(subsystem: "com.michalstrnadel.agentbar", category: "phone")
    /// Waiting bytes at which a newer picture would only make things later.
    static let full = 64 * 1024

    private enum Slot: CaseIterable { case snapshot, screen, talk, trail, usage, found }
    private let backlog: () -> Int
    private let send: (MacMessage) -> Void
    private var held: [Slot: () -> Void] = [:]
    private(set) var takesChanges = false
    private var picture: LinkSnapshot?
    private var screen: LinkScreen?
    private var talk: LinkTalk?

    init(backlog: @escaping () -> Int, send: @escaping (MacMessage) -> Void) { self.backlog = backlog; self.send = send }

    /// It can take differences. Said again, it has lost its place and needs the whole.
    /// True when that has to be sent now.
    func canTakeChanges() -> Bool {
        defer { takesChanges = true }
        guard takesChanges else { return false }
        picture = nil
        return true
    }

    /// `anyway`: also when nothing moved, so that the phone knows this Mac is there.
    func tell(_ new: LinkSnapshot, anyway: Bool) {
        post(.snapshot) { [self] in
            let old = picture
            guard anyway || old?.content != new.content else { return }
            picture = new
            if takesChanges, let old, let c = LinkChanges(from: old, to: new) { send(.changes(c)) } else { send(.snapshot(new)) }
        }
    }

    /// A desk is opened, or closed: the next screen is a whole one.
    func turnScreen() { screen = nil; held[.screen] = nil }
    func show(_ new: LinkScreen) {
        post(.screen) { [self] in
            let old = screen
            screen = new
            if takesChanges, let old, let c = LinkScreenChange(from: old, to: new) { send(.screenChange(c)) } else { send(.screen(new)) }
        }
    }

    func turnTalk() { talk = nil; held[.talk] = nil }
    func say(_ new: LinkTalk) {
        post(.talk) { [self] in
            let old = talk
            talk = new
            if takesChanges, let old, let c = LinkTalkChange(from: old, to: new) { send(.talkChange(c)) } else { send(.talk(new)) }
        }
    }

    func trail(_ new: LinkTrail) { post(.trail) { [self] in send(.trail(new)) } }
    func usage(_ new: LinkUsageDetail) { post(.usage) { [self] in send(.usage(new)) } }
    func found(_ new: LinkFound) { post(.found) { [self] in send(.found(new)) } }

    private func post(_ slot: Slot, _ work: @escaping () -> Void) {
        guard backlog() < Self.full else { held[slot] = work; return }
        held[slot] = nil
        work()
    }

    /// Bytes have left.
    func drained() {
        guard !held.isEmpty else { return }
        for s in Slot.allCases { if let w = held[s] { post(s, w) } }
    }
}
