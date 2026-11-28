import CloudKit
import Foundation
import os

/// Keeps this phone's copy of every gift exchange in step with iCloud.
///
/// - Groups this person organizes live in their **private** database, one
///   record zone per group, shared with a zone-wide CKShare.
/// - Groups they joined from a link show up in their **shared** database.
///
/// Two CKSyncEngines (one per database) do the push and pull: CloudKit sends
/// a silent push when anything in a zone changes, the engine fetches just the
/// changed records, and local edits are queued and sent in batches. Every
/// record is also kept on the phone (Application Support), so the app opens
/// instantly and works offline.
@MainActor
final class CloudSync: ObservableObject {
    static let containerID = "iCloud.com.our-millionaireideas.secretsanta"
    static let shared = CloudSync()

    enum Rec {
        static let group = "Group", family = "Family", person = "Person", match = "Match", history = "History", message = "Message"
    }
    static let vaultZone = CKRecordZone.ID(zoneName: "vault", ownerName: CKCurrentUserDefaultName)

    @Published private(set) var groups: [GiftGroup] = []
    /// This iCloud user's record name, which marks "this person is me".
    @Published private(set) var userName: String?
    @Published private(set) var accountStatus: CKAccountStatus = .couldNotDetermine
    @Published var lastError: String?

    /// Called with (before, after) when changes arrive from other phones.
    var onRemoteChanges: ((_ old: [GiftGroup], _ new: [GiftGroup]) -> Void)?

    let log = Logger(subsystem: "com.our-millionaireideas.secretsanta", category: "sync")
    private let enabled: Bool
    lazy var container = CKContainer(identifier: Self.containerID)
    private var privateEngine: CKSyncEngine?
    private var sharedEngine: CKSyncEngine?
    private var records: [CKRecord.ID: CKRecord] = [:]
    private var _subscriptionTask: Task<Void, Never>?
    private let folder: URL

    /// Debug builds only: `-screenshotDemo YES` fills the app with sample groups
    /// for App Store screenshots (no iCloud). `-screenshotScreen` picks the screen.
    static var demo: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "screenshotDemo")
        #else
        return false
        #endif
    }
    static var demoScreen: String { UserDefaults.standard.string(forKey: "screenshotScreen") ?? "" }
    /// Demo only: group id -> the person "you" are buying for.
    var demoMatch: [String: String] = [:]

    init(enabled: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil) {
        self.enabled = enabled && !Self.demo
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sync", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        userName = UserDefaults.standard.string(forKey: "userName")
        if Self.demo { loadDemo(); return }
        guard self.enabled else { return }
        loadRecords()
        rebuild()
        startEngines()
        Task { await refreshAccount() }
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in await CloudSync.shared.refreshAccount() }
        }
    }

    // MARK: - Account

    func refreshAccount() async {
        guard enabled else { return }
        do {
            accountStatus = try await container.accountStatus()
            if accountStatus == .available {
                let id = try await container.userRecordID()
                userName = id.recordName
                UserDefaults.standard.set(id.recordName, forKey: "userName")
                await syncNoticeSubscriptions()
            }
        } catch {
            log.error("account: \(error.localizedDescription)")
        }
    }

    // MARK: - Engines

    private func startEngines() {
        privateEngine = CKSyncEngine(.init(database: container.privateCloudDatabase,
                                           stateSerialization: loadState(.private), delegate: self))
        sharedEngine = CKSyncEngine(.init(database: container.sharedCloudDatabase,
                                          stateSerialization: loadState(.shared), delegate: self))
    }

    private func engine(for zoneID: CKRecordZone.ID) -> CKSyncEngine? {
        zoneID.ownerName == CKCurrentUserDefaultName ? privateEngine : sharedEngine
    }

    /// Pull now (pull-to-refresh, app opening, or a push arriving).
    func fetchNow() async {
        do {
            try await privateEngine?.fetchChanges()
            try await sharedEngine?.fetchChanges()
        } catch {
            log.error("fetch: \(error.localizedDescription)")
        }
    }

    func sendNow() async throws {
        try await privateEngine?.sendChanges()
        try await sharedEngine?.sendChanges()
    }

    // MARK: - Local edits

    func record(_ id: CKRecord.ID) -> CKRecord? { records[id] }

    func records(in zoneID: CKRecordZone.ID, type: String) -> [CKRecord] {
        records.values.filter { $0.recordID.zoneID == zoneID && $0.recordType == type }
    }

    /// Change a record (creating it if it isn't here yet) and queue it for iCloud.
    func edit(_ id: CKRecord.ID, type: String, _ change: (CKRecord) -> Void) {
        let rec = records[id] ?? CKRecord(recordType: type, recordID: id)
        change(rec)
        records[id] = rec
        engine(for: id.zoneID)?.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        changed()
    }

    func delete(_ id: CKRecord.ID) {
        records[id] = nil
        engine(for: id.zoneID)?.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
        changed()
    }

    func createZone(_ zoneID: CKRecordZone.ID) {
        privateEngine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }

    /// Organizer: delete the whole group. Participant: leave it.
    func removeZone(_ zoneID: CKRecordZone.ID) {
        guard let engine = engine(for: zoneID) else { return }
        let pending = engine.state.pendingRecordZoneChanges.filter {
            switch $0 {
            case .saveRecord(let id), .deleteRecord(let id): return id.zoneID == zoneID
            @unknown default: return false
            }
        }
        engine.state.remove(pendingRecordZoneChanges: pending)
        engine.state.add(pendingDatabaseChanges: [.deleteZone(zoneID)])
        dropZone(zoneID)
        changed()
    }

    private func dropZone(_ zoneID: CKRecordZone.ID) {
        for id in records.keys where id.zoneID == zoneID { records[id] = nil }
    }

    // MARK: - Sharing

    /// The link that goes in the invite text. Makes the zone-wide share the first time.
    func inviteURL(for group: GiftGroup) async throws -> URL {
        if Self.demo { return URL(string: "https://www.icloud.com/share/0demo")! }
        try await privateEngine?.sendChanges()   // the zone has to be in iCloud first
        let db = container.privateCloudDatabase
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: group.zoneID)
        do {
            if let share = try await db.record(for: shareID) as? CKShare, let url = share.url {
                return url
            }
        } catch let e as CKError where e.code == .unknownItem {
            // no share yet
        }
        let share = CKShare(recordZoneID: group.zoneID)
        share[CKShare.SystemFieldKey.title] = group.title
        share.publicPermission = .readWrite   // anyone with the link can join and add their name
        let (saved, _) = try await db.modifyRecords(saving: [share], deleting: [])
        guard let result = saved[shareID], let made = try result.get() as? CKShare, let url = made.url else {
            throw CKError(.internalError)
        }
        return url
    }

    /// Someone tapped an invite link and iOS handed us the share.
    func accept(_ metadata: CKShare.Metadata) async {
        do { try await acceptOrThrow(metadata) } catch {
            lastError = "Couldn't join that group: \(error.localizedDescription)"
        }
    }

    /// Returns false for the organizer's own group (nothing to join).
    @discardableResult
    func acceptOrThrow(_ metadata: CKShare.Metadata) async throws -> Bool {
        guard metadata.participantRole != .owner else { return false }
        try await container.accept(metadata)
        try await sharedEngine?.fetchChanges()
        return true
    }

    // MARK: - Building the groups from records

    private func changed() {
        saveRecords()
        rebuild()
    }

    private func rebuild() {
        var zones: [CKRecordZone.ID: [CKRecord]] = [:]
        for r in records.values where r.recordID.zoneID != Self.vaultZone {
            zones[r.recordID.zoneID, default: []].append(r)
        }
        groups = zones.compactMap { zoneID, recs in
            guard let g = recs.first(where: { $0.recordType == Rec.group }) else { return nil }
            return RecordMapping.group(zoneID: zoneID, groupRecord: g, others: recs)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        _subscriptionTask?.cancel()
        _subscriptionTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await syncNoticeSubscriptions()
        }
    }

    // MARK: - Saving to the phone

    private enum Scope: String { case `private`, shared }

    private func loadState(_ scope: Scope) -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("state-\(scope.rawValue).json")) else {
            return nil
        }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func saveState(_ s: CKSyncEngine.State.Serialization, scope: Scope) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? data.write(to: folder.appendingPathComponent("state-\(scope.rawValue).json"), options: .atomic)
    }

    private var recordsFile: URL { folder.appendingPathComponent("records.archive") }

    private func loadRecords() {
        guard let data = try? Data(contentsOf: recordsFile),
              let list = try? NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: CKRecord.self, from: data)
        else { return }
        records = Dictionary(list.map { ($0.recordID, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func saveRecords() {
        guard enabled,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: Array(records.values),
                                                           requiringSecureCoding: true)
        else { return }
        try? data.write(to: recordsFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func wipeEverything() {
        records = [:]
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: "userName")
        UserDefaults.standard.removeObject(forKey: "noticeSubscriptions")
        userName = nil
        rebuild()
    }

    // MARK: - Handling engine events (on the main actor)

    fileprivate func handle(_ event: CKSyncEngine.Event, scope: CKDatabase.Scope) {
        let before = groups
        switch event {
        case .stateUpdate(let e):
            saveState(e.stateSerialization, scope: scope == .private ? .private : .shared)

        case .accountChange(let e):
            switch e.changeType {
            case .signIn:
                Task { await refreshAccount() }
            case .signOut, .switchAccounts:
                // A different person (or nobody) is signed in: forget this phone's copy.
                wipeEverything()
                startEngines()
                Task { await refreshAccount() }
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let e):
            for d in e.deletions { dropZone(d.zoneID) }
            changed()

        case .fetchedRecordZoneChanges(let e):
            for m in e.modifications {
                let server = m.record
                guard server.recordType != "cloudkit.share" else { continue }
                if let mine = records[server.recordID], hasPendingSave(server.recordID) {
                    copyFields(from: mine, to: server)   // keep this phone's unsent edit
                }
                records[server.recordID] = server
            }
            for d in e.deletions { records[d.recordID] = nil }
            changed()
            if !e.modifications.isEmpty || !e.deletions.isEmpty {
                onRemoteChanges?(before, groups)
            }

        case .sentRecordZoneChanges(let e):
            for r in e.savedRecords { records[r.recordID] = r }
            var retry: [CKSyncEngine.PendingRecordZoneChange] = []
            var newZones: [CKRecordZone] = []
            for f in e.failedRecordSaves {
                let id = f.record.recordID
                switch f.error.code {
                case .serverRecordChanged:
                    // Someone else saved first: put this phone's values on top of theirs and retry.
                    if let server = f.error.serverRecord {
                        copyFields(from: f.record, to: server)
                        records[id] = server
                        retry.append(.saveRecord(id))
                    }
                case .zoneNotFound:
                    if id.zoneID.ownerName == CKCurrentUserDefaultName {
                        newZones.append(CKRecordZone(zoneID: id.zoneID))
                        retry.append(.saveRecord(id))
                    } else {
                        dropZone(id.zoneID)   // the organizer deleted the group
                    }
                case .unknownItem:
                    records[id] = nil         // deleted by someone else
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                     .notAuthenticated, .operationCancelled, .requestRateLimited:
                    break                     // the engine tries again by itself
                default:
                    log.error("save \(id.recordName): \(f.error.localizedDescription)")
                    lastError = "Couldn't save to iCloud: \(f.error.localizedDescription)"
                }
            }
            let engine = scope == .private ? privateEngine : sharedEngine
            if !newZones.isEmpty { engine?.state.add(pendingDatabaseChanges: newZones.map { .saveZone($0) }) }
            if !retry.isEmpty { engine?.state.add(pendingRecordZoneChanges: retry) }
            changed()

        case .sentDatabaseChanges(let e):
            for f in e.failedZoneSaves {
                log.error("zone save: \(f.error.localizedDescription)")
            }

        case .willFetchChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges,
             .didFetchChanges, .willSendChanges, .didSendChanges:
            break
        @unknown default:
            break
        }
    }

    private func hasPendingSave(_ id: CKRecord.ID) -> Bool {
        engine(for: id.zoneID)?.state.pendingRecordZoneChanges.contains(.saveRecord(id)) ?? false
    }

    private func copyFields(from src: CKRecord, to dst: CKRecord) {
        for key in src.allKeys() { dst[key] = src[key] }
    }

    fileprivate func recordsToSend(_ ids: [CKRecord.ID]) -> [CKRecord.ID: CKRecord] {
        var out: [CKRecord.ID: CKRecord] = [:]
        for id in ids { if let r = records[id] { out[id] = r } }
        return out
    }
}

extension CloudSync: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        let scope = syncEngine.database.databaseScope
        await MainActor.run { self.handle(event, scope: scope) }
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                               syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        let ids: [CKRecord.ID] = pending.compactMap {
            if case .saveRecord(let id) = $0 { return id }
            return nil
        }
        let recs = await MainActor.run { self.recordsToSend(ids) }
        // A record that's gone from the phone is dropped from the queue (provider returns nil).
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recs[$0] }
    }
}

// MARK: - Screenshot demo (debug builds)

extension CloudSync {
    fileprivate func loadDemo() {
        accountStatus = .available
        userName = "_demo_me"
        let mine = CKRecordZone.ID(zoneName: "group-demo-1", ownerName: CKCurrentUserDefaultName)
        var g = GiftGroup(zoneID: mine)
        g.title = "Family Secret Santa"
        g.exchangeDate = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24))
        g.budget = "$50"
        g.listOpen = false
        g.drawn = true
        g.joinCode = "48217390"
        g.families = [Family(id: "f1", name: "The Riveras"), Family(id: "f2", name: "The Parks")]
        func person(_ id: String, _ name: String, _ fam: String, _ wishes: [WishItem] = [], me: Bool = false) -> Person {
            var p = Person(id: id, name: name, familyID: fam, wishes: wishes)
            p.claimedBy = me ? "_demo_me" : "_demo_" + id
            p.publicKey = Data([1])
            return p
        }
        g.people = [
            person("p1", "Alex", "f1", [
                WishItem(text: "Trail running headlamp", link: "rei.com"),
                WishItem(text: "Pour-over coffee kettle", link: "amazon.com"),
                WishItem(text: "Anything from my favorite bookstore"),
                WishItem(text: "Wool beanie, dark green"),
            ], me: true),
            person("p2", "Jordan and Sam", "f1"),
            person("p3", "Grandma Rose", "f2", [
                WishItem(text: "Cozy reading socks", link: "etsy.com"),
                WishItem(text: "Lavender hand cream"),
                WishItem(text: "Large-print crossword book", link: "amazon.com"),
            ]),
            person("p4", "Uncle Mike", "f2"),
            person("p5", "Priya", "f1"),
            person("p6", "Leo", "f2"),
        ]
        g.messages = [GroupMessage(id: "m1", text: "Gifts at Grandma's at 6 PM on the 24th. Bring a dessert!",
                                   to: [], sentAt: Date().addingTimeInterval(-3600 * 5))]
        demoMatch[g.id] = "p3"

        let other = CKRecordZone.ID(zoneName: "group-demo-2", ownerName: "_demo_owner")
        var o = GiftGroup(zoneID: other)
        o.title = "Office Gift Swap"
        o.budget = "$25"
        o.people = [person("q1", "Alex", "x", me: true), person("q2", "Dana", "x"), person("q3", "Chris", "x"),
                    person("q4", "Mei", "x")]
        o.families = []

        var b = GiftGroup(zoneID: CKRecordZone.ID(zoneName: "group-demo-3", ownerName: "_demo_owner2"))
        b.title = "Book Club Exchange"
        b.budget = "$20"
        b.people = [person("r1", "Alex", "x", me: true), person("r2", "Tessa", "x"), person("r3", "Omar", "x")]
        b.listOpen = false
        groups = [g, o, b]
    }
}
