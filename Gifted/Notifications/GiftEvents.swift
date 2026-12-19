//
//  GiftEvents.swift
//  Gifted
//
//  Changes from other people worth telling the user about, reported by FriendStore and
//  CircleStore as they apply fetched records, then turned into notifications by Notifier.
//

import Foundation

enum GiftEvent: Equatable {
    /// A friend added gifts to their wishlists.
    case friendAddedGifts(ownerName: String, friendName: String, titles: [String])
    /// Someone else claimed a gift, or started a split, in one of the user's circles.
    case circleClaim(circleKey: String, circleTitle: String, memberName: String, itemTitle: String, isSplit: Bool)
    /// A split's pledges reached the gift's price.
    case splitFullyPledged(circleKey: String, circleTitle: String, itemTitle: String)
    /// Someone joined one of the user's circles.
    case circleMemberJoined(circleKey: String, circleTitle: String, memberName: String)
}

/// Collects events during one batch of fetched changes.
final class GiftEventCollector {
    private(set) var events: [GiftEvent] = []

    func add(_ event: GiftEvent) {
        events.append(event)
    }
}

extension GiftCircle {
    /// "Sam Lee’s Birthday"
    var title: String { "\(recipientName)\u{2019}s \(occasion)" }
}
