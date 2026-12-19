//
//  SyncManager.swift
//  Gifted
//
//  Keeps the local SwiftData store in sync with the user's private iCloud database
//  using CKSyncEngine. The engine decides when to fetch and send; this class tells it
//  what changed locally, builds records on request and applies what comes back.
//
//  Applying records, zones and the conflict policy live in OwnRecordStore.
//

import CloudKit
import Foundation
import Observation
import os
import SwiftData

/// What the rest of the app uses to report local changes that need uploading.
protocol SyncChangeRecorder: AnyObject {
    func recordSaves(_ ids: [String])
    /// Deleted objects can't be looked up any more, so the caller gives their record IDs.
    func recordDeletes(_ recordIDs: [CKRecord.ID])
}

@Observable
final class SyncManager: SyncChangeRecorder {
    enum AccountState: Equatable {
        case unknown, available, noAccount, restricted, temporarilyUnavailable
    }

    private(set) var account: AccountState = .unknown
    private(set) var isSyncing = false
    private(set) var lastSyncedAt: Date? {
        didSet { UserDefaults.standard.set(lastSyncedAt, forKey: "lastSyncedAt") }
    }
    private(set) var lastError: String?
    /// Called with circle members' changes (in circles this user organises) worth notifying about.
    @ObservationIgnored var onEvents: (([GiftEvent]) -> Void)?
    /// Lets circle events skip the user's own claims made on their other devices.
    @ObservationIgnored var identity: CloudIdentity?

    @ObservationIgnored private let modelContext: ModelContext
    @ObservationIgnored private let stateURL: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private lazy var container = CKContainer(identifier: AppConfig.cloudKitContainerID)
    @ObservationIgnored private let logger = Logger(subsystem: "com.edwintang.gifted", category: "Sync")

    /// Counts local edits per record so an edit made while an earlier version of the
    /// same record is mid-upload isn't marked as synced when that upload succeeds.
    @ObservationIgnored private var localEditCount: [String: Int] = [:]
    @ObservationIgnored private var sentEditCount: [String: Int] = [:]

    private static let batchSize = 100
    private static let initialFetchDoneKey = "syncInitialFetchDone"
    private static let failedDeletesKey = "syncFailedDeletes"

    init(
        modelContext: ModelContext,
        stateURL: URL = .applicationSupportDirectory.appending(path: "SyncEngineState.json"),
        defaults: UserDefaults = .standard
    ) {
        self.modelContext = modelContext
        self.stateURL = stateURL
        self.defaults = defaults
        self.lastSyncedAt = defaults.object(forKey: "lastSyncedAt") as? Date
    }

    /// Nothing is sent until a fresh engine has fetched what's already in iCloud, so a new
    /// device doesn't upload its empty default list over (or beside) the user's real one.
    private var hasFetchedOnce: Bool {
        get { defaults.bool(forKey: Self.initialFetchDoneKey) }
        set { defaults.set(newValue, forKey: Self.initialFetchDoneKey) }
    }

    // MARK: - Lifecycle

    func start() {
        guard engine == nil else { return }
        startEngine()
        Task {
            await refreshAccountStatus()
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged) {
                await refreshAccountStatus()
            }
        }
    }

    private func startEngine() {
        let savedState = loadState()
        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: self
        )
        if savedState == nil { hasFetchedOnce = false }
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        if savedState == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudSchema.zoneID))])
        }
        enqueue(store.unsyncedRecordIDs())
    }

    /// Fetches then sends immediately rather than waiting for the engine's own schedule.
    /// Also retries anything that failed earlier (e.g. while iCloud storage was full).
    func syncNow() async {
        guard let engine else { return }
        retryFailedChanges()
        do {
            try await engine.fetchChanges()
            try await engine.sendChanges()
        } catch {
            logger.error("Manual sync failed: \(error)")
            lastError = Self.message(for: error)
        }
    }

    func refreshAccountStatus() async {
        do {
            account = switch try await container.accountStatus() {
            case .available: .available
            case .noAccount: .noAccount
            case .restricted: .restricted
            case .temporarilyUnavailable: .temporarilyUnavailable
            case .couldNotDetermine: .unknown
            @unknown default: .unknown
            }
        } catch {
            account = .unknown
        }
    }

    // MARK: - Sharing with friends

    /// The container the system sharing UI needs to manage this user's share.
    var cloudContainer: CKContainer { container }

    private var zoneWideShareID: CKRecord.ID {
        CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: CloudSchema.zoneID)
    }

    /// The share that gives friends read-only access to all of this user's wishlists,
    /// or nil if they haven't shared yet.
    func fetchShare() async throws -> CKShare? {
        do {
            return try await container.privateCloudDatabase.record(for: zoneWideShareID) as? CKShare
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    /// Creates the share if needed and updates the name friends will see.
    func prepareShare(ownerName: String) async throws -> CKShare {
        let database = container.privateCloudDatabase
        // The zone must exist on the server before it can be shared, and everything
        // made offline should be uploaded so friends see the whole list.
        let zoneResults = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: CloudSchema.zoneID)],
                                                               deleting: [])
        try CloudConfirm.zonesSaved(zoneResults.saveResults, [CloudSchema.zoneID])
        try? await engine?.sendChanges()

        let share = try await fetchShare() ?? CKShare(recordZoneID: CloudSchema.zoneID)
        share[CKShare.SystemFieldKey.title] = ShareTitle.make(ownerName: ownerName)
        // Invite-only, including shares made when "anyone with the link" was offered.
        share.publicPermission = .none
        let results = try await database.modifyRecords(saving: [share], deleting: [], savePolicy: .changedKeys)
        guard let saved = try results.saveResults[share.recordID]?.get() as? CKShare else {
            throw CKError(.internalError)
        }
        return saved
    }

    // MARK: - Deleting everything

    enum DeleteError: LocalizedError {
        case iCloudUnavailable

        var errorDescription: String? {
            "Couldn't reach iCloud, so nothing was deleted. Check you're online and signed in, then try again."
        }
    }

    /// Deletes this user's wishlists and the gift circles they organise, from iCloud and
    /// this device. Deleting the wishlist zone also ends sharing with friends, and an
    /// organiser's circle is deleted for every member. Throws, changing nothing, if
    /// iCloud has data that can't be reached right now.
    func deleteAllData() async throws {
        await refreshAccountStatus()
        switch account {
        case .available:
            let database = container.privateCloudDatabase
            do {
                let zoneIDs = try await database.allRecordZones().map(\.zoneID)
                    .filter { $0 != CKRecordZone.default().zoneID }
                if !zoneIDs.isEmpty {
                    let results = try await database.modifyRecordZones(saving: [], deleting: zoneIDs)
                    try CloudConfirm.zonesDeleted(results.deleteResults, zoneIDs)
                }
            } catch {
                logger.error("Couldn't delete iCloud data: \(error)")
                throw DeleteError.iCloudUnavailable
            }
        case .noAccount, .restricted:
            break // Nothing in iCloud to delete.
        case .temporarilyUnavailable, .unknown:
            throw DeleteError.iCloudUnavailable
        }
        deleteAllLocalData()
        circles.removeAllCircles(ownedByMe: true)
        save()
        failedDeletes = []
        localEditCount = [:]
        sentEditCount = [:]
        lastError = nil
        // Start over with a fresh engine, as if on a new device.
        try? FileManager.default.removeItem(at: stateURL)
        engine = nil
        startEngine()
    }

    // MARK: - SyncChangeRecorder

    func recordSaves(_ ids: [String]) {
        for id in ids { localEditCount[id, default: 0] += 1 }
        enqueue(ids.compactMap(store.recordID(forObjectID:)))
    }

    func recordDeletes(_ recordIDs: [CKRecord.ID]) {
        guard let engine, !recordIDs.isEmpty else { return }
        engine.state.remove(pendingRecordZoneChanges: recordIDs.map { .saveRecord($0) })
        engine.state.add(pendingRecordZoneChanges: recordIDs.map { .deleteRecord($0) })
    }

    /// Queues saves, first making sure the private zone exists if any are private. A save
    /// replaces any pending delete of the same record (e.g. a list made private and then
    /// shared again before either change was sent).
    private func enqueue(_ recordIDs: [CKRecord.ID]) {
        guard let engine, !recordIDs.isEmpty else { return }
        if recordIDs.contains(where: { $0.zoneID == CloudSchema.privateZoneID }) {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudSchema.privateZoneID))])
        }
        engine.state.remove(pendingRecordZoneChanges: recordIDs.map { .deleteRecord($0) })
        engine.state.add(pendingRecordZoneChanges: recordIDs.map { .saveRecord($0) })
    }

    /// Re-queues saves the engine gave up on, and deletes that failed. Unsynced objects
    /// are still marked as needing upload; failed deletes are remembered separately.
    private func retryFailedChanges() {
        enqueue(store.unsyncedRecordIDs())
        let failed = failedDeletes
        guard !failed.isEmpty else { return }
        failedDeletes = []
        recordDeletes(failed)
    }

    private var failedDeletes: [CKRecord.ID] {
        get {
            (defaults.stringArray(forKey: Self.failedDeletesKey) ?? []).compactMap { entry in
                let parts = entry.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return nil }
                return CKRecord.ID(recordName: parts[1], zoneID: CKRecordZone.ID(zoneName: parts[0]))
            }
        }
        set {
            defaults.set(newValue.map { "\($0.zoneID.zoneName)/\($0.recordName)" }, forKey: Self.failedDeletesKey)
        }
    }

    // MARK: - State persistence

    private func loadState() -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func saveState(_ state: CKSyncEngine.State.Serialization) {
        do {
            try FileManager.default.createDirectory(
                at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        } catch {
            logger.error("Couldn't save sync state: \(error)")
        }
    }

    // MARK: - Local lookups

    /// Circles organised by this user (who is never their recipient).
    private var circles: CircleStore {
        CircleStore(context: modelContext, myUserRecordName: identity?.userRecordName)
    }

    private var store: OwnRecordStore { OwnRecordStore(context: modelContext) }

    private func save() {
        do {
            try modelContext.save()
        } catch {
            logger.error("Couldn't save local changes from sync: \(error)")
        }
    }

    private static func message(for error: Error) -> String {
        guard let ckError = error as? CKError else { return error.localizedDescription }
        switch ckError.code {
        case .notAuthenticated: return "Sign in to iCloud to sync your wishlists."
        case .quotaExceeded: return "Your iCloud storage is full, so changes aren't syncing."
        case .networkUnavailable, .networkFailure: return "You're offline. Changes will sync when you reconnect."
        default: return ckError.localizedDescription
        }
    }
}

// MARK: - CKSyncEngineDelegate

extension SyncManager: CKSyncEngineDelegate {
    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // A replaced engine (after an account change) may still deliver late events.
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let update):
            saveState(update.stateSerialization)
        case .accountChange(let change):
            handleAccountChange(change, engine: syncEngine)
        case .fetchedDatabaseChanges(let changes):
            handleFetchedDatabaseChanges(changes, engine: syncEngine)
        case .fetchedRecordZoneChanges(let changes):
            applyFetchedRecordZoneChanges(changes)
        case .sentRecordZoneChanges(let sent):
            handleSentRecordZoneChanges(sent, engine: syncEngine)
        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves {
                logger.error("Couldn't create zone \(failure.zone.zoneID.zoneName): \(failure.error)")
                lastError = Self.message(for: failure.error)
            }
        case .willFetchChanges, .willSendChanges:
            isSyncing = true
            lastError = nil
        case .didFetchChanges:
            isSyncing = false
            // The engine also cycles when it can't reach iCloud; only count real syncs.
            if account == .unknown { await refreshAccountStatus() }
            guard account == .available else { break }
            lastSyncedAt = .now
            if !hasFetchedOnce {
                hasFetchedOnce = true
                finishInitialFetch(engine: syncEngine)
            }
        case .didSendChanges:
            isSyncing = false
        case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break
        @unknown default:
            logger.info("Unhandled sync event: \(event)")
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine, hasFetchedOnce else { return nil }
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        var recordsToSave: [CKRecord] = []
        var recordIDsToDelete: [CKRecord.ID] = []
        var orphanedSaves: [CKSyncEngine.PendingRecordZoneChange] = []

        for change in pending {
            guard recordsToSave.count + recordIDsToDelete.count < Self.batchSize else { break }
            switch change {
            case .saveRecord(let recordID):
                if let record = store.makeRecord(for: recordID) {
                    recordsToSave.append(record)
                    sentEditCount[recordID.recordName] = localEditCount[recordID.recordName, default: 0]
                } else {
                    // Deleted locally before it was sent, or moved to the other zone.
                    orphanedSaves.append(change)
                }
            case .deleteRecord(let recordID):
                recordIDsToDelete.append(recordID)
            @unknown default:
                break
            }
        }

        if !orphanedSaves.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: orphanedSaves)
        }
        guard !recordsToSave.isEmpty || !recordIDsToDelete.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: recordsToSave, recordIDsToDelete: recordIDsToDelete)
    }

    // MARK: Account changes

    private func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange, engine: CKSyncEngine) {
        switch change.changeType {
        case .signIn:
            // Merge with what's already in this account before sending anything.
            hasFetchedOnce = false
            reuploadEverything(engine: engine)
        case .signOut, .switchAccounts:
            // Local data belongs to the previous account.
            deleteAllLocalData()
            failedDeletes = []
            circles.removeAllCircles(ownedByMe: true)
            save()
            try? FileManager.default.removeItem(at: stateURL)
            self.engine = nil
            startEngine()
        @unknown default:
            break
        }
        Task { await refreshAccountStatus() }
    }

    /// After a fresh engine's first fetch: drop a default list that turned out to be
    /// unneeded, queue anything left, and send what was held back.
    private func finishInitialFetch(engine: CKSyncEngine) {
        if let unused = store.discardUnusedDefaultList() {
            engine.state.remove(pendingRecordZoneChanges: [.saveRecord(unused)])
            save()
        }
        enqueue(store.unsyncedRecordIDs())
        Task { try? await engine.sendChanges() }
    }

    private func reuploadEverything(engine: CKSyncEngine) {
        let recordIDs = store.markEverythingForUpload()
        save()
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudSchema.zoneID))])
        enqueue(recordIDs)
    }

    private func deleteAllLocalData() {
        store.deleteLists()
        save()
    }

    // MARK: Fetched changes

    private func handleFetchedDatabaseChanges(_ changes: CKSyncEngine.Event.FetchedDatabaseChanges, engine: CKSyncEngine) {
        for deletion in changes.deletions where ZoneKind(deletion.zoneID) == .circle {
            circles.removeCircle(zoneID: deletion.zoneID)
            save()
        }
        for deletion in changes.deletions
        where [.wishlists, .privateWishlists].contains(ZoneKind(deletion.zoneID)) {
            switch deletion.reason {
            case .encryptedDataReset:
                // The user reset their encrypted iCloud data; our copy is now the only one.
                let lists = (try? modelContext.fetch(FetchDescriptor<Wishlist>())) ?? []
                let items = (try? modelContext.fetch(FetchDescriptor<WishItem>())) ?? []
                lists.forEach { $0.cloudSystemFields = nil }
                items.forEach { $0.cloudSystemFields = nil }
                reuploadEverything(engine: engine)
            default:
                // Deleted from another device or from iCloud settings.
                store.deleteLists(inZone: deletion.zoneID)
                save()
            }
        }
    }

    private func applyFetchedRecordZoneChanges(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges) {
        let records = changes.modifications.map(\.record)
        // Gift circles this user organises live in their own zones in this database.
        let collector = GiftEventCollector()
        var circleStore = circles
        circleStore.events = collector
        circleStore.apply(modifications: records,
                          deletions: changes.deletions.map { ($0.recordID, $0.recordType) })
        defer { if !collector.events.isEmpty { onEvents?(collector.events) } }
        let followUp = store.apply(modifications: records,
                                   deletions: changes.deletions.map { ($0.recordID, $0.recordType) })
        save()
        // Moves made on other devices can leave edits from this one, and records in the
        // wrong zone, to send to where they now belong.
        enqueue(store.unsyncedRecordIDs())
        recordDeletes(followUp.strandedRecordIDs)
    }

    // MARK: Sent changes

    private func handleSentRecordZoneChanges(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) {
        var retries: [CKSyncEngine.PendingRecordZoneChange] = []
        var missingZones: Set<CKRecordZone.ID> = []

        for record in sent.savedRecords {
            let id = record.recordID.recordName
            let editedSinceSend = localEditCount[id, default: 0] != sentEditCount[id, default: 0]
            store.markSaved(record, editedSinceSend: editedSinceSend)
            if editedSinceSend { retries.append(.saveRecord(record.recordID)) }
        }

        for failure in sent.failedRecordSaves {
            let recordID = failure.record.recordID
            let id = recordID.recordName
            switch failure.error.code {
            case .serverRecordChanged:
                guard let serverRecord = failure.error.serverRecord else { continue }
                if store.resolveConflict(id: id, serverRecord: serverRecord) {
                    retries.append(.saveRecord(recordID))
                }
            case .zoneNotFound:
                missingZones.insert(recordID.zoneID)
                store.clearSystemFields(id: id)
                retries.append(.saveRecord(recordID))
            case .unknownItem:
                // Deleted on another device while we were editing it here.
                store.deleteLocal(recordID)
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                 .notAuthenticated, .operationCancelled, .requestRateLimited, .batchRequestFailed:
                break // The engine retries these itself.
            default:
                logger.error("Couldn't save \(id): \(failure.error)")
                lastError = Self.message(for: failure.error)
            }
        }

        var failedDeletes: [CKRecord.ID] = []
        for (recordID, error) in sent.failedRecordDeletes {
            switch error.code {
            case .unknownItem, .zoneNotFound:
                break // Already gone.
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                 .notAuthenticated, .operationCancelled, .requestRateLimited, .batchRequestFailed:
                break // The engine retries these itself.
            default:
                // Kept so it's retried on the next sync; otherwise friends would keep seeing it.
                logger.error("Couldn't delete \(recordID.recordName): \(error)")
                failedDeletes.append(recordID)
            }
        }
        if !failedDeletes.isEmpty {
            self.failedDeletes = Array(Set(self.failedDeletes + failedDeletes))
        }

        if !missingZones.isEmpty {
            engine.state.add(pendingDatabaseChanges: missingZones.map { .saveZone(CKRecordZone(zoneID: $0)) })
        }
        if !retries.isEmpty {
            engine.state.add(pendingRecordZoneChanges: retries)
        }
        save()
    }
}
