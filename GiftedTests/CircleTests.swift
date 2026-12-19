//
//  CircleTests.swift
//  GiftedTests
//

import CloudKit
import Foundation
import SwiftData
import Testing
@testable import Gifted

private let me = "_me"
private let alice = "_alice"

private func circleZone(_ name: String = "Circle-1", owner: String = "_organiser") -> CKRecordZone.ID {
    CKRecordZone.ID(zoneName: name, ownerName: owner)
}

private func circleRecord(zone: CKRecordZone.ID, recipient: String = alice) -> CKRecord {
    CircleRecordBuilder.circle(zoneID: zone, recipientOwnerName: recipient, recipientName: "Alice",
                               occasion: "Birthday", occasionDate: nil,
                               organiserID: "_organiser", organiserName: "Bob")
}

private func gift(_ name: String = "scarf", price: Decimal? = 100) -> GiftSnapshot {
    GiftSnapshot(itemRecordName: name, title: name.capitalized, price: price, currencyCode: "AUD")
}

// MARK: - CircleStore

struct CircleStoreTests {
    let container = GiftedSchema.makeInMemoryContainer()
    var context: ModelContext { container.mainContext }
    var store: CircleStore { CircleStore(context: context, myUserRecordName: me) }

    private func allCircles() -> [GiftCircle] {
        (try? context.fetch(FetchDescriptor<GiftCircle>())) ?? []
    }

    @Test func circleClaimsAndPledgesAttachToTheirCircle() throws {
        let zone = circleZone()
        store.apply(modifications: [
            circleRecord(zone: zone),
            CircleRecordBuilder.claim(zoneID: zone, gift: gift(), mode: .split, memberID: "_bob", memberName: "Bob", claimID: ""),
            CircleRecordBuilder.contribution(zoneID: zone, itemRecordName: "scarf", claimID: "", amount: 40,
                                             currencyCode: "AUD", memberID: "_bob", memberName: "Bob"),
            CircleRecordBuilder.contribution(zoneID: zone, itemRecordName: "scarf", claimID: "", amount: 25,
                                             currencyCode: "AUD", memberID: "_carol", memberName: "Carol"),
        ], deletions: [])
        try context.save()

        let circle = try #require(store.circle(key: zone.circleKey))
        #expect(!circle.isPlaceholder)
        #expect(circle.recipientName == "Alice")
        let claim = try #require(circle.claim(forItem: "scarf"))
        #expect(claim.claimMode == .split)
        #expect(claim.pledgedTotal == 65)
        #expect(GiftStatus(claim: claim, me: me).badge?.text == "Split \u{00B7} 65%")
    }

    @Test func claimsBeforeTheirCircleStayHiddenUntilItArrives() throws {
        let zone = circleZone()
        store.apply(modifications: [
            CircleRecordBuilder.claim(zoneID: zone, gift: gift(), mode: .solo, memberID: "_bob", memberName: "Bob"),
        ], deletions: [])
        #expect(allCircles().visible(to: me).isEmpty)

        store.apply(modifications: [circleRecord(zone: zone)], deletions: [])
        try context.save()
        let visible = allCircles().visible(to: me)
        #expect(visible.count == 1)
        #expect(visible.first?.claims.count == 1)
    }

    @Test func circleAboutMeIsDroppedAndReportedForLeaving() throws {
        let zone = circleZone()
        // A claim arrives first, then the circle record reveals it's about this user.
        store.apply(modifications: [
            CircleRecordBuilder.claim(zoneID: zone, gift: gift(), mode: .solo, memberID: "_bob", memberName: "Bob"),
        ], deletions: [])
        let toLeave = store.apply(modifications: [circleRecord(zone: zone, recipient: me)], deletions: [])
        try context.save()

        #expect(toLeave == [zone])
        #expect(allCircles().isEmpty)
        #expect(((try? context.fetchCount(FetchDescriptor<CircleClaim>())) ?? -1) == 0)
    }

    @Test func othersCirclesStayHiddenUntilIdentityIsKnown() throws {
        // Stored while the user's identity was unknown: it might be about them, so it
        // isn't shown, and it raises no notifications.
        let collector = GiftEventCollector()
        var unknown = CircleStore(context: context, myUserRecordName: nil)
        unknown.events = collector
        let zone = circleZone()
        unknown.apply(modifications: [circleRecord(zone: zone, recipient: me)], deletions: [])
        unknown.apply(modifications: [
            CircleRecordBuilder.claim(zoneID: zone, gift: gift(), mode: .solo, memberID: "_bob", memberName: "Bob"),
        ], deletions: [])
        try context.save()
        #expect(allCircles().visible(to: nil).isEmpty)
        #expect(collector.events.isEmpty)

        // Once known, a circle about the user is never shown; one about someone else is.
        #expect(allCircles().visible(to: me).isEmpty)
        #expect(allCircles().visible(to: "_someoneElse").count == 1)
    }

    @Test func myOwnCirclesShowWithoutIdentity() throws {
        let mine = CKRecordZone.ID(zoneName: "Circle-mine", ownerName: CloudIdentityConstants.currentUserOwnerName)
        CircleStore(context: context, myUserRecordName: nil)
            .apply(modifications: [circleRecord(zone: mine)], deletions: [])
        try context.save()
        #expect(allCircles().visible(to: nil).count == 1)
    }

    @Test func pledgesToAnEarlierClaimDontCountTowardsANewOne() throws {
        let zone = circleZone()
        store.apply(modifications: [
            circleRecord(zone: zone),
            CircleRecordBuilder.claim(zoneID: zone, gift: gift(), mode: .split, memberID: "_bob", memberName: "Bob",
                                      claimID: "new"),
            // Left over from a split that was cancelled before this device saw it.
            CircleRecordBuilder.contribution(zoneID: zone, itemRecordName: "scarf", claimID: "old", amount: 60,
                                             currencyCode: "AUD", memberID: "_carol", memberName: "Carol"),
            CircleRecordBuilder.contribution(zoneID: zone, itemRecordName: "scarf", claimID: "new", amount: 20,
                                             currencyCode: "AUD", memberID: "_bob", memberName: "Bob"),
        ], deletions: [])
        try context.save()
        let claim = try #require(store.circle(key: zone.circleKey)?.claim(forItem: "scarf"))
        #expect(claim.pledgedTotal == 20)
        #expect(claim.contributions.map(\.memberName) == ["Bob"])
    }

    @Test func recordsInDifferentCirclesDontCollide() throws {
        let one = circleZone("Circle-1"), two = circleZone("Circle-2", owner: "_dan")
        store.apply(modifications: [
            circleRecord(zone: one), circleRecord(zone: two),
            CircleRecordBuilder.claim(zoneID: one, gift: gift(), mode: .solo, memberID: "_bob", memberName: "Bob"),
            CircleRecordBuilder.claim(zoneID: two, gift: gift(), mode: .solo, memberID: "_dan", memberName: "Dan"),
        ], deletions: [])
        try context.save()
        #expect(store.circle(key: one.circleKey)?.claims.first?.memberName == "Bob")
        #expect(store.circle(key: two.circleKey)?.claims.first?.memberName == "Dan")
    }

    @Test func deletionsAndAccountClearing() throws {
        let zone = circleZone()
        let claim = CircleRecordBuilder.claim(zoneID: zone, gift: gift(), mode: .solo, memberID: "_bob", memberName: "Bob")
        let mineZone = circleZone("Circle-mine", owner: CKCurrentUserDefaultName)
        store.apply(modifications: [circleRecord(zone: zone), claim, circleRecord(zone: mineZone)], deletions: [])
        store.apply(modifications: [], deletions: [(claim.recordID, CircleSchema.RecordType.claim)])
        try context.save()
        #expect(store.circle(key: zone.circleKey)?.claims.isEmpty == true)

        store.removeAllCircles(ownedByMe: false)
        try context.save()
        #expect(allCircles().map(\.zoneName) == ["Circle-mine"])
        #expect(allCircles().first?.isOrganisedByMe == true)
    }

    @Test func friendStoreIgnoresCircleShares() throws {
        let share = CKShare(recordZoneID: circleZone())
        share[CKShare.SystemFieldKey.title] = CircleSchema.shareTitle
        FriendStore(context: context).apply(modifications: [share], deletions: [])
        #expect(((try? context.fetchCount(FetchDescriptor<Friend>())) ?? -1) == 0)
    }

    @Test func zoneKindsAndOwnerConstant() {
        #expect(ZoneKind(CloudSchema.zoneID) == .wishlists)
        #expect(ZoneKind(circleZone()) == .circle)
        #expect(ZoneKind(CKRecordZone.ID(zoneName: "Other", ownerName: "x")) == .other)
        #expect(CloudIdentityConstants.currentUserOwnerName == CKCurrentUserDefaultName)
    }
}

// MARK: - CircleService

/// Stands in for iCloud. Records listed in `conflicts` fail once as if someone else
/// saved them first.
final class FakeCircleCloud: CircleCloud {
    var saved: [CKRecord.ID: CKRecord] = [:]
    var deleted: [CKRecord.ID] = []
    var deletedZones: [CKRecordZone.ID] = []
    var conflicts: [CKRecord.ID: CKRecord] = [:]
    /// Records that have been deleted on the server: saving them fails.
    var missing: Set<CKRecord.ID> = []
    var failure: Error?

    func createZone(_ zoneID: CKRecordZone.ID) async throws {
        if let failure { throw failure }
    }

    func deleteZone(_ zoneID: CKRecordZone.ID, in database: CircleDatabase) async throws {
        if let failure { throw failure }
        deletedZones.append(zoneID)
    }

    func save(_ records: [CKRecord], in database: CircleDatabase, atomically: Bool) async throws
        -> [CKRecord.ID: Result<CKRecord, Error>] {
        if let failure { throw failure }
        let conflicting = records.filter { conflicts[$0.recordID] != nil || missing.contains($0.recordID) }
        var results: [CKRecord.ID: Result<CKRecord, Error>] = [:]
        for record in records {
            if missing.contains(record.recordID) {
                results[record.recordID] = .failure(CKError(.unknownItem))
            } else if let server = conflicts.removeValue(forKey: record.recordID) {
                results[record.recordID] = .failure(CKError(.serverRecordChanged,
                                                            userInfo: [CKRecordChangedErrorServerRecordKey: server]))
            } else if atomically && !conflicting.isEmpty {
                results[record.recordID] = .failure(CKError(.batchRequestFailed))
            } else {
                saved[record.recordID] = record
                results[record.recordID] = .success(record)
            }
        }
        return results
    }

    func delete(_ recordIDs: [CKRecord.ID], in database: CircleDatabase) async throws {
        if let failure { throw failure }
        deleted += recordIDs
    }

    func fetchShare(zoneID: CKRecordZone.ID, in database: CircleDatabase) async throws -> CKShare? { nil }
}

struct CircleServiceTests {
    let container = GiftedSchema.makeInMemoryContainer()
    let cloud = FakeCircleCloud()
    let service: CircleService
    let circle: GiftCircle

    init() throws {
        let defaults = try #require(UserDefaults(suiteName: "CircleServiceTests-\(UUID().uuidString)"))
        let identity = CloudIdentity(defaults: defaults, userRecordName: me)
        service = CircleService(context: container.mainContext, cloud: cloud, identity: identity)
        let store = CircleStore(context: container.mainContext, myUserRecordName: me)
        let zone = circleZone()
        store.apply(modifications: [circleRecord(zone: zone)], deletions: [])
        circle = try #require(store.circle(key: zone.circleKey))
    }

    @Test func claimingAGift() async throws {
        try await service.claim(gift(), in: circle, myName: "Me")
        let claim = try #require(circle.claim(forItem: "scarf"))
        #expect(claim.memberID == me)
        #expect(GiftStatus(claim: claim, me: me) == .claimed(by: "Me", isMe: true, isBought: false))
    }

    @Test func losingAClaimRaceShowsTheWinner() async throws {
        let zone = circleZone()
        let carols = CircleRecordBuilder.claim(zoneID: zone, gift: gift(), mode: .solo,
                                               memberID: "_carol", memberName: "Carol")
        cloud.conflicts[carols.recordID] = carols

        await #expect(throws: CircleError.alreadyClaimed(by: "Carol")) {
            try await service.claim(gift(), in: circle, myName: "Me")
        }
        #expect(circle.claim(forItem: "scarf")?.memberName == "Carol")
    }

    @Test func splittingAndChippingIn() async throws {
        try await service.startSplit(gift(), in: circle, myAmount: 30, myName: "Me")
        let claim = try #require(circle.claim(forItem: "scarf"))
        #expect(claim.claimMode == .split)
        #expect(claim.pledgedTotal == 30)

        // Changing my pledge updates the same record rather than adding another.
        try await service.pledge(50, to: claim, myName: "Me")
        #expect(claim.contributions.count == 1)
        #expect(claim.pledgedTotal == 50)
    }

    @Test func withdrawingTheLastPledgeRemovesTheSplit() async throws {
        try await service.startSplit(gift(), in: circle, myAmount: 30, myName: "Me")
        let claim = try #require(circle.claim(forItem: "scarf"))
        try await service.withdrawPledge(from: claim)
        #expect(circle.claim(forItem: "scarf") == nil)
        #expect(cloud.deleted.count == 2)
    }

    @Test func markingBoughtReappliesOverAnotherDevicesChange() async throws {
        try await service.claim(gift(), in: circle, myName: "Me")
        let claim = try #require(circle.claim(forItem: "scarf"))
        // Another of my devices changed the claim since this one last saw it.
        let server = try #require(cloud.saved[CKRecord.ID(recordName: claim.recordName, zoneID: circleZone())])
        cloud.conflicts[server.recordID] = server

        try await service.setBought(claim, true)
        #expect(claim.isBought)
    }

    @Test func circleActionsNeedICloud() async throws {
        let defaults = try #require(UserDefaults(suiteName: "CircleServiceTests-\(UUID().uuidString)"))
        let signedOut = CircleService(context: container.mainContext, cloud: cloud,
                                      identity: CloudIdentity(defaults: defaults))
        await #expect(throws: CircleError.notSignedIn) {
            try await signedOut.claim(gift(), in: circle, myName: "Me")
        }
    }

    @Test func offlineErrorsAreExplained() async throws {
        cloud.failure = CKError(.networkUnavailable)
        await #expect(throws: CircleError.self) {
            try await service.claim(gift(), in: circle, myName: "Me")
        }
        let error = CircleService.friendly(CKError(.networkUnavailable))
        #expect(error.localizedDescription.contains("offline"))
    }

    @Test func releasingChecksTheClaimIsStillMine() async throws {
        try await service.claim(gift(), in: circle, myName: "Me")
        let claim = try #require(circle.claim(forItem: "scarf"))
        // Meanwhile, on another device, I released it and Carol claimed the gift.
        let carols = CircleRecordBuilder.claim(zoneID: circleZone(), gift: gift(), mode: .solo,
                                               memberID: "_carol", memberName: "Carol")
        cloud.conflicts[carols.recordID] = carols

        await #expect(throws: CircleError.claimChanged(by: "Carol")) {
            try await service.release(claim)
        }
        #expect(cloud.deleted.isEmpty)
        #expect(circle.claim(forItem: "scarf")?.memberName == "Carol")
    }

    @Test func releasingAfterAnotherDeviceChangedMyClaimStillWorks() async throws {
        try await service.claim(gift(), in: circle, myName: "Me")
        let claim = try #require(circle.claim(forItem: "scarf"))
        // My other device marked it bought: same claim, newer version.
        let server = try #require(cloud.saved[CKRecord.ID(recordName: claim.recordName, zoneID: circleZone())])
        cloud.conflicts[server.recordID] = server

        try await service.release(claim)
        #expect(cloud.deleted.map(\.recordName) == [claim.recordName])
        #expect(circle.claim(forItem: "scarf") == nil)
    }

    @Test func pledgingToACancelledSplitFails() async throws {
        try await service.startSplit(gift(), in: circle, myAmount: 30, myName: "Me")
        let claim = try #require(circle.claim(forItem: "scarf"))
        let claimID = CKRecord.ID(recordName: claim.recordName, zoneID: circleZone())
        cloud.saved = [:]
        cloud.missing = [claimID]

        await #expect(throws: CircleError.self) {
            try await service.pledge(50, to: claim, myName: "Me")
        }
        #expect(cloud.saved.isEmpty)
        #expect(circle.claim(forItem: "scarf") == nil)
    }

    @Test func newSplitsGetTheirOwnPledgeRecords() async throws {
        try await service.startSplit(gift(), in: circle, myAmount: 30, myName: "Me")
        let first = try #require(circle.claim(forItem: "scarf"))
        let firstPledge = try #require(first.contributions.first?.recordName)
        let firstID = first.claimID
        try await service.release(first)
        try await service.startSplit(gift(), in: circle, myAmount: 30, myName: "Me")
        let second = try #require(circle.claim(forItem: "scarf"))
        #expect(!second.claimID.isEmpty && firstID != second.claimID)
        #expect(second.contributions.first?.recordName != firstPledge)
    }

    @Test func leavingRemovesTheCircle() async throws {
        try await service.leave(circle)
        #expect(cloud.deletedZones == [circleZone()])
        #expect(((try? container.mainContext.fetchCount(FetchDescriptor<GiftCircle>())) ?? -1) == 0)
    }
}
