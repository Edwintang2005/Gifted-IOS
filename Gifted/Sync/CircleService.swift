//
//  CircleService.swift
//  Gifted
//
//  Everything a user does in a gift circle: start one, claim a gift, start or chip in
//  to a split, mark things bought or paid, leave.
//
//  Unlike wishlists, circle changes are written straight to iCloud instead of queued
//  for the sync engine. A claim only means something once the server has confirmed
//  nobody else got there first, so these actions need a connection and report
//  conflicts immediately. The sync engines still fetch everyone else's changes.
//

import CloudKit
import Foundation
import Observation
import os
import SwiftData

nonisolated enum CircleDatabase: Equatable {
    case privateDB, sharedDB

    /// Circles this user organises live in their private database; others in shared.
    init(zoneOwnerName: String) {
        self = zoneOwnerName == CKCurrentUserDefaultName ? .privateDB : .sharedDB
    }
}

/// The iCloud calls circles need, behind a protocol so tests can fake them.
protocol CircleCloud {
    func createZone(_ zoneID: CKRecordZone.ID) async throws
    func deleteZone(_ zoneID: CKRecordZone.ID, in database: CircleDatabase) async throws
    func save(_ records: [CKRecord], in database: CircleDatabase, atomically: Bool) async throws
        -> [CKRecord.ID: Result<CKRecord, Error>]
    func delete(_ recordIDs: [CKRecord.ID], in database: CircleDatabase) async throws
    func fetchShare(zoneID: CKRecordZone.ID, in database: CircleDatabase) async throws -> CKShare?
}

enum CircleError: LocalizedError, Equatable {
    case notSignedIn
    case alreadyClaimed(by: String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Sign in to iCloud to use gift circles."
        case .alreadyClaimed(let name): "\(name) has already claimed this gift."
        case .unavailable(let message): message
        }
    }
}

@Observable
final class CircleService {
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let cloud: CircleCloud
    @ObservationIgnored let identity: CloudIdentity
    @ObservationIgnored private let logger = Logger(subsystem: "com.edwintang.gifted", category: "Circles")

    init(context: ModelContext, cloud: CircleCloud, identity: CloudIdentity) {
        self.context = context
        self.cloud = cloud
        self.identity = identity
    }

    var myID: String? { identity.userRecordName }

    private var store: CircleStore {
        CircleStore(context: context, myUserRecordName: identity.userRecordName)
    }

    // MARK: - Circles

    /// Creates a circle for a friend and its share. The caller then shows the sharing
    /// screen so the organiser can invite the other gifters.
    func startCircle(for friend: Friend, occasion: String, occasionDate: Date?,
                     myName: String) async throws -> (GiftCircle, CKShare) {
        let me = try requireMe()
        let zoneID = CircleSchema.newZoneID()
        do {
            try await cloud.createZone(zoneID)
            let circleRecord = CircleRecordBuilder.circle(
                zoneID: zoneID, recipientOwnerName: friend.ownerName, recipientName: friend.displayName,
                occasion: occasion, occasionDate: occasionDate, organiserID: me, organiserName: myName)
            let share = CKShare(recordZoneID: zoneID)
            share[CKShare.SystemFieldKey.title] = CircleSchema.shareTitle
            share.publicPermission = .none // Invite-only, so a forwarded link can't reach the recipient.

            let results = try await cloud.save([circleRecord, share], in: .privateDB, atomically: true)
            let savedCircle = try results[circleRecord.recordID]?.get() ?? circleRecord
            guard let savedShare = try results[share.recordID]?.get() as? CKShare else {
                throw CircleError.unavailable("Couldn't set up the circle's invite. Please try again.")
            }
            store.upsert(savedCircle)
            store.upsert(savedShare)
            try context.save()
            guard let circle = store.circle(key: zoneID.circleKey) else {
                throw CircleError.unavailable("Couldn't save the circle. Please try again.")
            }
            return (circle, savedShare)
        } catch {
            throw Self.friendly(error)
        }
    }

    /// The share for inviting more people. Only the organiser can invite.
    func inviteShare(for circle: GiftCircle) async throws -> CKShare {
        do {
            guard let share = try await cloud.fetchShare(zoneID: zoneID(of: circle), in: .privateDB) else {
                throw CircleError.unavailable("This circle's invite couldn't be found.")
            }
            return share
        } catch {
            throw Self.friendly(error)
        }
    }

    /// Leaving deletes the circle for an organiser (for everyone) and removes a member.
    func leave(_ circle: GiftCircle) async throws {
        let zoneID = zoneID(of: circle)
        do {
            try await cloud.deleteZone(zoneID, in: CircleDatabase(zoneOwnerName: circle.zoneOwnerName))
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
            // Already gone.
        } catch {
            throw Self.friendly(error)
        }
        store.removeCircle(zoneID: zoneID)
        try? context.save()
    }

    // MARK: - Claims and splits

    /// "I'll get this": claims the whole gift.
    func claim(_ gift: GiftSnapshot, in circle: GiftCircle, myName: String) async throws {
        let me = try requireMe()
        let record = CircleRecordBuilder.claim(zoneID: zoneID(of: circle), gift: gift, mode: .solo,
                                               memberID: me, memberName: myName)
        try await saveNewClaim(record, alongside: [], in: circle)
    }

    /// Starts a split: claims the gift as a group purchase this user will make, with
    /// their own pledge towards it.
    func startSplit(_ gift: GiftSnapshot, in circle: GiftCircle, myAmount: Decimal, myName: String) async throws {
        let me = try requireMe()
        let zoneID = zoneID(of: circle)
        let claim = CircleRecordBuilder.claim(zoneID: zoneID, gift: gift, mode: .split,
                                              memberID: me, memberName: myName)
        let pledge = CircleRecordBuilder.contribution(
            zoneID: zoneID, itemRecordName: gift.itemRecordName, amount: myAmount,
            currencyCode: gift.currencyCode, memberID: me, memberName: myName)
        try await saveNewClaim(claim, alongside: [pledge], in: circle)
    }

    /// Chips in to a split, or changes this user's pledge.
    func pledge(_ amount: Decimal, to claim: CircleClaim, myName: String) async throws {
        let me = try requireMe()
        guard let circle = claim.circle else { return }
        let existing = claim.contributions.first { $0.memberID == me }
        let record = CircleRecordBuilder.contribution(
            zoneID: zoneID(of: circle), itemRecordName: claim.itemRecordName, amount: amount,
            currencyCode: claim.currencyCode, memberID: me, memberName: myName,
            existingSystemFields: existing?.cloudSystemFields)
        try await save(record, in: circle) { server in
            server[CircleSchema.Field.amount] = DecimalField.encode(amount)
        }
    }

    /// Takes back this user's pledge. A split nobody is pledging to any more is removed.
    func withdrawPledge(from claim: CircleClaim) async throws {
        let me = try requireMe()
        guard let circle = claim.circle, let mine = claim.contributions.first(where: { $0.memberID == me })
        else { return }
        let zoneID = zoneID(of: circle)
        var toDelete = [CKRecord.ID(recordName: mine.recordName, zoneID: zoneID)]
        if claim.contributions.count == 1 {
            toDelete.append(CKRecord.ID(recordName: claim.recordName, zoneID: zoneID))
        }
        try await delete(toDelete, in: circle)
    }

    /// Un-claims a gift, removing every pledge towards it.
    func release(_ claim: CircleClaim) async throws {
        guard let circle = claim.circle else { return }
        let zoneID = zoneID(of: circle)
        let ids = [CKRecord.ID(recordName: claim.recordName, zoneID: zoneID)]
            + claim.contributions.map { CKRecord.ID(recordName: $0.recordName, zoneID: zoneID) }
        try await delete(ids, in: circle)
    }

    func setBought(_ claim: CircleClaim, _ bought: Bool) async throws {
        guard let circle = claim.circle, let fields = claim.cloudSystemFields,
              let record = CKRecord.fromSystemFields(fields) else { return }
        record[CircleSchema.Field.isBought] = bought
        try await save(record, in: circle) { $0[CircleSchema.Field.isBought] = bought }
    }

    func setPaid(_ contribution: CircleContribution, _ paid: Bool) async throws {
        guard let circle = contribution.circle, let fields = contribution.cloudSystemFields,
              let record = CKRecord.fromSystemFields(fields) else { return }
        record[CircleSchema.Field.isPaid] = paid
        try await save(record, in: circle) { $0[CircleSchema.Field.isPaid] = paid }
    }

    // MARK: - Saving

    /// Saves a new claim (plus any pledge) only if nobody else has claimed the gift.
    private func saveNewClaim(_ claim: CKRecord, alongside others: [CKRecord], in circle: GiftCircle) async throws {
        let database = CircleDatabase(zoneOwnerName: circle.zoneOwnerName)
        let results: [CKRecord.ID: Result<CKRecord, Error>]
        do {
            results = try await cloud.save([claim] + others, in: database, atomically: true)
        } catch {
            throw Self.friendly(error)
        }

        if case .failure(let error) = results[claim.recordID] {
            if let ckError = error as? CKError, ckError.code == .serverRecordChanged,
               let existing = ckError.serverRecord {
                // Someone beat us to it: show their claim instead.
                store.upsert(existing)
                try? context.save()
                let name = existing[CircleSchema.Field.memberName] as? String ?? "Someone"
                throw CircleError.alreadyClaimed(by: name)
            }
            throw Self.friendly(error)
        }
        for result in results.values {
            store.upsert(try result.get())
        }
        try context.save()
    }

    /// Saves an update. If someone changed the record meanwhile, reapplies this change
    /// to their version and tries once more.
    private func save(_ record: CKRecord, in circle: GiftCircle, reapply: (CKRecord) -> Void) async throws {
        let database = CircleDatabase(zoneOwnerName: circle.zoneOwnerName)
        do {
            store.upsert(try await saveOne(record, in: database))
        } catch let error as CKError where error.code == .serverRecordChanged {
            guard let server = error.serverRecord else { throw Self.friendly(error) }
            reapply(server)
            do {
                store.upsert(try await saveOne(server, in: database))
            } catch {
                throw Self.friendly(error)
            }
        } catch {
            throw Self.friendly(error)
        }
        try context.save()
    }

    private func saveOne(_ record: CKRecord, in database: CircleDatabase) async throws -> CKRecord {
        let results = try await cloud.save([record], in: database, atomically: false)
        guard let result = results[record.recordID] else {
            throw CircleError.unavailable("iCloud didn't confirm the change. Please try again.")
        }
        return try result.get()
    }

    private func delete(_ ids: [CKRecord.ID], in circle: GiftCircle) async throws {
        do {
            try await cloud.delete(ids, in: CircleDatabase(zoneOwnerName: circle.zoneOwnerName))
        } catch {
            throw Self.friendly(error)
        }
        store.apply(modifications: [], deletions: ids.map { id in
            let type = id.recordName.hasPrefix("claim-")
                ? CircleSchema.RecordType.claim : CircleSchema.RecordType.contribution
            return (id, type)
        })
        try context.save()
    }

    // MARK: - Helpers

    private func requireMe() throws -> String {
        guard let me = identity.userRecordName else { throw CircleError.notSignedIn }
        return me
    }

    private func zoneID(of circle: GiftCircle) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: circle.zoneName, ownerName: circle.zoneOwnerName)
    }

    static func friendly(_ error: Error) -> Error {
        if error is CircleError { return error }
        guard let ckError = error as? CKError else { return error }
        switch ckError.code {
        case .networkUnavailable, .networkFailure:
            return CircleError.unavailable("You're offline. Gift circles need a connection so nobody doubles up.")
        case .notAuthenticated:
            return CircleError.notSignedIn
        case .zoneNotFound, .userDeletedZone:
            return CircleError.unavailable("This circle no longer exists.")
        case .permissionFailure:
            return CircleError.unavailable("You're no longer a member of this circle.")
        default:
            return CircleError.unavailable("Something went wrong with iCloud. Please try again.")
        }
    }
}

/// The real iCloud implementation.
final class LiveCircleCloud: CircleCloud {
    private lazy var container = CKContainer(identifier: AppConfig.cloudKitContainerID)

    var cloudContainer: CKContainer { container }

    private func database(_ database: CircleDatabase) -> CKDatabase {
        database == .privateDB ? container.privateCloudDatabase : container.sharedCloudDatabase
    }

    func createZone(_ zoneID: CKRecordZone.ID) async throws {
        _ = try await container.privateCloudDatabase.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)],
                                                                        deleting: [])
    }

    func deleteZone(_ zoneID: CKRecordZone.ID, in database: CircleDatabase) async throws {
        _ = try await self.database(database).modifyRecordZones(saving: [], deleting: [zoneID])
    }

    func save(_ records: [CKRecord], in database: CircleDatabase, atomically: Bool) async throws
        -> [CKRecord.ID: Result<CKRecord, Error>] {
        try await self.database(database).modifyRecords(
            saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: atomically
        ).saveResults
    }

    func delete(_ recordIDs: [CKRecord.ID], in database: CircleDatabase) async throws {
        let results = try await self.database(database).modifyRecords(saving: [], deleting: recordIDs).deleteResults
        for case .failure(let error) in results.values where (error as? CKError)?.code != .unknownItem {
            throw error
        }
    }

    func fetchShare(zoneID: CKRecordZone.ID, in database: CircleDatabase) async throws -> CKShare? {
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
        do {
            return try await self.database(database).record(for: shareID) as? CKShare
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }
}
