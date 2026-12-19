//
//  FriendsSync.swift
//  Gifted
//
//  Mirrors everything other people have shared with this user. Each accepted invite
//  appears as one zone in the user's shared database: a friend's "Wishlists" zone, or
//  a "Circle-…" zone for a gift circle someone invited them to. This engine only ever
//  fetches (circle changes are written directly by CircleService); the one change it
//  sends is deleting a zone, which is how a participant leaves a share.
//

import CloudKit
import Foundation
import Observation
import os
import SwiftData

@Observable
final class FriendsSync {
    private(set) var isJoining = false
    private(set) var lastError: String?
    /// Set after an invite is accepted so the UI can show the new friend.
    private(set) var lastJoinedOwnerName: String?
    /// A one-off message, e.g. after leaving a circle that turned out to be about this user.
    private(set) var notice: String?
    /// Called with friends' and circle members' changes worth notifying about.
    @ObservationIgnored var onEvents: (([GiftEvent]) -> Void)?

    @ObservationIgnored private let modelContext: ModelContext
    @ObservationIgnored private let store: FriendStore
    @ObservationIgnored private let identity: CloudIdentity?
    @ObservationIgnored private let stateURL: URL
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private lazy var container = CKContainer(identifier: AppConfig.cloudKitContainerID)
    @ObservationIgnored private let logger = Logger(subsystem: "com.edwintang.gifted", category: "FriendsSync")

    init(
        modelContext: ModelContext,
        identity: CloudIdentity? = nil,
        stateURL: URL = .applicationSupportDirectory.appending(path: "SharedSyncEngineState.json")
    ) {
        self.modelContext = modelContext
        self.store = FriendStore(context: modelContext)
        self.identity = identity
        self.stateURL = stateURL
    }

    private var circles: CircleStore {
        CircleStore(context: modelContext, myUserRecordName: identity?.userRecordName)
    }

    func start() {
        guard engine == nil else { return }
        let configuration = CKSyncEngine.Configuration(
            database: container.sharedCloudDatabase,
            stateSerialization: loadState(),
            delegate: self
        )
        engine = CKSyncEngine(configuration)
    }

    func syncNow() async {
        do {
            try await engine?.fetchChanges()
        } catch {
            logger.error("Fetching friends' wishlists failed: \(error)")
        }
    }

    // MARK: - Joining and leaving

    /// Called when the user opens an invite link: a friend's wishlists or a gift circle.
    func accept(_ metadata: CKShare.Metadata) async {
        let zoneID = metadata.share.recordID.zoneID
        let ownerName = zoneID.ownerName
        let isCircle = ZoneKind(zoneID) == .circle
        guard metadata.participantRole != .owner else {
            lastError = isCircle
                ? "That's the invite for your own circle. Send it to the other gifters."
                : "That's your own invite link. Send it to friends so they can see your wishlists."
            return
        }

        isJoining = true
        lastError = nil
        notice = nil
        defer { isJoining = false }
        // A circle might be about this user. Only join once it's certain who they are,
        // so a circle about them is recognised (and left) before anything is shown.
        if isCircle, let identity, await identity.refresh() == nil {
            lastError = "Couldn't confirm your iCloud account, so the circle wasn't opened. Check you're online and signed in to iCloud, then open the invite again."
            return
        }
        do {
            _ = try await container.accept(metadata)
            if !(await waitForSharedZone(zoneID)) {
                notice = isCircle
                    ? "You've joined the circle. It'll appear here once iCloud catches up."
                    : "You're following them now. Their lists will appear once iCloud catches up."
            }
            if !isCircle {
                store.ensureFriend(ownerName: ownerName,
                                   displayName: ShareTitle.ownerDisplayName(for: metadata.share))
                save()
                lastJoinedOwnerName = ownerName
            }
            try await engine?.fetchChanges()
        } catch {
            logger.error("Couldn't accept share: \(error)")
            lastError = "Couldn't open that invite. Check you're signed in to iCloud and try again."
        }
    }

    /// An accepted share's zone appears in the shared database a moment later, not
    /// straight away, so a fetch made at once can miss it. Waits up to five seconds.
    /// A zone that never appears usually means the two devices use different CloudKit
    /// environments (a Debug build and a TestFlight build can't share with each other).
    private func waitForSharedZone(_ zoneID: CKRecordZone.ID) async -> Bool {
        for attempt in 1...5 {
            if case .success? = try? await container.sharedCloudDatabase.recordZones(for: [zoneID])[zoneID] {
                return true
            }
            logger.notice("Accepted zone not visible yet (attempt \(attempt) of 5)")
            try? await Task.sleep(for: .seconds(1))
        }
        logger.error("Accepted a share but its zone never appeared. Are both devices on the same CloudKit environment?")
        return false
    }

    /// Stops following a friend: leaves their share and forgets their lists locally.
    func remove(_ friend: Friend) {
        let zoneID = CKRecordZone.ID(zoneName: CloudSchema.zoneID.zoneName, ownerName: friend.ownerName)
        engine?.state.add(pendingDatabaseChanges: [.deleteZone(zoneID)])
        store.removeFriend(ownerName: friend.ownerName)
        save()
    }

    func clearLastJoined() {
        lastJoinedOwnerName = nil
    }

    func clearNotice() {
        notice = nil
    }

    /// Leaves every friend's share and every circle this user was invited to, and
    /// forgets them on this device. Throws, changing nothing, if iCloud can't be reached.
    func leaveEverything() async throws {
        let database = container.sharedCloudDatabase
        do {
            let zoneIDs = try await database.allRecordZones().map(\.zoneID)
            if !zoneIDs.isEmpty {
                let results = try await database.modifyRecordZones(saving: [], deleting: zoneIDs)
                try CloudConfirm.zonesDeleted(results.deleteResults, zoneIDs)
            }
        } catch let error as CKError where error.code == .notAuthenticated {
            // Signed out: there are no shares to leave.
        } catch {
            logger.error("Couldn't leave shares: \(error)")
            throw SyncManager.DeleteError.iCloudUnavailable
        }
        store.removeAllFriends()
        circles.removeAllCircles(ownedByMe: false)
        save()
        try? FileManager.default.removeItem(at: stateURL)
        engine = nil
        start()
    }

    /// Leaves any circle that turned out to be about this user. Covers circles fetched
    /// before the user's identity was known.
    func leaveCirclesAboutMe() {
        guard let me = identity?.userRecordName else { return }
        let mine = CloudIdentityConstants.currentUserOwnerName
        let aboutMe = ((try? modelContext.fetch(FetchDescriptor<GiftCircle>())) ?? [])
            .filter { $0.zoneOwnerName != mine && $0.recipientOwnerName == me }
        leaveSurpriseCircles(aboutMe.map { CKRecordZone.ID(zoneName: $0.zoneName, ownerName: $0.zoneOwnerName) })
    }

    private func leaveSurpriseCircles(_ zoneIDs: [CKRecordZone.ID]) {
        guard !zoneIDs.isEmpty else { return }
        for zoneID in zoneIDs {
            circles.removeCircle(zoneID: zoneID)
        }
        engine?.state.add(pendingDatabaseChanges: zoneIDs.map { .deleteZone($0) })
        save()
        notice = "Someone's planning a surprise for you, so Gifted left that circle without showing you anything."
    }

    // MARK: - Persistence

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
            logger.error("Couldn't save shared sync state: \(error)")
        }
    }

    private func save() {
        do {
            try modelContext.save()
        } catch {
            logger.error("Couldn't save friends' data: \(error)")
        }
    }
}

extension FriendsSync {
    private func removeLocalCopy(of zoneID: CKRecordZone.ID) {
        switch ZoneKind(zoneID) {
        case .wishlists: store.removeFriend(ownerName: zoneID.ownerName)
        case .circle: circles.removeCircle(zoneID: zoneID)
        case .privateWishlists, .other: break // Private zones are never shared.
        }
    }
}

// MARK: - CKSyncEngineDelegate

extension FriendsSync: CKSyncEngineDelegate {
    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // A replaced engine (after an account change) may still deliver late events.
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let update):
            saveState(update.stateSerialization)

        case .accountChange(let change):
            switch change.changeType {
            case .signOut, .switchAccounts:
                // Shares were accepted by the previous account, and its identity no
                // longer applies: forget it so the new account's circles stay hidden
                // until it's known who they're for.
                identity?.reset()
                store.removeAllFriends()
                circles.removeAllCircles(ownedByMe: false)
                save()
                try? FileManager.default.removeItem(at: stateURL)
                engine = nil
                start()
            default:
                break
            }

        case .fetchedDatabaseChanges(let changes):
            for modification in changes.modifications where ZoneKind(modification.zoneID) == .wishlists {
                store.ensureFriend(ownerName: modification.zoneID.ownerName)
            }
            for deletion in changes.deletions {
                // The owner stopped sharing, removed this user, or this user left.
                removeLocalCopy(of: deletion.zoneID)
            }
            save()

        case .fetchedRecordZoneChanges(let changes):
            let records = changes.modifications.map(\.record)
            let deletions = changes.deletions.map { ($0.recordID, $0.recordType) }
            let collector = GiftEventCollector()
            var friendStore = store
            friendStore.events = collector
            friendStore.apply(
                modifications: records.filter { ZoneKind($0.recordID.zoneID) == .wishlists },
                deletions: deletions.filter { ZoneKind($0.0.zoneID) == .wishlists }
            )
            var circleStore = circles
            circleStore.events = collector
            let aboutMe = circleStore.apply(modifications: records, deletions: deletions)
            save()
            leaveSurpriseCircles(aboutMe)
            if !collector.events.isEmpty { onEvents?(collector.events) }

        case .sentDatabaseChanges(let sent):
            for zoneID in sent.deletedZoneIDs {
                removeLocalCopy(of: zoneID)
            }
            for (zoneID, error) in sent.failedZoneDeletes {
                logger.error("Couldn't leave \(zoneID.ownerName)'s share: \(error)")
            }
            save()

        case .sentRecordZoneChanges, .willFetchChanges, .willFetchRecordZoneChanges,
             .didFetchRecordZoneChanges, .didFetchChanges, .willSendChanges, .didSendChanges:
            break

        @unknown default:
            logger.info("Unhandled shared sync event: \(event)")
        }
    }

    /// Friends' wishlists are read-only and circle changes are saved directly, so there
    /// are never records to send.
    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        nil
    }
}
