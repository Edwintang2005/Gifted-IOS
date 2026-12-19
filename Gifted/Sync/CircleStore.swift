//
//  CircleStore.swift
//  Gifted
//
//  Applies gift-circle records to the local store. Records arrive from two places:
//  the private database (circles this user organises) and the shared database
//  (circles they were invited to). Kept free of CloudKit networking so it can be tested.
//

import CloudKit
import Foundation
import SwiftData

struct CircleStore {
    let context: ModelContext
    /// This user's iCloud user record name, used to spot circles that are about them.
    var myUserRecordName: String?
    /// Receives claim, split and member events, if set.
    var events: GiftEventCollector?

    // MARK: Lookups

    func circle(key: String) -> GiftCircle? {
        try? context.fetch(FetchDescriptor<GiftCircle>(predicate: #Predicate { $0.key == key })).first
    }

    func claim(key: String) -> CircleClaim? {
        try? context.fetch(FetchDescriptor<CircleClaim>(predicate: #Predicate { $0.key == key })).first
    }

    func contribution(key: String) -> CircleContribution? {
        try? context.fetch(FetchDescriptor<CircleContribution>(predicate: #Predicate { $0.key == key })).first
    }

    /// Finds or creates the circle for a zone. One created here (because a claim arrived
    /// before the circle record) stays hidden until the circle record arrives.
    @discardableResult
    func ensureCircle(zoneID: CKRecordZone.ID) -> GiftCircle {
        if let existing = circle(key: zoneID.circleKey) { return existing }
        let circle = GiftCircle(zoneName: zoneID.zoneName, zoneOwnerName: zoneID.ownerName)
        circle.isPlaceholder = true
        context.insert(circle)
        return circle
    }

    // MARK: Applying records

    /// Applies one batch of fetched changes. Returns the zones of circles that turned
    /// out to be about this user: they've been deleted locally, and the caller should
    /// leave them so the surprise stays a surprise.
    @discardableResult
    func apply(modifications records: [CKRecord],
               deletions: [(CKRecord.ID, CKRecord.RecordType)]) -> [CKRecordZone.ID] {
        let circleRecords = records.filter { ZoneKind($0.recordID.zoneID) == .circle }
        var zonesToLeave: [CKRecordZone.ID] = []

        // What things looked like before this batch, so only real news becomes an event:
        // joining a circle shouldn't announce every claim already in it.
        let before = events == nil || circleRecords.isEmpty ? [] : (try? context.fetch(FetchDescriptor<GiftCircle>())) ?? []
        // Only circles the user can see are news. While the user's identity is unknown
        // that excludes everyone else's circles, which might be about them.
        let knownCircles = Set(before.filter { $0.isVisible(to: myUserRecordName) }.map(\.key))
        let underPledged = Set(before.flatMap(\.claims).filter { claim in
            guard claim.claimMode == .split, let price = claim.itemPrice else { return false }
            return claim.pledgedTotal < price
        }.map(\.key))

        // Circles first so claims in the same batch attach to them.
        for record in circleRecords where record.recordType == CircleSchema.RecordType.circle {
            let zoneID = record.recordID.zoneID
            let recipient = record[CircleSchema.Field.recipientOwnerName] as? String
            if let me = myUserRecordName, recipient == me {
                removeCircle(zoneID: zoneID)
                zonesToLeave.append(zoneID)
                continue
            }
            ensureCircle(zoneID: zoneID).apply(record)
        }

        let leaving = Set(zonesToLeave)
        for record in circleRecords where !leaving.contains(record.recordID.zoneID) {
            let isKnown = knownCircles.contains(record.recordID.zoneID.circleKey)
            switch record {
            case let share as CKShare:
                let joined = applyShare(share)
                if isKnown, let circle = circle(key: share.recordID.zoneID.circleKey) {
                    for name in joined {
                        events?.add(.circleMemberJoined(circleKey: circle.key, circleTitle: circle.title, memberName: name))
                    }
                }
            case _ where record.recordType == CircleSchema.RecordType.claim:
                let (claim, isNew) = upsertClaim(record)
                if isNew, isKnown, claim.memberID != myUserRecordName, let circle = claim.circle {
                    events?.add(.circleClaim(circleKey: circle.key, circleTitle: circle.title,
                                             memberName: claim.memberName, itemTitle: claim.itemTitle,
                                             isSplit: claim.claimMode == .split))
                }
            case _ where record.recordType == CircleSchema.RecordType.contribution:
                upsertContribution(record)
            default:
                break
            }
        }

        for (recordID, recordType) in deletions where ZoneKind(recordID.zoneID) == .circle {
            let key = CircleKey.child(circleKey: recordID.zoneID.circleKey, recordName: recordID.recordName)
            switch recordType {
            case CircleSchema.RecordType.claim: claim(key: key).map(context.delete)
            case CircleSchema.RecordType.contribution: contribution(key: key).map(context.delete)
            case CircleSchema.RecordType.circle: removeCircle(zoneID: recordID.zoneID)
            default: break
            }
        }
        for key in underPledged {
            if let claim = claim(key: key), let price = claim.itemPrice, claim.pledgedTotal >= price,
               let circle = claim.circle {
                events?.add(.splitFullyPledged(circleKey: circle.key, circleTitle: circle.title,
                                               itemTitle: claim.itemTitle))
            }
        }
        return zonesToLeave
    }

    /// Stores a record this app just saved, so the change shows straight away rather
    /// than when the sync engine next fetches it.
    func upsert(_ record: CKRecord) {
        apply(modifications: [record], deletions: [])
    }

    @discardableResult
    private func upsertClaim(_ record: CKRecord) -> (CircleClaim, isNew: Bool) {
        let circle = ensureCircle(zoneID: record.recordID.zoneID)
        let key = CircleKey.child(circleKey: circle.key, recordName: record.recordID.recordName)
        let existing = claim(key: key)
        let claim = existing ?? {
            let new = CircleClaim(circleKey: circle.key, recordName: record.recordID.recordName)
            context.insert(new)
            new.circle = circle
            return new
        }()
        claim.apply(record)
        return (claim, existing == nil)
    }

    private func upsertContribution(_ record: CKRecord) {
        let circle = ensureCircle(zoneID: record.recordID.zoneID)
        let key = CircleKey.child(circleKey: circle.key, recordName: record.recordID.recordName)
        let contribution = contribution(key: key) ?? {
            let new = CircleContribution(circleKey: circle.key, recordName: record.recordID.recordName)
            context.insert(new)
            new.circle = circle
            return new
        }()
        contribution.apply(record)
    }

    /// The share lists who has joined; keep their names for the circle screen.
    /// Returns the names that weren't there before.
    private func applyShare(_ share: CKShare) -> [String] {
        let circle = ensureCircle(zoneID: share.recordID.zoneID)
        let previous = Set(circle.memberNames)
        circle.memberNames = share.participants
            .filter { $0.role == .owner || $0.acceptanceStatus == .accepted }
            .compactMap { $0.userIdentity.nameComponents?.formatted() }
            .filter { !$0.isEmpty }
        return circle.memberNames.filter { !previous.contains($0) }
    }

    // MARK: Removing

    func removeCircle(zoneID: CKRecordZone.ID) {
        circle(key: zoneID.circleKey).map(context.delete)
    }

    /// Clears circles after an account change. `ownedByMe` limits it to circles this user
    /// organises (private database) or was invited to (shared database).
    func removeAllCircles(ownedByMe: Bool) {
        let mine = CloudIdentityConstants.currentUserOwnerName
        for circle in (try? context.fetch(FetchDescriptor<GiftCircle>())) ?? []
        where (circle.zoneOwnerName == mine) == ownedByMe {
            context.delete(circle)
        }
    }
}
