import Foundation
@testable import AgentBar

/// An iCloud account in memory, and what can go wrong with one. Main queue.
final class MemoryCloud {
    struct Record { var data: Data; var at: Double; var turn: Int }
    var zones: [String: [String: Record]] = [:]
    var turn = 0
    /// Its own clock, for how old a record is.
    var now = 0.0
    /// What each side asked of it.
    private(set) var looks = 0, puts = 0
    var trouble: MailTrouble?
    /// Every write that ever was, as somebody who may read the account sees it.
    private(set) var history: [(zone: String, name: String, data: Data)] = []

    // What a bad day does to what is handed out.
    var twice = false, backwards = false
    /// Told that it was written, and it was not.
    var losing: ((String) -> Bool)?
    /// Handed out only so many looks later.
    var lateBy = 0

    func put(_ zone: String, _ items: [String: Data], _ drop: [String]) -> MailTrouble? {
        puts += 1
        if let trouble { return trouble }
        guard zones[zone] != nil else { return .gone }
        turn += 1
        for (n, d) in items {
            history.append((zone, n, d))
            if losing?(n) != true { zones[zone]![n] = Record(data: d, at: now, turn: turn) }
        }
        for n in drop where items[n] == nil { zones[zone]![n] = nil }
        return nil
    }
    func look(_ zone: String, after: Int) -> Result<([MailItem], Int), MailTrouble> {
        looks += 1
        if let trouble { return .failure(trouble) }
        guard let all = zones[zone] else { return .failure(.gone) }
        let new = all.filter { $0.value.turn > after }.sorted { ($0.value.turn, $0.key) < ($1.value.turn, $1.key) }
        return .success((new.map { MailItem(name: $0.key, data: $0.value.data, age: now - $0.value.at) }, turn))
    }
}

final class MemoryBox: MailBox {
    let cloud: MemoryCloud, zone: String
    private var place = 0
    private var held: [(Int, [MailItem])] = [], n = 0
    init(_ cloud: MemoryCloud, _ zone: String) { self.cloud = cloud; self.zone = zone }

    private func soon(_ go: @escaping () -> Void) { DispatchQueue.main.async(execute: go) }
    func make(_ done: @escaping (MailTrouble?) -> Void) {
        soon { [self] in
            if let t = cloud.trouble { done(t); return }
            if cloud.zones[zone] == nil { cloud.zones[zone] = [:] }
            done(nil)
        }
    }
    func lookAgain() { place = 0 }
    func look(_ done: @escaping (Result<[MailItem], MailTrouble>) -> Void) {
        soon { [self] in
            switch cloud.look(zone, after: place) {
            case .failure(let t): done(.failure(t))
            case .success(var (items, at)):
                place = at
                n += 1
                if cloud.lateBy > 0 {
                    held.append((n + cloud.lateBy, items)); items = []
                    while let h = held.first, h.0 <= n { items += h.1; held.removeFirst() }
                }
                if cloud.backwards { items.reverse() }
                if cloud.twice { items += items }
                done(.success(items))
            }
        }
    }
    func put(_ items: [String: Data], drop: [String], _ done: @escaping (MailTrouble?) -> Void) {
        soon { [self] in done(cloud.put(zone, items, drop)) }
    }
    func clear(_ done: @escaping (MailTrouble?) -> Void) {
        soon { [self] in
            if let t = cloud.trouble { done(t); return }
            cloud.zones[zone] = nil; place = 0; done(nil)
        }
    }
}
