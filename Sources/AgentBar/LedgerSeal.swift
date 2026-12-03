import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The seal on `decisions.jsonl`: a hash chain through every row, and on the rows
/// AgentBar writes, an HMAC under a key only AgentBar holds.
///
/// The ledger is the record of every permission an agent was given. A record like
/// that is only worth showing somebody if it can also say nobody has quietly edited
/// it since, and a plain JSON Lines file says nothing of the kind: any process
/// running as you can rewrite a line, drop one, or cut the file short. So each row
/// now carries two things (`docs/protocol.md`, "The chain"):
///
/// - `prev`, the SHA-256 of the line before it, exactly as it sits in the file. A
///   row edited, removed, inserted or moved breaks the link of the row after it.
/// - `mac`, an HMAC-SHA256 over the row's own bytes, `prev` included, under a
///   32-byte key AgentBar made once and keeps in its own Keychain item. Without the
///   key a link can be forged — rewrite a row, rehash everything after it — and a
///   seal cannot.
///
/// The last row AgentBar sealed is also kept in the Keychain (`Head`), so cutting
/// the tail off, or replacing the file with an older copy, is caught as well as an
/// edit is.
///
/// **This file never decides whether a row is written.** It turns rows into bytes
/// and nothing more. It never waits on the Keychain: the key is loaded once, off the
/// approval path, and until it is there — or when the Keychain says no — rows go in
/// chained but unsealed, which `LedgerVerify` reports as exactly that. The head is
/// saved on a queue of its own after the row is already on disk. A seal that cannot
/// be made costs the seal, never the row and never the answer it records (CLAUDE.md
/// rule 3, `docs/contract.md`).
///
/// Reading the chain back is `LedgerVerify`'s job.
final class LedgerSeal {
    /// The last line AgentBar sealed: its hash, where it was, and when.
    struct Head: Codable, Equatable {
        var hash: String
        var line: Int
        var ts: TimeInterval
    }

    /// The real Keychain only inside the real app. A test process, `swift run` and
    /// any other host of this code get no key at all, so nothing but AgentBar.app
    /// can ever touch its item — and a test that wants a seal hands in its own store.
    static let shared = LedgerSeal(store: runningAsTheApp
        ? KeychainLedgerKeyStore()
        : UnavailableLedgerKeyStore(reason: "only AgentBar.app holds the key"))

    static var runningAsTheApp: Bool {
        Bundle.main.bundleIdentifier == "com.michalstrnadel.agentbar"
    }

    let store: LedgerKeyStore

    private enum KeyState {
        case unknown
        case loading
        case ready(Data)
        case unavailable(String, at: Date)
    }

    private let lock = NSLock()
    private var state: KeyState = .unknown
    /// Set when the key was made in this run while the file already holds seals made
    /// under another: the next append starts a new segment (`reason: "rekey"`).
    private var rekeyPending = false
    private var headError: String?
    private var tails: [String: (ino: UInt64, size: Int, tail: Tail)] = [:]
    private let keyQueue = DispatchQueue(label: "agentbar.ledger-seal.key", qos: .utility)
    private let headQueue = DispatchQueue(label: "agentbar.ledger-seal.head", qos: .utility)

    /// How long a refusal from the Keychain stands before it is asked again. A
    /// keychain locked at login is open a minute later.
    static let retryAfter: TimeInterval = 300

    init(store: LedgerKeyStore) { self.store = store }

    // MARK: - The key

    /// Loads the key, making it the first time, waiting for it. Never from the
    /// approval path: at launch, and from verification. Every load goes through one
    /// queue, so two can never both find no key and both make one.
    func warm() { keyQueue.sync { load() } }

    private func load() {
        lock.lock()
        if case .ready = state { lock.unlock(); return }
        state = .loading
        lock.unlock()
        let loaded = store.loadKey()
        lock.lock()
        defer { lock.unlock() }
        switch loaded {
        case .existing(let k):
            state = .ready(k)
        case .created(let k):
            state = .ready(k)
            rekeyPending = true
        case .unavailable(let why):
            state = .unavailable(why, at: Date())
        }
    }

    func warmInBackground() { keyQueue.async { [weak self] in self?.load() } }

    /// The key if it is already in memory. Never waits: a row written before the
    /// key is loaded, or while the Keychain refuses, goes in unsealed, and the
    /// loading is started (or retried) for the next one.
    var key: Data? {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .ready(let k):
            return k
        case .loading:
            return nil
        case .unknown:
            state = .loading
            keyQueue.async { [weak self] in self?.load() }
            return nil
        case .unavailable(_, let at):
            if Date().timeIntervalSince(at) > Self.retryAfter {
                state = .loading
                keyQueue.async { [weak self] in self?.load() }
            }
            return nil
        }
    }

    /// The key, waiting for it if need be — for verification only, which runs off
    /// the main thread and answers nothing.
    func keyForVerifying() -> Data? {
        if let k = key { return k }
        warm()
        lock.lock()
        defer { lock.unlock() }
        if case .ready(let k) = state { return k }
        return nil
    }

    /// Why rows are going in unsealed, when they are. Nil while all is well.
    var trouble: String? {
        lock.lock()
        defer { lock.unlock() }
        if case .unavailable(let why, _) = state { return "No key: \(why)." }
        if let h = headError { return "The chain head could not be saved: \(h)." }
        return nil
    }

    // MARK: - The head

    func head(for url: URL) -> Head? { store.head(for: Self.account(for: url)) }

    /// One Keychain record per ledger file, so a sandbox copy (`AGENTBAR_HOME`) and
    /// the real one never compare their files against each other's head.
    static func account(for url: URL) -> String {
        "head-" + hash(Data(url.standardizedFileURL.path.utf8)).prefix(16)
    }

    /// Saved after the row is on disk, on a queue of its own: the Keychain is never
    /// between a decision and its answer. The latest wins; a crash in between costs
    /// at most the tail since the last save, which then reads as unsealed, not lost.
    private func saveHead(_ head: Head, for url: URL) {
        let account = Self.account(for: url)
        headQueue.async { [weak self] in
            guard let self else { return }
            let ok = self.store.setHead(head, for: account)
            self.lock.lock()
            self.headError = ok ? nil : "the Keychain refused the write"
            self.lock.unlock()
        }
    }

    /// For tests: waits until every head save so far has landed.
    func flush() { headQueue.sync {}; keyQueue.sync {} }

    // MARK: - The format

    static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func mac(_ body: Data, key: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: key)))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// `,"mac":"` + 64 hex + `"}`.
    static let macSuffixLength = 74

    /// The row with its seal: the body's closing brace becomes `,"mac":"…"}`. The
    /// seal goes last and is taken off the same way, so checking it needs no
    /// canonical JSON — the bytes on disk are the bytes that were sealed, in any
    /// language that writes them.
    static func sealed(_ body: Data, key: Data?) -> Data {
        guard let key, body.last == UInt8(ascii: "}") else { return body }
        var out = Data(body.dropLast())
        out.append(contentsOf: Array(",\"mac\":\"\(mac(body, key: key))\"}".utf8))
        return out
    }

    /// The bytes that were sealed and the seal, when the line ends in one.
    static func unsealed(_ line: Data) -> (body: Data, mac: String)? {
        guard line.count > macSuffixLength + 1 else { return nil }
        let tail = line.suffix(macSuffixLength)
        guard tail.starts(with: Array(",\"mac\":\"".utf8)), tail.last == UInt8(ascii: "}") else { return nil }
        let hex = tail.dropFirst(8).dropLast(2)
        guard hex.count == 64, hex.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        var body = Data(line.dropLast(macSuffixLength))
        body.append(UInt8(ascii: "}"))
        return (body, String(decoding: hex, as: UTF8.self))
    }

    static func serialize(_ o: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    }

    /// The non-empty lines of `data`, numbered as an editor numbers them, with
    /// where each one starts. A line is its bytes up to the newline, never
    /// re-encoded: a hash is only worth something over the exact bytes.
    static func lines(of data: Data) -> [(number: Int, offset: Int, bytes: Data)] {
        var out: [(Int, Int, Data)] = []
        var number = 0
        var start = data.startIndex
        while start <= data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            number += 1
            if end > start { out.append((number, start - data.startIndex, Data(data[start..<end]))) }
            if end == data.endIndex { break }
            start = end + 1
        }
        return out
    }

    /// Whether this line is the chain's own bookkeeping rather than a decision.
    static func isCheckpoint(_ line: Data) -> Bool {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
        return o["kind"] as? String == "checkpoint"
    }

    // MARK: - Appending

    /// What a scan of the file found: enough to link the next row to it.
    struct Tail: Equatable {
        var size = 0
        var lines = 0
        var last: Data?
        /// Some line already carries a link: the chain has begun.
        var chained = false
        /// Some line already carries a seal.
        var sealedAny = false
        var endsWithNewline = true
    }

    static func tail(of data: Data) -> Tail {
        var t = Tail()
        t.size = data.count
        let all = lines(of: data)
        t.lines = all.count
        t.last = all.last?.bytes
        t.chained = data.range(of: Data("\"prev\":\"".utf8)) != nil
        t.sealedAny = data.range(of: Data(",\"mac\":\"".utf8)) != nil
        t.endsWithNewline = data.isEmpty || data.last == 0x0A
        return t
    }

    /// Bytes ready to append, and what they leave behind.
    struct Prepared {
        var data = Data()
        var lines = 0
        var last: Data?
        var lastSealed = false
        var chained = false
        var sealedAny = false
    }

    /// The rows as linked (and, with the key, sealed) lines that follow on from
    /// what `url` holds now. Called under the journal lock. Never fails: a file it
    /// cannot read is treated as empty, so the row still goes in, starting a chain
    /// the verifier will report as cut off.
    func chain(_ rows: [[String: Any]], onto url: URL, now: TimeInterval) -> Prepared {
        let key = self.key
        let (tail, whole) = currentTail(of: url)
        var p = Prepared()
        p.lines = tail.lines
        p.last = tail.last
        p.chained = tail.chained
        p.sealedAny = tail.sealedAny
        if !tail.endsWithNewline { p.data.append(0x0A) }

        func emit(_ object: [String: Any], seal: Bool) {
            var o = object
            o["prev"] = p.last.map(Self.hash) ?? ""
            guard let body = Self.serialize(o) else { return }
            let sealIt = seal && key != nil
            let line = sealIt ? Self.sealed(body, key: key) : body
            p.data.append(line)
            p.data.append(0x0A)
            p.last = line
            p.lines += 1
            p.lastSealed = sealIt
            p.chained = true
            p.sealedAny = p.sealedAny || sealIt
        }
        /// Everything already in the file, as it will be once the newline is in.
        func before() -> String {
            var bytes = whole ?? Data()
            if !tail.endsWithNewline { bytes.append(0x0A) }
            return Self.hash(bytes)
        }

        lock.lock()
        let rekey = rekeyPending && key != nil && tail.sealedAny
        if rekeyPending, key != nil { rekeyPending = false }
        lock.unlock()

        if !tail.chained, tail.lines > 0 {
            // Rows from before 1.67: frozen as they are by the line that starts the chain.
            emit(Self.checkpoint("start", now: now, before: before()), seal: true)
        } else if rekey {
            // A key made in this run, over seals made with another: say so, sealed
            // with the new one, so what came before is reported as unverifiable
            // rather than as edited.
            emit(Self.checkpoint("rekey", now: now, before: before()), seal: true)
        }
        for r in rows { emit(r, seal: true) }
        return p
    }

    static func checkpoint(_ reason: String, now: TimeInterval, before: String,
                           extra: [String: Any] = [:]) -> [String: Any] {
        var o: [String: Any] = ["v": 1, "kind": "checkpoint", "reason": reason,
                                "ts": Int(now), "before": before, "by": "app"]
        for (k, v) in extra { o[k] = v }
        return o
    }

    /// The file's tail, from memory when nothing else has written since our last
    /// append (same inode, same size), else from a fresh read. The whole file is
    /// handed back only when it was read.
    private func currentTail(of url: URL) -> (Tail, Data?) {
        let id = Self.identity(of: url)
        lock.lock()
        let cached = tails[url.path]
        lock.unlock()
        if let id, let c = cached, c.ino == id.ino, c.size == id.size,
           c.tail.chained || c.tail.lines == 0 {
            // A file that has not begun its chain is read whole: it needs the bytes
            // for the line that begins it.
            if !(c.tail.sealedAny && rekeyWanted) { return (c.tail, nil) }
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return (Tail(), nil) }
        return (Self.tail(of: data), data)
    }

    private var rekeyWanted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rekeyPending
    }

    private static func identity(of url: URL) -> (ino: UInt64, size: Int)? {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        return (UInt64(s.st_ino), Int(s.st_size))
    }

    /// After the bytes reached the file: remember where the chain ends, and save the
    /// head when the last line is one of ours.
    func didWrite(_ p: Prepared, to url: URL, now: TimeInterval) {
        guard let id = Self.identity(of: url) else { return }
        var t = Tail()
        t.size = id.size
        t.lines = p.lines
        t.last = p.last
        t.chained = p.chained
        t.sealedAny = p.sealedAny
        t.endsWithNewline = true
        lock.lock()
        tails[url.path] = (id.ino, id.size, t)
        lock.unlock()
        if p.lastSealed, let last = p.last {
            saveHead(Head(hash: Self.hash(last), line: p.lines, ts: now), for: url)
        }
    }

    /// Forget what is cached about `url`: it was replaced by something else.
    func forgetTail(of url: URL) {
        lock.lock()
        tails[url.path] = nil
        lock.unlock()
    }

    // MARK: - Pruning

    /// The pruned file: the lines this version cannot read, word for word, then a
    /// checkpoint saying what was dropped and how the record stood before the drop,
    /// then the rows that stay, linked again from the checkpoint.
    ///
    /// A row is sealed again only when AgentBar can vouch for it: its own seal was
    /// checked and matched, or the chain was intact up to a seal after it that was.
    /// A row still waiting for a seal — the CLI's last few, say — or one sealed under
    /// a key this Mac no longer has stays unsealed. A record that was already broken
    /// stays broken: the checkpoint says so, sealed, and every later verification
    /// repeats it. A prune does not launder an edit.
    ///
    /// `head` is read by the caller before it takes the journal lock: no Keychain
    /// call is made while an append might be waiting on that lock.
    func pruned(old: Data, unread: [Data], kept: [(row: [String: Any], line: Int)],
                dropped: Int, head: Head?, url: URL, now: TimeInterval) -> Prepared {
        let key = self.key
        let prior = LedgerVerify.verify(old, key: key, head: head)
        let oldLines = Self.lines(of: old)
        var p = Prepared()
        for u in unread {
            p.data.append(u)
            p.data.append(0x0A)
            p.last = u
            p.lines += 1
        }
        func emit(_ object: [String: Any], seal: Bool) {
            var o = object
            o["prev"] = p.last.map(Self.hash) ?? ""
            guard let body = Self.serialize(o) else { return }
            let sealIt = seal && key != nil
            let line = sealIt ? Self.sealed(body, key: key) : body
            p.data.append(line)
            p.data.append(0x0A)
            p.last = line
            p.lines += 1
            p.lastSealed = sealIt
            p.chained = true
            p.sealedAny = p.sealedAny || sealIt
        }
        let priorState: String
        switch prior.status {
        case .broken: priorState = "broken"
        case .partial: priorState = key == nil ? "unchecked" : "partial"
        case .intact, .empty: priorState = key == nil ? "unchecked" : "intact"
        }
        var extra: [String: Any] = ["dropped": dropped, "prior": priorState,
                                    "replaced": oldLines.last.map { Self.hash($0.bytes) } ?? ""]
        if prior.status == .broken || prior.status == .partial { extra["priorNote"] = prior.summary }
        emit(Self.checkpoint("prune", now: now, before: Self.hash(p.data), extra: extra), seal: true)
        for k in kept {
            let vouched = prior.checkedLines.contains(k.line)
                || (prior.status != .broken && k.line < prior.lastCheckedLine)
            emit(k.row, seal: vouched)
        }
        lock.lock()
        rekeyPending = false
        lock.unlock()
        return p
    }

    // MARK: - Checking

    /// The whole file checked, with the key and the head when they can be had.
    func verify(url: URL) -> LedgerVerify.Report {
        let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        return LedgerVerify.verify(data, key: keyForVerifying(), head: head(for: url))
    }

    /// Verifies and leaves the verdict next to the ledger (`decisions.verified.json`)
    /// for `agentbar ledger verify`, which cannot read the key: the CLI checks the
    /// links itself and takes the seals' verdict from here, saying that it did.
    /// The app's own launch and six-hourly pass call this; nothing on screen does.
    @discardableResult
    func verifyAndRecord(url: URL, now: TimeInterval = Date().timeIntervalSince1970) -> LedgerVerify.Report {
        let r = verify(url: url)
        var o: [String: Any] = ["v": 1, "ts": Int(now), "status": r.status.rawValue,
                                "line": r.headLine, "hash": r.head, "summary": r.summary,
                                "sealsChecked": r.sealsChecked, "by": "AgentBar \(Diagnostics.appVersion)"]
        if let b = r.firstBreak { o["brokenAt"] = b.line; o["why"] = b.why }
        let out = Self.verifiedURL(for: url)
        if let data = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted]) {
            let tmp = out.appendingPathExtension("\(getpid()).tmp")
            if (try? data.write(to: tmp)) != nil {
                if rename(tmp.path, out.path) != 0 { try? FileManager.default.removeItem(at: tmp) }
            }
        }
        return r
    }

    static func verifiedURL(for ledger: URL) -> URL {
        ledger.deletingLastPathComponent().appendingPathComponent("decisions.verified.json")
    }
}

// MARK: - Where the key lives

enum LedgerKeyLoad: Equatable {
    case existing(Data)
    /// There was none, and this one was just made.
    case created(Data)
    case unavailable(String)
}

/// Where the seal's key and the chain's head are kept. The real one is the Keychain;
/// tests hand in their own, so no test ever reaches the person's Keychain.
protocol LedgerKeyStore: AnyObject {
    /// The key, made the first time. Must never show anything on screen.
    func loadKey() -> LedgerKeyLoad
    func head(for account: String) -> LedgerSeal.Head?
    func setHead(_ head: LedgerSeal.Head, for account: String) -> Bool
}

/// AgentBar's own generic-password item, a service name of its own
/// (`AgentBar-ledger-seal`) and read by exact account (`key`, `head-…`), the way
/// `ClaudeQuota.ownService` is: never a search of somebody else's record by field
/// name. Every call is made with interaction forbidden. A Keychain that would have
/// to ask — locked, or an item whose access list no longer names this build — is
/// an unavailable key, not a dialog.
final class KeychainLedgerKeyStore: LedgerKeyStore {
    static let service = "AgentBar-ledger-seal"

    /// Set after the Keychain once refused a new item. Writing is where macOS can
    /// still put up a dialog of its own ("A keychain cannot be found to store …")
    /// whatever the flags say, so a refusal is final for this run: no retry every
    /// five minutes, no second dialog. Reads go on as before.
    private let lock = NSLock()
    private var addRefused = false

    /// The keychain a new item goes into, named rather than left to the default:
    /// the user's own default, or nil when there is none — and then nothing is
    /// added, because adding with no default keychain is what asks.
    private func destination() -> SecKeychain? {
        var keychain: SecKeychain?
        guard SecKeychainCopyDomainDefault(.user, &keychain) == errSecSuccess, let keychain else { return nil }
        return keychain
    }

    /// SecItemAdd, once a refusal has not already happened, into `destination()`.
    private func add(_ item: [String: Any]) -> OSStatus {
        lock.lock(); defer { lock.unlock() }
        if addRefused { return errSecNotAvailable }
        guard let keychain = destination() else { addRefused = true; return errSecNoDefaultKeychain }
        var item = item
        item[kSecUseKeychain as String] = keychain
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess && status != errSecDuplicateItem { addRefused = true }
        return status
    }

    private func query(_ account: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Self.service,
                kSecAttrAccount as String: account,
                kSecUseAuthenticationContext as String: context,
                // The context covers the data-protection keychain; the login keychain's
                // "allow access" dialog only honours this older flag. This read runs at
                // launch, unasked, so a dialog here would be a window nobody opened.
                kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    }

    private func read(_ account: String) -> (Data?, OSStatus) {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return (out as? Data, status)
    }

    func loadKey() -> LedgerKeyLoad {
        let (data, status) = read("key")
        if status == errSecSuccess, let data, data.count == 32 { return .existing(data) }
        // Only a key that is not there is made. One that is there but cannot be read
        // is left alone: replacing it would make every seal it made unverifiable.
        guard status == errSecItemNotFound else {
            return .unavailable("the Keychain answered \(status) for AgentBar's own item")
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return .unavailable("no random bytes to make a key from")
        }
        // Heads recorded under the key that is gone describe seals nobody can check
        // any more; kept, they would make the old seals read as edits instead of as
        // made under another key. Only this service's own items, by its own name.
        let context = LAContext()
        context.interactionNotAllowed = true
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: Self.service,
                       kSecUseAuthenticationContext as String: context,
                       kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail] as CFDictionary)
        var add = query("key")
        add[kSecValueData as String] = Data(bytes)
        add[kSecAttrLabel as String] = "AgentBar decision ledger seal"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = self.add(add)
        guard added == errSecSuccess else { return .unavailable("the Keychain refused a new item (\(added))") }
        return .created(Data(bytes))
    }

    func head(for account: String) -> LedgerSeal.Head? {
        let (data, status) = read(account)
        guard status == errSecSuccess, let data else { return nil }
        return try? JSONDecoder().decode(LedgerSeal.Head.self, from: data)
    }

    func setHead(_ head: LedgerSeal.Head, for account: String) -> Bool {
        guard let data = try? JSONEncoder().encode(head) else { return false }
        let update = SecItemUpdate(query(account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "AgentBar decision ledger head"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return self.add(add) == errSecSuccess
    }
}

/// No key, ever: every row goes in chained and unsealed.
final class UnavailableLedgerKeyStore: LedgerKeyStore {
    let reason: String
    init(reason: String) { self.reason = reason }
    func loadKey() -> LedgerKeyLoad { .unavailable(reason) }
    func head(for account: String) -> LedgerSeal.Head? { nil }
    func setHead(_ head: LedgerSeal.Head, for account: String) -> Bool { false }
}

/// A key and heads in memory. For tests, and for nothing else.
final class MemoryLedgerKeyStore: LedgerKeyStore {
    private let lock = NSLock()
    private var key: Data?
    private var heads: [String: LedgerSeal.Head] = [:]

    init(key: Data? = nil) { self.key = key }

    func loadKey() -> LedgerKeyLoad {
        lock.lock()
        defer { lock.unlock() }
        if let key { return .existing(key) }
        let made = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        key = made
        heads = [:]       // as the Keychain store does on a new key
        return .created(made)
    }

    /// The key gone, the way deleting the Keychain item would leave it.
    func deleteKey() {
        lock.lock()
        key = nil
        lock.unlock()
    }

    func head(for account: String) -> LedgerSeal.Head? {
        lock.lock()
        defer { lock.unlock() }
        return heads[account]
    }

    func setHead(_ head: LedgerSeal.Head, for account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        heads[account] = head
        return true
    }
}
