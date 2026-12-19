//
//  AuditFixTests.swift
//  GiftedTests
//
//  Fixes from the December 2026 audit (Audit.md): zone moves racing between devices,
//  archived lists leaving the shared zone, prices, occasion days and identity.
//

import CloudKit
import Foundation
import SwiftData
import Testing
@testable import Gifted

private let shared = CloudSchema.zoneID
private let hidden = CloudSchema.privateZoneID

private func listRecord(_ id: String, in zone: CKRecordZone.ID, name: String = "List",
                        isPrivate: Bool? = nil, isArchived: Bool = false) -> CKRecord {
    let record = CKRecord(recordType: CloudSchema.RecordType.wishlist, recordID: CloudSchema.recordID(for: id, in: zone))
    record[CloudSchema.Field.name] = name
    record[CloudSchema.Field.isArchived] = isArchived
    if let isPrivate { record[CloudSchema.Field.isPrivate] = isPrivate }
    return record
}

private func itemRecord(_ id: String, in zone: CKRecordZone.ID, list: String, title: String = "Gift") -> CKRecord {
    let record = CKRecord(recordType: CloudSchema.RecordType.item, recordID: CloudSchema.recordID(for: id, in: zone))
    record[CloudSchema.Field.title] = title
    record[CloudSchema.Field.wishlist] = CKRecord.Reference(recordID: CloudSchema.recordID(for: list, in: zone),
                                                            action: .none)
    return record
}

struct ZoneMoveTests {
    let container = GiftedSchema.makeInMemoryContainer()
    var context: ModelContext { container.mainContext }
    var store: OwnRecordStore { OwnRecordStore(context: context) }

    private func lists() -> [Wishlist] { (try? context.fetch(FetchDescriptor<Wishlist>())) ?? [] }

    @Test func aMoveFromAnotherDeviceKeepsThisDevicesUnsentEdits() throws {
        // This device: the list synced to the shared zone, then renamed but not yet sent.
        let list = Wishlist(id: "list", name: "Renamed here")
        let item = WishItem(id: "ring", title: "Ring")
        context.insert(list)
        context.insert(item)
        item.wishlist = list
        list.cloudSystemFields = listRecord("list", in: shared).encodedSystemFields
        item.cloudSystemFields = itemRecord("ring", in: shared, list: "list").encodedSystemFields
        list.needsUpload = true
        item.needsUpload = false

        // Another device made it private: created in the private zone, deleted from the shared one.
        store.apply(
            modifications: [listRecord("list", in: hidden, name: "Old name", isPrivate: true),
                            itemRecord("ring", in: hidden, list: "list", title: "Ring")],
            deletions: [(CloudSchema.recordID(for: "list"), CloudSchema.RecordType.wishlist),
                        (CloudSchema.recordID(for: "ring"), CloudSchema.RecordType.item)])
        try context.save()

        let survivor = try #require(lists().first)
        #expect(survivor.isPrivate)
        #expect(survivor.name == "Renamed here")           // the unsent edit is kept...
        #expect(survivor.needsUpload)
        #expect(store.unsyncedRecordIDs() == [CloudSchema.recordID(for: "list", in: hidden)]) // ...and re-sent there
        #expect(survivor.items.map(\.title) == ["Ring"])
    }

    @Test func aGiftLeftInTheSharedZoneFollowsItsListToPrivate() throws {
        // This device made the list private, and that has synced.
        let list = Wishlist(id: "list", name: "Secret")
        list.isPrivate = true
        context.insert(list)
        list.cloudSystemFields = listRecord("list", in: hidden, isPrivate: true).encodedSystemFields
        list.needsUpload = false

        // Another device, not knowing, added a gift to it in the shared zone.
        let followUp = store.apply(modifications: [itemRecord("new", in: shared, list: "list")], deletions: [])
        try context.save()

        let gift = try #require(store.item(id: "new"))
        #expect(gift.wishlist?.id == "list")
        #expect(gift.zoneID == hidden)
        #expect(gift.needsUpload)
        #expect(followUp.strandedRecordIDs == [CloudSchema.recordID(for: "new", in: shared)])
    }

    @Test func listsArchivedBeforeArchivingWentPrivateAreMoved() throws {
        let followUp = store.apply(
            modifications: [listRecord("old", in: shared, isArchived: true),
                            itemRecord("gift", in: shared, list: "old")],
            deletions: [])
        try context.save()

        let list = try #require(store.wishlist(id: "old"))
        #expect(list.isArchived && !list.isPrivate)
        #expect(list.zoneID == hidden)
        #expect(Set(followUp.strandedRecordIDs) == [CloudSchema.recordID(for: "old", in: shared),
                                                    CloudSchema.recordID(for: "gift", in: shared)])
        #expect(Set(store.unsyncedRecordIDs()) == [CloudSchema.recordID(for: "old", in: hidden),
                                                   CloudSchema.recordID(for: "gift", in: hidden)])
    }

    @Test func aMoveThisDeviceIsMakingIsntUndoneByAStaleCopy() throws {
        // This device is making the list private (not yet sent)...
        let list = Wishlist(id: "list", name: "Secret")
        context.insert(list)
        list.cloudSystemFields = listRecord("list", in: shared).encodedSystemFields
        list.isPrivate = true
        list.needsUpload = true

        // ...when an older edit to the shared copy arrives.
        let followUp = store.apply(modifications: [listRecord("list", in: shared, name: "Other")], deletions: [])
        #expect(list.isPrivate)
        #expect(list.name == "Secret")
        #expect(followUp.strandedRecordIDs.isEmpty) // its own pending delete covers the old copy
    }

    @Test func togglingPrivateAndBackBeforeSyncingKeepsEdits() throws {
        let spy = RecorderSpy()
        let library = Library(context: context, sync: spy)
        let list = library.createWishlist(named: "Birthday")
        list.cloudSystemFields = list.makeRecord().encodedSystemFields
        list.needsUpload = false

        library.setPrivate(list, true)
        library.rename(list, to: "Birthday 2027")
        library.setPrivate(list, false)

        #expect(spy.deletedRecordIDs == [CloudSchema.recordID(for: list.id, in: shared),
                                         CloudSchema.recordID(for: list.id, in: hidden)])
        // Back where its server copy is, so the edit is an ordinary update that wins.
        #expect(list.serverRecordID?.zoneID == shared)
        #expect(store.resolveConflict(id: list.id, serverRecord: listRecord(list.id, in: shared, name: "Birthday")))
        #expect(list.name == "Birthday 2027")
    }

    @Test func anUnneededDefaultListIsDroppedAfterTheFirstFetch() throws {
        let library = Library(context: context, sync: nil)
        library.ensureDefaultWishlist()
        #expect(store.discardUnusedDefaultList() == nil) // the only list: keep it

        store.apply(modifications: [listRecord("real", in: shared, name: "Christmas")], deletions: [])
        #expect(store.discardUnusedDefaultList() == CloudSchema.recordID(for: AppConfig.defaultWishlistID))
        try context.save()
        #expect(lists().map(\.name) == ["Christmas"])
    }

    @Test func privacyIsReadFromTheRecordWithOldRecordsKnownByZone() {
        #expect(WishlistRecordFields(listRecord("a", in: hidden)).isPrivate)
        #expect(!WishlistRecordFields(listRecord("b", in: shared)).isPrivate)
        let archived = WishlistRecordFields(listRecord("c", in: hidden, isPrivate: false, isArchived: true))
        #expect(!archived.isPrivate && archived.isArchived)
    }

    @Test func aPhotoThatCantBeReadIsntTreatedAsRemoved() {
        let item = WishItem(id: "x", title: "Lamp", imageData: Data([9]))
        context.insert(item)
        let record = itemRecord("x", in: shared, list: "l")
        record[CloudSchema.Field.image] = CKAsset(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString).jpg"))
        item.apply(record)
        #expect(item.imageData == Data([9]))

        record[CloudSchema.Field.image] = nil
        item.apply(record)
        #expect(item.imageData == nil)
    }
}

struct PriceFixTests {
    @Test func numericJSONLDPricesAreRead() {
        let html = #"<script type="application/ld+json">{"@type":"Product","offers":{"price": 19.99, "priceCurrency":"USD"}}</script>"#
        let metadata = PageMetadataParser.parse(html: html, baseURL: URL(string: "https://shop.example")!)
        #expect(metadata.price == Decimal(string: "19.99"))
        #expect(metadata.currencyCode == "USD")
    }

    @Test(arguments: [
        ("$1,299.00 - $1,499.00", Decimal(1299)),
        ("19.99,", Decimal(string: "19.99")!),
        ("1 299", Decimal(1299)),
        ("From $25", Decimal(25)),
    ])
    func onlyTheFirstNumberCounts(text: String, expected: Decimal) {
        #expect(PriceParser.parse(text) == expected)
    }
}

struct OccasionDayTests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    @Test func anOccasionIsTheSameDayInEveryTimeZone() throws {
        let sydney = calendar("Australia/Sydney")
        let picked = try #require(sydney.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 8)))
        let stored = OccasionDay.stored(picked, calendar: sydney)

        for zone in ["Europe/London", "America/Los_Angeles", "Pacific/Auckland", "Australia/Sydney"] {
            let local = calendar(zone)
            let day = local.dateComponents([.year, .month, .day], from: OccasionDay.local(stored, calendar: local))
            #expect(day == DateComponents(year: 2027, month: 3, day: 14), "in \(zone)")
        }
    }

    @Test func datesSavedBeforeThisAreReadAsBefore() throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(OccasionDay.local(old) == old)
    }

    @Test func leapDayBirthdaysFallOnThe28thInOtherYears() throws {
        let utc = calendar("UTC")
        let birthday = OccasionDay.stored(try #require(utc.date(from: DateComponents(year: 2004, month: 2, day: 29))),
                                          calendar: utc)
        let now = try #require(utc.date(from: DateComponents(year: 2027, month: 1, day: 10)))
        let next = try #require(Occasion.nextDate(from: birthday, repeatsYearly: true, now: now, calendar: utc))
        #expect(utc.dateComponents([.month, .day], from: next) == DateComponents(month: 2, day: 28))
    }
}

struct IdentityTests {
    @Test func resettingForgetsAndAnnouncesTheChange() throws {
        let defaults = try #require(UserDefaults(suiteName: "IdentityTests-\(UUID().uuidString)"))
        let identity = CloudIdentity(defaults: defaults, userRecordName: "_old")
        var changes: [String?] = []
        identity.onChange = { changes.append($0) }

        identity.reset()
        #expect(identity.userRecordName == nil)
        #expect(changes == [nil])
        identity.reset()
        #expect(changes == [nil]) // only real changes are announced
    }
}

/// Patterns taken from a CloudKit app proven on devices: a failed zone can sit inside
/// a call that didn't throw, so each zone's own result decides.
struct CloudConfirmTests {
    let zone = CKRecordZone.ID(zoneName: "Wishlists", ownerName: CKCurrentUserDefaultName)
    let other = CKRecordZone.ID(zoneName: "Circle-1", ownerName: CKCurrentUserDefaultName)

    @Test func aZoneThatFailedInsideTheResultIsAnError() {
        let results: [CKRecordZone.ID: Result<Void, Error>] = [
            zone: .success(()), other: .failure(CKError(.networkFailure)),
        ]
        #expect(throws: CKError.self) { try CloudConfirm.zonesDeleted(results, [zone, other]) }
    }

    @Test func aZoneAlreadyGoneCountsAsDeleted() throws {
        let results: [CKRecordZone.ID: Result<Void, Error>] = [
            zone: .failure(CKError(.zoneNotFound)), other: .failure(CKError(.userDeletedZone)),
        ]
        try CloudConfirm.zonesDeleted(results, [zone, other])
    }

    @Test func aZoneMissingFromTheResultIsUnconfirmed() {
        let saved: [CKRecordZone.ID: Result<CKRecordZone, Error>] = [:]
        #expect(throws: CKError.self) { try CloudConfirm.zonesSaved(saved, [zone]) }
        let deleted: [CKRecordZone.ID: Result<Void, Error>] = [zone: .success(())]
        #expect(throws: CKError.self) { try CloudConfirm.zonesDeleted(deleted, [zone, other]) }
    }

    @Test func savedZonesPass() throws {
        let saved: [CKRecordZone.ID: Result<CKRecordZone, Error>] = [zone: .success(CKRecordZone(zoneID: zone))]
        try CloudConfirm.zonesSaved(saved, [zone])
    }
}
