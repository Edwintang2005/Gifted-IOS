//
//  Phase4Tests.swift
//  GiftedTests
//
//  Occasions, new item fields, notification events, wording and reminder planning.
//

import CloudKit
import Foundation
import SwiftData
import Testing
@testable import Gifted

private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
    return calendar
}

private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

// MARK: - Occasions

struct OccasionTests {
    @Test func yearlyOccasionsRollOverToNextYear() {
        let birthday = day(1990, 3, 10)
        #expect(Occasion.nextDate(from: birthday, repeatsYearly: true, now: day(2027, 1, 5), calendar: calendar)
                == calendar.startOfDay(for: day(2027, 3, 10)))
        #expect(Occasion.nextDate(from: birthday, repeatsYearly: true, now: day(2027, 3, 11), calendar: calendar)
                == calendar.startOfDay(for: day(2028, 3, 10)))
    }

    @Test func occasionTodayCountsAsToday() {
        let next = Occasion.nextDate(from: day(1990, 3, 10), repeatsYearly: true,
                                     now: day(2027, 3, 10, hour: 18), calendar: calendar)
        #expect(next.map { Occasion.daysUntil($0, now: day(2027, 3, 10, hour: 18), calendar: calendar) } == 0)
    }

    @Test func oneOffOccasionsExpire() {
        let wedding = day(2027, 6, 1)
        #expect(Occasion.nextDate(from: wedding, repeatsYearly: false, now: day(2027, 5, 1), calendar: calendar) != nil)
        #expect(Occasion.nextDate(from: wedding, repeatsYearly: false, now: day(2027, 6, 2), calendar: calendar) == nil)
    }

    @Test func leapDayBirthdaysStillComeRound() {
        let next = Occasion.nextDate(from: day(2000, 2, 29), repeatsYearly: true, now: day(2027, 1, 1), calendar: calendar)
        #expect(next != nil)
    }

    @Test(arguments: [(0, "today"), (1, "tomorrow"), (5, "in 5 days"), (21, "in 3 weeks"), (90, "in 3 months")])
    func countdownWording(days: Int, expected: String) {
        let now = day(2027, 1, 1)
        let target = calendar.date(byAdding: .day, value: days, to: now)!
        #expect(Occasion.countdown(to: target, now: now, calendar: calendar) == expected)
    }
}

// MARK: - New fields

struct NewFieldMappingTests {
    let container = GiftedSchema.makeInMemoryContainer()

    @Test func itemFieldsRoundTrip() {
        let item = WishItem(title: "Socks")
        item.isMostWanted = true
        item.quantity = 3
        item.isReceived = true
        let copy = WishItem(id: item.id, title: "")
        copy.apply(item.makeRecord())
        #expect(copy.isMostWanted && copy.quantity == 3 && copy.isReceived)
    }

    @Test func recordsFromBeforeTheseFieldsGetDefaults() {
        let old = CKRecord(recordType: CloudSchema.RecordType.item, recordID: CloudSchema.recordID(for: "x"))
        old[CloudSchema.Field.title] = "Old gift"
        let fields = ItemRecordFields(old)
        #expect(!fields.isMostWanted && fields.quantity == 1 && !fields.isReceived)

        let oldList = CKRecord(recordType: CloudSchema.RecordType.wishlist, recordID: CloudSchema.recordID(for: "l"))
        #expect(WishlistRecordFields(oldList).occasionDate == nil)
        #expect(WishlistRecordFields(oldList).occasionRepeatsYearly)
    }

    @Test func occasionRoundTripsToFriends() {
        let list = Wishlist(name: "Birthday")
        list.occasionDate = day(1990, 3, 10)
        list.occasionRepeatsYearly = false
        let friendCopy = FriendWishlist(ownerName: "_a", recordName: list.id)
        friendCopy.apply(list.makeRecord())
        #expect(friendCopy.occasionDate == list.occasionDate)
        #expect(!friendCopy.occasionRepeatsYearly)
    }

    @Test func libraryQueuesReceivedAndOccasionChanges() {
        let spy = RecorderSpy()
        let library = Library(context: container.mainContext, sync: spy)
        let list = library.ensureDefaultWishlist()
        let item = library.addItem(ItemDraft(title: "Kite", isMostWanted: true, quantity: 2), to: list)
        #expect(item.isMostWanted && item.quantity == 2)

        library.setReceived(item, true)
        library.setOccasion(of: list, date: day(2027, 12, 25), repeatsYearly: true)
        #expect(item.isReceived)
        #expect(list.occasionDate != nil)
        #expect(spy.saved.filter { $0 == item.id }.count == 2)
        #expect(spy.saved.filter { $0 == list.id }.count == 2)
    }
}

// MARK: - Events

struct NotificationEventTests {
    let container = GiftedSchema.makeInMemoryContainer()
    var context: ModelContext { container.mainContext }

    private func zone(_ owner: String) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: CloudSchema.zoneID.zoneName, ownerName: owner)
    }

    private func item(_ name: String, owner: String, created: Date, received: Bool = false) -> CKRecord {
        let record = CKRecord(recordType: CloudSchema.RecordType.item,
                              recordID: CKRecord.ID(recordName: name, zoneID: zone(owner)))
        record[CloudSchema.Field.title] = name
        record[CloudSchema.Field.createdAt] = created
        record[CloudSchema.Field.isReceived] = received
        return record
    }

    @Test func newGiftsFromAnExistingFriendAreNews() throws {
        let joined = Date.now.addingTimeInterval(-86_400)
        context.insert(Friend(ownerName: "_alice", displayName: "Alice", joinedAt: joined))
        let collector = GiftEventCollector()
        var store = FriendStore(context: context)
        store.events = collector
        store.apply(modifications: [
            item("Kite", owner: "_alice", created: .now),
            item("Old scarf", owner: "_alice", created: joined.addingTimeInterval(-60)),  // before following
            item("Hat", owner: "_alice", created: .now, received: true),                  // already received
            item("Book", owner: "_bob", created: .now),                                    // brand-new friend
        ], deletions: [])

        #expect(collector.events == [.friendAddedGifts(ownerName: "_alice", friendName: "Alice", titles: ["Kite"])])
    }

    @Test func joiningACircleIsQuietButLaterClaimsAreNews() throws {
        let circleZone = CKRecordZone.ID(zoneName: "Circle-1", ownerName: "_bob")
        let collector = GiftEventCollector()
        var store = CircleStore(context: context, myUserRecordName: "_me")
        store.events = collector
        let gift = GiftSnapshot(itemRecordName: "kite", title: "Kite", price: 50, currencyCode: "AUD")
        let circle = CircleRecordBuilder.circle(zoneID: circleZone, recipientOwnerName: "_alice", recipientName: "Alice",
                                                occasion: "Birthday", occasionDate: nil,
                                                organiserID: "_bob", organiserName: "Bob")

        // Joining: the circle and its existing claims arrive together.
        store.apply(modifications: [circle,
            CircleRecordBuilder.claim(zoneID: circleZone, gift: gift, mode: .solo, memberID: "_bob", memberName: "Bob"),
        ], deletions: [])
        #expect(collector.events.isEmpty)

        // Later: Carol starts a split, then it's fully pledged; my own claim isn't news.
        let book = GiftSnapshot(itemRecordName: "book", title: "Book", price: 40, currencyCode: "AUD")
        store.apply(modifications: [
            CircleRecordBuilder.claim(zoneID: circleZone, gift: book, mode: .split, memberID: "_carol", memberName: "Carol", claimID: ""),
            CircleRecordBuilder.contribution(zoneID: circleZone, itemRecordName: "book", claimID: "", amount: 10,
                                             currencyCode: "AUD", memberID: "_carol", memberName: "Carol"),
            CircleRecordBuilder.claim(zoneID: circleZone,
                                      gift: GiftSnapshot(itemRecordName: "hat", title: "Hat", price: 20, currencyCode: "AUD"),
                                      mode: .solo, memberID: "_me", memberName: "Me"),
        ], deletions: [])
        store.apply(modifications: [
            CircleRecordBuilder.contribution(zoneID: circleZone, itemRecordName: "book", claimID: "", amount: 30,
                                             currencyCode: "AUD", memberID: "_bob", memberName: "Bob"),
        ], deletions: [])

        #expect(collector.events == [
            .circleClaim(circleKey: circleZone.circleKey, circleTitle: "Alice\u{2019}s Birthday",
                         memberName: "Carol", itemTitle: "Book", isSplit: true),
            .splitFullyPledged(circleKey: circleZone.circleKey, circleTitle: "Alice\u{2019}s Birthday", itemTitle: "Book"),
        ])
    }

    @Test func circlesAboutMeRaiseNoEvents() {
        let circleZone = CKRecordZone.ID(zoneName: "Circle-2", ownerName: "_bob")
        let collector = GiftEventCollector()
        var store = CircleStore(context: context, myUserRecordName: "_me")
        store.events = collector
        let gift = GiftSnapshot(itemRecordName: "kite", title: "Kite", price: 50, currencyCode: "AUD")
        store.apply(modifications: [
            CircleRecordBuilder.circle(zoneID: circleZone, recipientOwnerName: "_me", recipientName: "Me",
                                       occasion: "Birthday", occasionDate: nil, organiserID: "_bob", organiserName: "Bob"),
        ], deletions: [])
        store.apply(modifications: [
            CircleRecordBuilder.claim(zoneID: circleZone, gift: gift, mode: .solo, memberID: "_bob", memberName: "Bob"),
        ], deletions: [])
        #expect(collector.events.isEmpty)
    }
}

// MARK: - Wording and reminders

struct NotificationWordingTests {
    @Test func friendGiftsAreSummarised() {
        let message = NotificationMessage(.friendAddedGifts(ownerName: "_a", friendName: "Alice",
                                                            titles: ["Kite", "Hat", "Book", "Scarf"]))
        #expect(message.kind == .friendGifts)
        #expect(message.title == "Alice added 4 gifts")
        #expect(message.body.hasSuffix("and more"))
        #expect(message.identifier == "friend-_a")
    }

    @Test func circleMessagesNeverNameTheRecipientAsTheReader() {
        let message = NotificationMessage(.circleClaim(circleKey: "k", circleTitle: "Alice\u{2019}s Birthday",
                                                       memberName: "Carol", itemTitle: "Kite", isSplit: false))
        #expect(message.kind == .circleActivity)
        #expect(message.body == "Carol is getting Kite.")
    }
}

struct OccasionReminderTests {
    let now = day(2027, 1, 1)

    @Test func remindsTwoWeeksAndTwoDaysBeforeAtNine() {
        let reminders = OccasionReminders.plan(
            lists: [.init(id: "l", recipientOwnerName: "_a", title: "Alice\u{2019}s Birthday",
                          date: day(2027, 3, 10), claimedCount: nil)],
            circles: [], now: now, calendar: calendar)
        #expect(reminders.map(\.title) == ["Alice\u{2019}s Birthday is in 2 weeks", "Alice\u{2019}s Birthday is in 2 days"])
        #expect(calendar.component(.hour, from: reminders[0].fireDate) == 9)
        #expect(Occasion.daysUntil(day(2027, 3, 10), now: reminders[0].fireDate, calendar: calendar) == 14)
    }

    @Test func aCircleReplacesTheSameDaysListReminder() {
        let reminders = OccasionReminders.plan(
            lists: [.init(id: "l", recipientOwnerName: "_a", title: "Alice\u{2019}s Birthday",
                          date: day(2027, 3, 10), claimedCount: nil)],
            circles: [.init(id: "c", recipientOwnerName: "_a", title: "Alice\u{2019}s Birthday",
                            date: day(2027, 3, 10, hour: 9), claimedCount: 0)],
            now: now, calendar: calendar)
        #expect(reminders.count == 2)
        #expect(reminders.allSatisfy { $0.body == "Nothing's been claimed in your gift circle yet." })
    }

    @Test func pastReminderTimesAreSkipped() {
        let reminders = OccasionReminders.plan(
            lists: [.init(id: "l", recipientOwnerName: "_a", title: "Soon", date: day(2027, 1, 5), claimedCount: nil)],
            circles: [], now: now, calendar: calendar)
        #expect(reminders.map(\.title) == ["Soon is in 2 days"])
    }
}
