//
//  UpcomingOccasions.swift
//  Gifted
//
//  Friends' upcoming occasions, from their dated wishlists and from the gift circles the
//  user is in. Used by occasion reminders in the app and by the widget, so both agree.
//

import Foundation
import SwiftData

nonisolated struct UpcomingOccasion: Equatable, Identifiable {
    var id: String
    var recipientOwnerName: String
    /// "Sam Lee’s Birthday"
    var title: String
    var date: Date
    /// Set for circles: how many gifts have been claimed so far.
    var claimedCount: Int?
}

nonisolated enum UpcomingOccasions {
    /// Combines friends' list occasions with circles, soonest first. A circle and the
    /// friend's own list for the same day are one occasion; the circle knows more (what's
    /// been claimed), so it wins.
    static func merge(lists: [UpcomingOccasion], circles: [UpcomingOccasion],
                      calendar: Calendar = .current) -> [UpcomingOccasion] {
        func day(_ occasion: UpcomingOccasion) -> String {
            "\(occasion.recipientOwnerName)|\(calendar.startOfDay(for: occasion.date))"
        }
        let circleDays = Set(circles.map(day))
        return (circles + lists.filter { !circleDays.contains(day($0)) }).sorted { $0.date < $1.date }
    }

    /// Reads friends' occasions from the store. `me` hides any circle about the user.
    static func load(from context: ModelContext, me: String?, now: Date = .now) -> [UpcomingOccasion] {
        let lists = ((try? context.fetch(FetchDescriptor<FriendWishlist>())) ?? []).compactMap { list -> UpcomingOccasion? in
            guard !list.isArchived, let date = list.nextOccasion, let friend = list.friend else { return nil }
            return UpcomingOccasion(id: list.key, recipientOwnerName: friend.ownerName,
                                    title: "\(friend.displayName)\u{2019}s \(list.name)", date: date, claimedCount: nil)
        }
        let circles = ((try? context.fetch(FetchDescriptor<GiftCircle>())) ?? []).compactMap { circle -> UpcomingOccasion? in
            guard !circle.isPlaceholder, circle.recipientOwnerName != me,
                  let date = circle.occasionDate, Occasion.daysUntil(date, now: now) >= 0
            else { return nil }
            return UpcomingOccasion(id: circle.key, recipientOwnerName: circle.recipientOwnerName,
                                    title: circle.title, date: date, claimedCount: circle.claims.count)
        }
        return merge(lists: lists, circles: circles)
    }
}

extension GiftCircle {
    /// "Sam Lee’s Birthday"
    var title: String { "\(recipientName)\u{2019}s \(occasion)" }
}
