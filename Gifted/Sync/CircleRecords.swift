//
//  CircleRecords.swift
//  Gifted
//
//  CloudKit schema for gift circles, and conversion to and from the local models.
//  Each circle is one zone ("Circle-<uuid>") holding a GiftCircle record, the share,
//  and one GiftClaim / GiftContribution record per claim and pledge.
//

import CloudKit
import Foundation

nonisolated enum CircleSchema {
    static let zonePrefix = "Circle-"
    static let circleRecordName = "circle"
    /// Deliberately vague: an invite preview must never reveal who the surprise is for.
    static let shareTitle = "A Gifted surprise circle"

    enum RecordType {
        static let circle = "GiftCircle"
        static let claim = "GiftClaim"
        static let contribution = "GiftContribution"
    }

    enum Field {
        static let recipientOwnerName = "recipientOwnerName"
        static let recipientName = "recipientName"
        static let occasion = "occasion"
        static let occasionDate = "occasionDate"
        static let organiserID = "organiserID"
        static let organiserName = "organiserName"
        static let createdAt = "createdAt"
        static let itemRecordName = "itemRecordName"
        static let itemTitle = "itemTitle"
        static let itemPrice = "itemPrice"
        static let currencyCode = "currencyCode"
        static let mode = "mode"
        static let memberID = "memberID"
        static let memberName = "memberName"
        static let isBought = "isBought"
        static let amount = "amount"
        static let isPaid = "isPaid"
        /// Identifies one claim on a gift, so pledges made to it can't attach to a later
        /// claim on the same gift (claims reuse the gift's record name).
        static let claimID = "claimID"
    }

    static func newZoneID() -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zonePrefix + UUID().uuidString, ownerName: CKCurrentUserDefaultName)
    }

    static func claimRecordName(itemRecordName: String) -> String {
        "claim-\(itemRecordName)"
    }

    /// One pledge per member per claim. Claims from before claim IDs have an empty one.
    static func contributionRecordName(itemRecordName: String, claimID: String, memberID: String) -> String {
        claimID.isEmpty ? "contrib-\(itemRecordName)-\(memberID)" : "contrib-\(itemRecordName)-\(claimID)-\(memberID)"
    }
}

/// What a zone in either database holds.
nonisolated enum ZoneKind: Equatable {
    case wishlists, privateWishlists, circle, other

    init(_ zoneID: CKRecordZone.ID) {
        if zoneID.zoneName == CloudSchema.zoneID.zoneName {
            self = .wishlists
        } else if zoneID.zoneName == CloudSchema.privateZoneID.zoneName {
            self = .privateWishlists
        } else if zoneID.zoneName.hasPrefix(CircleSchema.zonePrefix) {
            self = .circle
        } else {
            self = .other
        }
    }
}

extension CKRecordZone.ID {
    var circleKey: String { CircleKey.circle(zoneOwnerName: ownerName, zoneName: zoneName) }
}

/// Prices and amounts are stored as strings because CloudKit has no decimal type.
nonisolated enum DecimalField {
    static func encode(_ value: Decimal?) -> String? { value.map { "\($0)" } }

    static func decode(_ value: Any?) -> Decimal? {
        (value as? String).flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
    }
}

// MARK: - Applying fetched records

extension GiftCircle {
    func apply(_ record: CKRecord) {
        typealias F = CircleSchema.Field
        recipientOwnerName = record[F.recipientOwnerName] as? String ?? recipientOwnerName
        recipientName = record[F.recipientName] as? String ?? recipientName
        occasion = record[F.occasion] as? String ?? occasion
        occasionDate = record[F.occasionDate] as? Date
        organiserID = record[F.organiserID] as? String ?? organiserID
        organiserName = record[F.organiserName] as? String ?? organiserName
        createdAt = record[F.createdAt] as? Date ?? createdAt
        isPlaceholder = false
    }
}

extension CircleClaim {
    func apply(_ record: CKRecord) {
        typealias F = CircleSchema.Field
        itemRecordName = record[F.itemRecordName] as? String ?? itemRecordName
        itemTitle = record[F.itemTitle] as? String ?? itemTitle
        itemPrice = DecimalField.decode(record[F.itemPrice])
        currencyCode = record[F.currencyCode] as? String ?? currencyCode
        mode = record[F.mode] as? String ?? mode
        memberID = record[F.memberID] as? String ?? memberID
        memberName = record[F.memberName] as? String ?? memberName
        claimID = record[F.claimID] as? String ?? ""
        isBought = (record[F.isBought] as? Bool) ?? false
        createdAt = record[F.createdAt] as? Date ?? createdAt
        cloudSystemFields = record.encodedSystemFields
    }
}

extension CircleContribution {
    func apply(_ record: CKRecord) {
        typealias F = CircleSchema.Field
        itemRecordName = record[F.itemRecordName] as? String ?? itemRecordName
        memberID = record[F.memberID] as? String ?? memberID
        memberName = record[F.memberName] as? String ?? memberName
        claimID = record[F.claimID] as? String ?? ""
        amount = DecimalField.decode(record[F.amount]) ?? amount
        currencyCode = record[F.currencyCode] as? String ?? currencyCode
        isPaid = (record[F.isPaid] as? Bool) ?? false
        createdAt = record[F.createdAt] as? Date ?? createdAt
        cloudSystemFields = record.encodedSystemFields
    }
}

// MARK: - Building records to save

/// The parts of a friend's gift a claim keeps a copy of.
nonisolated struct GiftSnapshot: Equatable {
    var itemRecordName: String
    var title: String
    var price: Decimal?
    var currencyCode: String
}

extension GiftSnapshot {
    init(_ item: FriendItem) {
        self.init(itemRecordName: item.recordName, title: item.title, price: item.price,
                  currencyCode: item.currencyCode)
    }
}

nonisolated enum CircleRecordBuilder {
    typealias F = CircleSchema.Field

    static func circle(
        zoneID: CKRecordZone.ID, recipientOwnerName: String, recipientName: String,
        occasion: String, occasionDate: Date?, organiserID: String, organiserName: String
    ) -> CKRecord {
        let record = CKRecord(recordType: CircleSchema.RecordType.circle,
                              recordID: CKRecord.ID(recordName: CircleSchema.circleRecordName, zoneID: zoneID))
        record[F.recipientOwnerName] = recipientOwnerName
        record[F.recipientName] = recipientName
        record[F.occasion] = occasion
        record[F.occasionDate] = occasionDate
        record[F.organiserID] = organiserID
        record[F.organiserName] = organiserName
        record[F.createdAt] = Date.now
        return record
    }

    static func claim(zoneID: CKRecordZone.ID, gift: GiftSnapshot, mode: ClaimMode,
                      memberID: String, memberName: String, claimID: String = UUID().uuidString) -> CKRecord {
        let recordName = CircleSchema.claimRecordName(itemRecordName: gift.itemRecordName)
        let record = CKRecord(recordType: CircleSchema.RecordType.claim,
                              recordID: CKRecord.ID(recordName: recordName, zoneID: zoneID))
        record[F.itemRecordName] = gift.itemRecordName
        record[F.itemTitle] = gift.title
        record[F.itemPrice] = DecimalField.encode(gift.price)
        record[F.currencyCode] = gift.currencyCode
        record[F.mode] = mode.rawValue
        record[F.memberID] = memberID
        record[F.memberName] = memberName
        record[F.claimID] = claimID
        record[F.isBought] = false
        record[F.createdAt] = Date.now
        return record
    }

    static func contribution(zoneID: CKRecordZone.ID, itemRecordName: String, claimID: String, amount: Decimal,
                             currencyCode: String, memberID: String, memberName: String,
                             existingSystemFields: Data? = nil) -> CKRecord {
        let recordName = CircleSchema.contributionRecordName(itemRecordName: itemRecordName, claimID: claimID,
                                                             memberID: memberID)
        let record = existingSystemFields.flatMap(CKRecord.fromSystemFields)
            ?? CKRecord(recordType: CircleSchema.RecordType.contribution,
                        recordID: CKRecord.ID(recordName: recordName, zoneID: zoneID))
        record[F.itemRecordName] = itemRecordName
        record[F.claimID] = claimID
        record[F.amount] = DecimalField.encode(amount)
        record[F.currencyCode] = currencyCode
        record[F.memberID] = memberID
        record[F.memberName] = memberName
        if existingSystemFields == nil {
            record[F.isPaid] = false
            record[F.createdAt] = Date.now
        }
        return record
    }
}
