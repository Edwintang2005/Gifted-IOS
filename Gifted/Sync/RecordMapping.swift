//
//  RecordMapping.swift
//  Gifted
//
//  Converts between SwiftData models and CloudKit records. A user's wishlists live in
//  two custom zones in their private database: "Wishlists", shared with friends as a
//  whole via a zone-wide CKShare, and "PrivateWishlists" for private and archived lists.
//

import CloudKit
import Foundation

nonisolated enum CloudSchema {
    /// All of the user's shared lists; friends get read access to the whole zone.
    static let zoneID = CKRecordZone.ID(zoneName: "Wishlists")
    /// Private and archived lists. This zone is never shared.
    static let privateZoneID = CKRecordZone.ID(zoneName: "PrivateWishlists")

    enum RecordType {
        static let wishlist = "Wishlist"
        static let item = "WishItem"
    }

    enum Field {
        static let name = "name"
        static let createdAt = "createdAt"
        static let title = "title"
        static let price = "price"
        static let currencyCode = "currencyCode"
        static let link = "link"
        static let notes = "notes"
        static let image = "image"
        static let wishlist = "wishlist"
        static let occasionDate = "occasionDate"
        static let occasionRepeatsYearly = "occasionRepeatsYearly"
        static let isMostWanted = "isMostWanted"
        static let quantity = "quantity"
        static let isReceived = "isReceived"
        static let isArchived = "isArchived"
        static let isPrivate = "isPrivate"
    }

    static func recordID(for id: String, in zone: CKRecordZone.ID = zoneID) -> CKRecord.ID {
        CKRecord.ID(recordName: id, zoneID: zone)
    }

    static func zoneID(isPrivate: Bool) -> CKRecordZone.ID {
        isPrivate ? privateZoneID : zoneID
    }
}

// MARK: - System fields

nonisolated extension CKRecord {
    /// The record's metadata (ID, change tag, etc.) without its values; enough to
    /// tell the server which version of the record a later save is based on.
    var encodedSystemFields: Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    /// The ID of the record whose system fields these are.
    static func recordID(fromSystemFields data: Data?) -> CKRecord.ID? {
        data.flatMap(fromSystemFields)?.recordID
    }

    static func fromSystemFields(_ data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}

/// Starts from the last-known server record when there is one, so saves carry the
/// right change tag; otherwise creates a brand-new record. A list that has moved zones
/// (made private or shared) starts fresh in its new zone.
private nonisolated func baseRecord(type: String, id: String, zone: CKRecordZone.ID, systemFields: Data?) -> CKRecord {
    if let systemFields, let record = CKRecord.fromSystemFields(systemFields), record.recordID.zoneID == zone {
        return record
    }
    return CKRecord(recordType: type, recordID: CloudSchema.recordID(for: id, in: zone))
}

// MARK: - Wishlist

extension Wishlist {
    /// The zone the list belongs in now. Its last-synced copy may still be elsewhere
    /// (see `serverRecordID`) until a move between zones has been sent.
    var zoneID: CKRecordZone.ID { CloudSchema.zoneID(isPrivate: isHiddenFromFriends) }
    var recordID: CKRecord.ID { CloudSchema.recordID(for: id, in: zoneID) }
    /// Where the server's copy is, as of the last sync; nil if it has never synced.
    var serverRecordID: CKRecord.ID? { CKRecord.recordID(fromSystemFields: cloudSystemFields) }

    func makeRecord() -> CKRecord {
        let record = baseRecord(type: CloudSchema.RecordType.wishlist, id: id, zone: zoneID,
                                systemFields: cloudSystemFields)
        record[CloudSchema.Field.name] = name
        record[CloudSchema.Field.isArchived] = isArchived
        record[CloudSchema.Field.isPrivate] = isPrivate
        record[CloudSchema.Field.createdAt] = createdAt
        record[CloudSchema.Field.occasionDate] = occasionDate
        record[CloudSchema.Field.occasionRepeatsYearly] = occasionRepeatsYearly
        return record
    }

    func apply(_ record: CKRecord) {
        let fields = WishlistRecordFields(record)
        name = fields.name ?? name
        createdAt = fields.createdAt ?? createdAt
        occasionDate = fields.occasionDate
        occasionRepeatsYearly = fields.occasionRepeatsYearly
        applyVisibility(record)
    }

    /// Takes private and archived from a record: together they decide the list's zone.
    func applyVisibility(_ record: CKRecord) {
        let fields = WishlistRecordFields(record)
        isArchived = fields.isArchived
        isPrivate = fields.isPrivate
    }
}

// MARK: - WishItem

extension WishItem {
    /// Only sets the image when it has changed: keys left unset on a record are left
    /// untouched on the server, so unchanged images aren't re-uploaded on every edit.
    /// An item lives in the same zone as its list.
    var zoneID: CKRecordZone.ID { wishlist?.zoneID ?? CloudSchema.zoneID }
    var recordID: CKRecord.ID { CloudSchema.recordID(for: id, in: zoneID) }
    /// Where the server's copy is, as of the last sync; nil if it has never synced.
    var serverRecordID: CKRecord.ID? { CKRecord.recordID(fromSystemFields: cloudSystemFields) }

    func makeRecord(imageFileDirectory: URL = FileManager.default.temporaryDirectory) -> CKRecord {
        let record = baseRecord(type: CloudSchema.RecordType.item, id: id, zone: zoneID,
                                systemFields: cloudSystemFields)
        record[CloudSchema.Field.title] = title
        // CloudKit has no decimal type; a string keeps prices exact.
        record[CloudSchema.Field.price] = price.map { "\($0)" }
        record[CloudSchema.Field.currencyCode] = currencyCode
        record[CloudSchema.Field.link] = link?.absoluteString
        record[CloudSchema.Field.notes] = notes
        record[CloudSchema.Field.createdAt] = createdAt
        record[CloudSchema.Field.isMostWanted] = isMostWanted
        record[CloudSchema.Field.quantity] = quantity
        record[CloudSchema.Field.isReceived] = isReceived
        record[CloudSchema.Field.wishlist] = wishlist.map {
            CKRecord.Reference(recordID: $0.recordID, action: .none)
        }

        if imageNeedsUpload {
            if let imageData {
                let fileURL = imageFileDirectory.appending(path: "upload-\(id).jpg")
                if (try? imageData.write(to: fileURL, options: .atomic)) != nil {
                    record[CloudSchema.Field.image] = CKAsset(fileURL: fileURL)
                }
            } else {
                record[CloudSchema.Field.image] = nil
            }
        }
        return record
    }

    func apply(_ record: CKRecord) {
        let fields = ItemRecordFields(record)
        title = fields.title ?? title
        price = fields.price
        currencyCode = fields.currencyCode ?? currencyCode
        link = fields.link
        notes = fields.notes
        createdAt = fields.createdAt ?? createdAt
        isMostWanted = fields.isMostWanted
        quantity = fields.quantity
        isReceived = fields.isReceived
        applyImage(fields)
    }

    /// Takes the record's photo, unless its file couldn't be read: that isn't a removal.
    func applyImage(_ fields: ItemRecordFields) {
        switch fields.image {
        case .none: imageData = nil
        case .data(let data): imageData = data
        case .unreadable: break
        }
        imageNeedsUpload = false
    }

    static func wishlistID(in record: CKRecord) -> String? {
        ItemRecordFields(record).wishlistRecordName
    }
}

/// The values of a WishItem record, read once for both the user's own items and the
/// read-only copies of friends' items.
nonisolated struct ItemRecordFields {
    enum Image: Equatable {
        case none
        case data(Data)
        /// The record has a photo but its file isn't available (e.g. not downloaded).
        case unreadable
    }

    var title: String?
    var price: Decimal?
    var currencyCode: String?
    var link: URL?
    var notes: String
    var createdAt: Date?
    var image: Image
    var imageData: Data? {
        if case .data(let data) = image { return data }
        return nil
    }
    var wishlistRecordName: String?
    // Added after 1.0's first records; missing on older ones, hence the defaults.
    var isMostWanted = false
    var quantity = 1
    var isReceived = false

    init(_ record: CKRecord) {
        title = record[CloudSchema.Field.title] as? String
        price = (record[CloudSchema.Field.price] as? String).flatMap {
            Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX"))
        }
        currencyCode = record[CloudSchema.Field.currencyCode] as? String
        link = (record[CloudSchema.Field.link] as? String).flatMap(URL.init(string:))
        notes = record[CloudSchema.Field.notes] as? String ?? ""
        createdAt = record[CloudSchema.Field.createdAt] as? Date
        // Records from the server carry every field, so a missing image means it was removed.
        if let asset = record[CloudSchema.Field.image] as? CKAsset {
            image = asset.fileURL.flatMap { try? Data(contentsOf: $0) }.map(Image.data) ?? .unreadable
        } else {
            image = .none
        }
        wishlistRecordName = (record[CloudSchema.Field.wishlist] as? CKRecord.Reference)?.recordID.recordName
        isMostWanted = record[CloudSchema.Field.isMostWanted] as? Bool ?? false
        quantity = max(1, record[CloudSchema.Field.quantity] as? Int ?? 1)
        isReceived = record[CloudSchema.Field.isReceived] as? Bool ?? false
    }
}

/// The values of a Wishlist record, shared by the user's own lists and friends' copies.
nonisolated struct WishlistRecordFields {
    var name: String?
    var createdAt: Date?
    var occasionDate: Date?
    var occasionRepeatsYearly: Bool
    var isArchived: Bool
    var isPrivate: Bool

    init(_ record: CKRecord) {
        name = record[CloudSchema.Field.name] as? String
        createdAt = record[CloudSchema.Field.createdAt] as? Date
        occasionDate = record[CloudSchema.Field.occasionDate] as? Date
        occasionRepeatsYearly = record[CloudSchema.Field.occasionRepeatsYearly] as? Bool ?? true
        isArchived = record[CloudSchema.Field.isArchived] as? Bool ?? false
        // Lists made private before this field existed are known by their zone.
        isPrivate = record[CloudSchema.Field.isPrivate] as? Bool
            ?? (record.recordID.zoneID.zoneName == CloudSchema.privateZoneID.zoneName)
    }
}

// MARK: - Friends' records

extension FriendWishlist {
    func apply(_ record: CKRecord) {
        let fields = WishlistRecordFields(record)
        name = fields.name ?? name
        createdAt = fields.createdAt ?? createdAt
        occasionDate = fields.occasionDate
        occasionRepeatsYearly = fields.occasionRepeatsYearly
        isArchived = fields.isArchived
    }
}

extension FriendItem {
    func apply(_ fields: ItemRecordFields) {
        title = fields.title ?? title
        price = fields.price
        currencyCode = fields.currencyCode ?? currencyCode
        link = fields.link
        notes = fields.notes
        createdAt = fields.createdAt ?? createdAt
        isMostWanted = fields.isMostWanted
        quantity = fields.quantity
        isReceived = fields.isReceived
        switch fields.image {
        case .none: imageData = nil
        case .data(let data): imageData = data
        case .unreadable: break
        }
    }
}

// MARK: - Share titles

/// The share's title is what invitees see ("Edwin’s Wishlists"); friends' apps read the
/// owner's name back out of it.
nonisolated enum ShareTitle {
    private static let suffix = "\u{2019}s Wishlists"

    static func make(ownerName: String) -> String {
        ownerName.trimmingCharacters(in: .whitespacesAndNewlines) + suffix
    }

    static func ownerName(from title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.hasSuffix(suffix) ? String(trimmed.dropLast(suffix.count)) : trimmed
        return name.isEmpty ? nil : name
    }

    /// Prefers the name the owner typed when sharing, then their iCloud name.
    static func ownerDisplayName(for share: CKShare) -> String? {
        if let title = share[CKShare.SystemFieldKey.title] as? String, let name = ownerName(from: title) {
            return name
        }
        let formatted = share.owner.userIdentity.nameComponents?.formatted() ?? ""
        return formatted.isEmpty ? nil : formatted
    }
}
