//
//  Models.swift
//  Gifted
//
//  Local SwiftData models. Each model maps 1:1 to a CloudKit record whose record name
//  is the model's `id`. See Gifted/Sync for the mapping and sync logic.
//

import Foundation
import SwiftData

@Model
final class Wishlist {
    @Attribute(.unique) var id: String
    var name: String
    var createdAt: Date
    /// The occasion this list is for, e.g. a birthday. See `Occasion` for how it repeats.
    var occasionDate: Date?
    var occasionRepeatsYearly: Bool = true
    /// Private lists live in an iCloud zone that's never shared, so friends can't see them.
    var isPrivate: Bool = false
    /// Done with, e.g. after the occasion. Tucked away in the list menu and, like a private
    /// list, kept in the never-shared zone so friends can't see it.
    var isArchived: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \WishItem.wishlist)
    var items: [WishItem] = []

    // MARK: Sync bookkeeping
    /// Archived CKRecord system fields (record ID, change tag) from the last successful sync.
    var cloudSystemFields: Data?
    /// True when local changes haven't been confirmed as saved to iCloud yet.
    var needsUpload: Bool = true

    init(id: String = UUID().uuidString, name: String, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

extension Wishlist {
    /// Private and archived lists are both kept out of the zone friends can read.
    var isHiddenFromFriends: Bool { isPrivate || isArchived }
}

@Model
final class WishItem {
    @Attribute(.unique) var id: String
    var title: String
    var price: Decimal?
    var currencyCode: String
    var link: URL?
    var notes: String
    @Attribute(.externalStorage) var imageData: Data?
    var createdAt: Date
    var isMostWanted: Bool = false
    var quantity: Int = 1
    /// Already received, e.g. bought by someone outside Gifted. Friends see it so they don't buy it again.
    var isReceived: Bool = false
    var wishlist: Wishlist?

    // MARK: Sync bookkeeping
    var cloudSystemFields: Data?
    var needsUpload: Bool = true
    /// Images are only re-uploaded when they change, not on every edit.
    var imageNeedsUpload: Bool = false

    init(
        id: String = UUID().uuidString,
        title: String,
        price: Decimal? = nil,
        currencyCode: String = Locale.current.currency?.identifier ?? "AUD",
        link: URL? = nil,
        notes: String = "",
        imageData: Data? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.price = price
        self.currencyCode = currencyCode
        self.link = link
        self.notes = notes
        self.imageData = imageData
        self.imageNeedsUpload = imageData != nil
        self.createdAt = createdAt
    }
}

nonisolated enum GiftedSchema {
    static let models: [any PersistentModel.Type] = [
        Wishlist.self, WishItem.self,
        Friend.self, FriendWishlist.self, FriendItem.self,
        GiftCircle.self, CircleClaim.self, CircleContribution.self,
    ]

    /// The on-disk store in the app group container, readable by the share extension.
    static func makeContainer(readOnly: Bool = false) throws -> ModelContainer {
        try FileManager.default.createDirectory(
            at: AppConfig.sharedContainerURL, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(
            schema: Schema(models),
            url: AppConfig.storeURL,
            allowsSave: !readOnly,
            cloudKitDatabase: .none // Sync is handled by SyncManager, not SwiftData.
        )
        return try ModelContainer(for: Schema(models), configurations: configuration)
    }

    static func makeInMemoryContainer() -> ModelContainer {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try! ModelContainer(for: Schema(models), configurations: configuration)
    }
}
