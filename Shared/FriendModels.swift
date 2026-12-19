//
//  FriendModels.swift
//  Gifted
//
//  Read-only local copies of wishlists that friends have shared with this user.
//  They live apart from the user's own models because record names are only unique
//  within one person's zone (everyone has a "default-wishlist"), so every friend
//  record is keyed by "<zone owner>/<record name>".
//

import Foundation
import SwiftData

@Model
final class Friend {
    /// The owner name of the friend's shared zone; stable for the life of the share.
    @Attribute(.unique) var ownerName: String
    var displayName: String
    var joinedAt: Date

    @Relationship(deleteRule: .cascade, inverse: \FriendWishlist.friend)
    var wishlists: [FriendWishlist] = []

    @Relationship(deleteRule: .cascade, inverse: \FriendItem.friend)
    var items: [FriendItem] = []

    init(ownerName: String, displayName: String, joinedAt: Date = .now) {
        self.ownerName = ownerName
        self.displayName = displayName
        self.joinedAt = joinedAt
    }
}

@Model
final class FriendWishlist {
    @Attribute(.unique) var key: String
    var recordName: String
    var name: String
    var createdAt: Date
    var occasionDate: Date?
    var occasionRepeatsYearly: Bool = true
    var isArchived: Bool = false
    var friend: Friend?

    @Relationship(deleteRule: .cascade, inverse: \FriendItem.wishlist)
    var items: [FriendItem] = []

    init(ownerName: String, recordName: String, name: String = "", createdAt: Date = .now) {
        self.key = FriendKey.make(ownerName: ownerName, recordName: recordName)
        self.recordName = recordName
        self.name = name
        self.createdAt = createdAt
    }
}

@Model
final class FriendItem {
    @Attribute(.unique) var key: String
    var recordName: String
    var title: String
    var price: Decimal?
    var currencyCode: String
    var link: URL?
    var notes: String
    @Attribute(.externalStorage) var imageData: Data?
    var createdAt: Date
    var isMostWanted: Bool = false
    var quantity: Int = 1
    var isReceived: Bool = false
    var friend: Friend?
    var wishlist: FriendWishlist?

    init(ownerName: String, recordName: String) {
        self.key = FriendKey.make(ownerName: ownerName, recordName: recordName)
        self.recordName = recordName
        self.title = ""
        self.currencyCode = "AUD"
        self.notes = ""
        self.createdAt = .now
    }
}

nonisolated enum FriendKey {
    static func make(ownerName: String, recordName: String) -> String {
        "\(ownerName)/\(recordName)"
    }
}

// MARK: - Display

/// Anything shown as a gift card or detail page: the user's own items and friends'.
nonisolated protocol GiftPresentable {
    var title: String { get }
    var price: Decimal? { get }
    var currencyCode: String { get }
    var link: URL? { get }
    var notes: String { get }
    var imageData: Data? { get }
    var isMostWanted: Bool { get }
    var quantity: Int { get }
    var isReceived: Bool { get }
}

extension GiftPresentable {
    var formattedPrice: String? {
        price.map { $0.formatted(.currency(code: currencyCode)) }
    }
}

extension WishItem: GiftPresentable {}
extension FriendItem: GiftPresentable {}

// MARK: - Occasions

/// An occasion is a calendar day, not a moment: 14 March is 14 March for friends in any
/// time zone. It's stored as midday UTC on that day and turned back into the same day in
/// the viewer's own calendar. Dates saved before this (any other time of day) are read
/// as moments, as they were then.
nonisolated enum OccasionDay {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// The day `date` falls on in `calendar`, in its stored form.
    static func stored(_ date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return utc.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)) ?? date
    }

    /// The stored day as midday on that day in `calendar`.
    static func local(_ stored: Date, calendar: Calendar = .current) -> Date {
        let parts = utc.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: stored)
        guard parts.hour == 12, parts.minute == 0, parts.second == 0, (parts.nanosecond ?? 0) < 1_000_000 else {
            return stored
        }
        return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12))
            ?? stored
    }
}

/// A list's occasion date. Birthdays and Christmas come round every year, so by default
/// only the day and month matter and the countdown is always to the next one.
nonisolated enum Occasion {
    /// `date` is an occasion as stored (see `OccasionDay`).
    static func nextDate(from date: Date, repeatsYearly: Bool, now: Date = .now,
                         calendar: Calendar = .current) -> Date? {
        let date = OccasionDay.local(date, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        guard repeatsYearly else {
            let day = calendar.startOfDay(for: date)
            return day >= today ? day : nil
        }
        let parts = calendar.dateComponents([.month, .day], from: date)
        // Search from just before today so an occasion that's today counts as today.
        // A 29 February birthday falls on the 28th in other years.
        return calendar.nextDate(after: today.addingTimeInterval(-1), matching: parts,
                                 matchingPolicy: .previousTimePreservingSmallerComponents)
            .map { calendar.startOfDay(for: $0) }
    }

    static func daysUntil(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// "today", "tomorrow", "in 5 days", "in 3 weeks", "in 4 months".
    static func countdown(to date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = daysUntil(date, now: now, calendar: calendar)
        switch days {
        case ..<0: return "passed"
        case 0: return "today"
        case 1: return "tomorrow"
        case 2..<14: return "in \(days) days"
        case 14..<60: return "in \(days / 7) weeks"
        default: return "in \(days / 30) months"
        }
    }
}

extension Wishlist {
    var nextOccasion: Date? {
        occasionDate.flatMap { Occasion.nextDate(from: $0, repeatsYearly: occasionRepeatsYearly) }
    }
}

extension Friend {
    /// The lists to show: archived ones are done with.
    var activeWishlists: [FriendWishlist] { wishlists.filter { !$0.isArchived } }
}

extension FriendItem {
    /// False for gifts on a list the friend has archived.
    var isOnActiveList: Bool { wishlist?.isArchived != true }
}

extension FriendWishlist {
    var nextOccasion: Date? {
        occasionDate.flatMap { Occasion.nextDate(from: $0, repeatsYearly: occasionRepeatsYearly) }
    }
}
