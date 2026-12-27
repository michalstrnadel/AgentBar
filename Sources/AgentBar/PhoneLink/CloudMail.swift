import CloudKit
import Foundation
#if os(macOS)
import Security
#endif

/// The mailbox in the person's own private iCloud database: one zone for each pair, one
/// kind of record with one field of sealed bytes. Nobody else can read that database, we
/// neither, and Apple sees when, how much, and nothing of what.
///
/// `CKContainer` stops the app when it was signed without iCloud, so nothing here is made
/// before `isPresent` has said yes. A copy built from source has none, and says so.
final class CloudMail: MailBox {
    static let container = LinkCloud.container
    private static let kind = LinkCloud.record, field = LinkCloud.field

    static let isPresent: Bool = {
        #if os(macOS)
        // A sandbox under test must never reach the person's own iCloud.
        guard !AgentBarHome.isSandbox, let me = SecTaskCreateFromSelf(nil) else { return false }
        func has(_ key: String, _ value: String) -> Bool {
            (SecTaskCopyValueForEntitlement(me, key as CFString, nil) as? [String])?.contains(value) == true
        }
        return has("com.apple.developer.icloud-services", "CloudKit") && has("com.apple.developer.icloud-container-identifiers", container)
        #else
        // iOS does not say what an app was signed with; the build that asks for iCloud sets this.
        return Bundle.main.object(forInfoDictionaryKey: "AgentBarMailbox") as? String == "YES"
        #endif
    }()

    /// Which zone a push from iCloud is about.
    static func zone(in info: [AnyHashable: Any]) -> String? {
        (CKNotification(fromRemoteNotificationDictionary: info) as? CKRecordZoneNotification)?.recordZoneID?.zoneName
    }

    private let wakes: Bool
    private let cloud: CKContainer, zone: CKRecordZone.ID
    private var place: CKServerChangeToken?
    private var db: CKDatabase { cloud.privateCloudDatabase }

    /// `wakes`: this device is told when something comes. Not for a zone it only writes to.
    init?(zone: String, wakes: Bool = true) {
        guard Self.isPresent else { return nil }
        self.wakes = wakes
        cloud = CKContainer(identifier: Self.container)
        self.zone = CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)
    }

    private func run(_ o: CKDatabaseOperation) {
        let c = CKOperation.Configuration()
        c.qualityOfService = .userInitiated
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        o.configuration = c
        db.add(o)
    }

    /// Two people of one family can share a Mac's user, never an iCloud account.
    private func signedIn(_ done: @escaping (MailTrouble?) -> Void) {
        cloud.accountStatus { s, e in
            DispatchQueue.main.async { done(s == .available ? nil : s == .couldNotDetermine ? e.map(Self.trouble) ?? .offline : .signedOut) }
        }
    }

    func make(_ done: @escaping (MailTrouble?) -> Void) {
        signedIn { [self] t in
            if let t { done(t); return }
            let o = CKModifyRecordZonesOperation(recordZonesToSave: [CKRecordZone(zoneID: zone)])
            o.modifyRecordZonesResultBlock = { [weak self] r in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if case .failure(let e) = r { done(Self.trouble(e)); return }
                    if self.wakes { self.subscribe() }
                    done(nil)
                }
            }
            run(o)
        }
    }

    /// Without it the Mac looks by itself, less often; so a failure here is no failure.
    private func subscribe() {
        let s = CKRecordZoneSubscription(zoneID: zone, subscriptionID: zone.zoneName)
        let i = CKSubscription.NotificationInfo()
        i.shouldSendContentAvailable = true
        s.notificationInfo = i
        run(CKModifySubscriptionsOperation(subscriptionsToSave: [s]))
    }

    func lookAgain() { place = nil }

    func look(_ done: @escaping (Result<[MailItem], MailTrouble>) -> Void) {
        let c = CKFetchRecordZoneChangesOperation.ZoneConfiguration(previousServerChangeToken: place, resultsLimit: nil, desiredKeys: nil)
        let o = CKFetchRecordZoneChangesOperation(recordZoneIDs: [zone], configurationsByRecordZoneID: [zone: c])
        let lock = NSLock()
        var items: [MailItem] = [], token: CKServerChangeToken?, wrong: Error?
        o.recordWasChangedBlock = { id, r in
            guard case .success(let r) = r, let d = r[Self.field] as? Data else { return }
            let age = r.modificationDate.map { Date().timeIntervalSince($0) } ?? 0
            lock.lock(); items.append(MailItem(name: id.recordName, data: d, age: age)); lock.unlock()
        }
        o.recordZoneFetchResultBlock = { _, r in
            lock.lock(); defer { lock.unlock() }
            switch r { case .success(let x): token = x.serverChangeToken; case .failure(let e): wrong = e }
        }
        o.fetchRecordZoneChangesResultBlock = { [weak self] r in
            DispatchQueue.main.async {
                guard let self else { return }
                if let e = wrong ?? { if case .failure(let e) = r { return e }; return nil }() {
                    if (e as? CKError)?.code == .changeTokenExpired, self.place != nil { self.place = nil; self.look(done); return }
                    done(.failure(Self.trouble(e))); return
                }
                self.place = token ?? self.place
                done(.success(items))
            }
        }
        run(o)
    }

    func put(_ items: [String: Data], drop: [String], _ done: @escaping (MailTrouble?) -> Void) {
        let save = items.map { name, d -> CKRecord in
            let r = CKRecord(recordType: Self.kind, recordID: .init(recordName: name, zoneID: zone))
            r[Self.field] = d as CKRecordValue
            return r
        }
        let o = CKModifyRecordsOperation(recordsToSave: save, recordIDsToDelete: Set(drop).subtracting(items.keys).map { .init(recordName: $0, zoneID: zone) })
        // One that is there already is written over: the names are ours alone.
        o.savePolicy = .allKeys
        o.isAtomic = false
        let lock = NSLock()
        var wrong: Error?
        o.perRecordSaveBlock = { _, r in if case .failure(let e) = r { lock.lock(); wrong = e; lock.unlock() } }
        o.modifyRecordsResultBlock = { r in
            DispatchQueue.main.async {
                // One that was already gone and could not be deleted is no trouble.
                if let wrong { done(Self.trouble(wrong)) }
                else if case .failure(let e) = r, (e as? CKError)?.code != .partialFailure { done(Self.trouble(e)) }
                else { done(nil) }
            }
        }
        run(o)
    }

    func clear(_ done: @escaping (MailTrouble?) -> Void) {
        place = nil
        let o = CKModifyRecordZonesOperation(recordZoneIDsToDelete: [zone])
        o.modifyRecordZonesResultBlock = { r in
            DispatchQueue.main.async {
                guard case .failure(let e) = r else { done(nil); return }
                let t = Self.trouble(e)
                done(t == .gone ? nil : t)
            }
        }
        run(o)
    }

    static func trouble(_ e: Error) -> MailTrouble {
        guard let e = e as? CKError else { return .offline }
        switch e.code {
        case .partialFailure:
            let inner = (e.partialErrorsByItemID ?? [:]).values.map(trouble)
            return inner.first { $0 != .offline } ?? .offline
        case .notAuthenticated, .accountTemporarilyUnavailable, .managedAccountRestricted: return .signedOut
        case .quotaExceeded: return .full
        case .zoneNotFound, .userDeletedZone, .unknownItem: return .gone
        case .missingEntitlement, .badContainer, .permissionFailure, .invalidArguments: return .absent
        case .requestRateLimited, .serviceUnavailable, .zoneBusy, .limitExceeded: return .busy(e.retryAfterSeconds ?? 3)
        default: return .offline
        }
    }
}
