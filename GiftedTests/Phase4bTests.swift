//
//  Phase4bTests.swift
//  GiftedTests
//
//  Private lists (zone moves), archiving, upcoming occasions and the Shortcut.
//

import CloudKit
import Foundation
import SwiftData
import Testing
@testable import Gifted

struct PrivateListTests {
    let container = GiftedSchema.makeInMemoryContainer()
    var context: ModelContext { container.mainContext }
    var store: OwnRecordStore { OwnRecordStore(context: context) }

    private func lists() -> [Wishlist] { (try? context.fetch(FetchDescriptor<Wishlist>())) ?? [] }

    @Test func privateListsAndTheirGiftsLiveInThePrivateZone() {
        let list = Wishlist(name: "Secret")
        list.isPrivate = true
        let item = WishItem(title: "Ring")
        context.insert(list)
        context.insert(item)
        item.wishlist = list

        #expect(list.makeRecord().recordID.zoneID == CloudSchema.privateZoneID)
        let itemRecord = item.makeRecord()
        #expect(itemRecord.recordID.zoneID == CloudSchema.privateZoneID)
        #expect((itemRecord[CloudSchema.Field.wishlist] as? CKRecord.Reference)?.recordID.zoneID == CloudSchema.privateZoneID)
    }

    @Test func makingAListPrivateMovesItAndItsGifts() throws {
        let spy = RecorderSpy()
        let library = Library(context: context, sync: spy)
        let list = library.createWishlist(named: "Secret")
        let item = library.addItem(ItemDraft(title: "Ring", imageData: Data([1])), to: list)
        // As if both had synced to the shared zone.
        list.cloudSystemFields = list.makeRecord().encodedSystemFields
        item.cloudSystemFields = item.makeRecord().encodedSystemFields
        item.imageNeedsUpload = false
        spy.saved = []

        library.setPrivate(list, true)

        #expect(Set(spy.deleted) == [list.id, item.id])
        #expect(spy.deletedFromPrivate.isEmpty)             // deleted from the shared zone
        #expect(Set(spy.saved) == [list.id, item.id])       // created in the private zone
        // The old copies' system fields are kept (they say where the old copy is), and
        // the records sent are brand new ones in the private zone.
        #expect(list.serverRecordID?.zoneID == CloudSchema.zoneID)
        #expect(list.makeRecord().recordChangeTag == nil)
        #expect(list.makeRecord().recordID.zoneID == CloudSchema.privateZoneID)
        #expect(item.imageNeedsUpload)                       // a new record needs its photo
        #expect(store.recordID(forObjectID: item.id)?.zoneID == CloudSchema.privateZoneID)
    }

    @Test func otherDevicesKeepAListThatMovedEvenIfDeletionArrivesWithIt() throws {
        // This device has the list in the shared zone.
        let list = Wishlist(id: "list", name: "Secret")
        let item = WishItem(id: "ring", title: "Ring")
        context.insert(list)
        context.insert(item)
        item.wishlist = list
        list.needsUpload = false
        item.needsUpload = false

        // Another device made it private: one batch creates it in the private zone and
        // deletes it from the shared one.
        let movedList = Wishlist(id: "list", name: "Secret")
        movedList.isPrivate = true
        let movedItem = WishItem(id: "ring", title: "Ring")
        movedItem.wishlist = movedList
        store.apply(
            modifications: [movedList.makeRecord(), movedItem.makeRecord()],
            deletions: [
                (CloudSchema.recordID(for: "list"), CloudSchema.RecordType.wishlist),
                (CloudSchema.recordID(for: "ring"), CloudSchema.RecordType.item),
            ])
        try context.save()

        let survivor = try #require(lists().first)
        #expect(survivor.isPrivate)
        #expect(survivor.items.map(\.title) == ["Ring"])
    }

    @Test func pendingSavesForTheOldZoneAreDropped() {
        let list = Wishlist(id: "list", name: "Secret")
        list.isPrivate = true
        context.insert(list)
        #expect(store.makeRecord(for: CloudSchema.recordID(for: "list")) == nil)
        #expect(store.makeRecord(for: CloudSchema.recordID(for: "list", in: CloudSchema.privateZoneID)) != nil)
    }

    @Test func movingAGiftToAPrivateListMovesItsRecord() {
        let spy = RecorderSpy()
        let library = Library(context: context, sync: spy)
        let shared = library.createWishlist(named: "Shared")
        let secret = library.createWishlist(named: "Secret")
        library.setPrivate(secret, true)
        let item = library.addItem(ItemDraft(title: "Ring"), to: shared)
        spy.deleted = []

        library.move(item, to: secret)
        #expect(spy.deleted == [item.id])
        #expect(spy.deletedFromPrivate.isEmpty)
        #expect(item.zoneID == CloudSchema.privateZoneID)

        library.delete(item)
        #expect(spy.deletedFromPrivate == [item.id])
    }

    @Test func zoneDeletionOnlyClearsThatZonesLists() throws {
        let shared = Wishlist(name: "Shared")
        let secret = Wishlist(name: "Secret")
        secret.isPrivate = true
        context.insert(shared)
        context.insert(secret)
        store.deleteLists(inZone: CloudSchema.privateZoneID)
        try context.save()
        #expect(lists().map(\.name) == ["Shared"])
    }
}

struct ArchiveTests {
    let container = GiftedSchema.makeInMemoryContainer()
    var context: ModelContext { container.mainContext }

    @Test func archivingSyncsAndHidesTheListFromFriends() throws {
        let spy = RecorderSpy()
        let library = Library(context: context, sync: spy)
        let list = library.createWishlist(named: "Birthday 2026")
        library.setArchived(list, true)
        #expect(spy.saved.filter { $0 == list.id }.count == 2)
        // Archived lists move to the never-shared zone, like private ones.
        #expect(list.zoneID == CloudSchema.privateZoneID)
        #expect(spy.deleted == [list.id] && spy.deletedFromPrivate.isEmpty)

        let friendCopy = FriendWishlist(ownerName: "_me", recordName: list.id)
        friendCopy.apply(list.makeRecord())
        #expect(friendCopy.isArchived)

        let friend = Friend(ownerName: "_me", displayName: "Me")
        context.insert(friend)
        context.insert(friendCopy)
        friendCopy.friend = friend
        let gift = FriendItem(ownerName: "_me", recordName: "g")
        context.insert(gift)
        gift.wishlist = friendCopy
        #expect(friend.activeWishlists.isEmpty)
        #expect(!gift.isOnActiveList)
    }
}

struct UpcomingOccasionTests {
    let container = GiftedSchema.makeInMemoryContainer()
    var context: ModelContext { container.mainContext }

    @Test func loadsFriendsOccasionsButNotArchivedListsOrCirclesAboutMe() throws {
        let alice = Friend(ownerName: "_alice", displayName: "Alice")
        context.insert(alice)
        for (name, days, archived) in [("Birthday", 10, false), ("Old list", 5, true)] {
            let list = FriendWishlist(ownerName: "_alice", recordName: name, name: name)
            context.insert(list)
            list.friend = alice
            list.occasionDate = Calendar.current.date(byAdding: .day, value: days, to: .now)
            list.occasionRepeatsYearly = false
            list.isArchived = archived
        }
        let aboutMe = GiftCircle(zoneName: "Circle-x", zoneOwnerName: "_bob")
        context.insert(aboutMe)
        aboutMe.recipientOwnerName = "_me"
        aboutMe.recipientName = "Me"
        aboutMe.occasion = "Birthday"
        aboutMe.occasionDate = Calendar.current.date(byAdding: .day, value: 3, to: .now)
        try context.save()

        let occasions = UpcomingOccasions.load(from: context, me: "_me")
        #expect(occasions.map(\.title) == ["Alice\u{2019}s Birthday"])
    }
}

struct AddGiftIntentTests {
    @Test func textWithoutALinkIsRejected() async throws {
        let intent = AddGiftIntent()
        intent.input = "just some words"
        await #expect(throws: AddGiftError.self) {
            _ = try await intent.perform()
        }
    }
}
