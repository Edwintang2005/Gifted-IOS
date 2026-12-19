//
//  CircleModels.swift
//  Gifted
//
//  Local copies of gift circles: private groups where the people buying for someone
//  claim gifts and split costs. A circle lives in its own CloudKit zone, owned by the
//  organiser and shared only with the other gifters, never with the recipient.
//
//  Keys are "<zone owner>/<zone name>" for a circle and "<circle key>/<record name>"
//  for its claims and contributions, so records from different circles never collide.
//

import Foundation
import SwiftData

@Model
final class GiftCircle {
    @Attribute(.unique) var key: String
    var zoneName: String
    /// CKCurrentUserDefaultName when this user organises the circle.
    var zoneOwnerName: String
    /// The recipient's wishlist zone owner, i.e. their iCloud user record name.
    var recipientOwnerName: String
    var recipientName: String
    var occasion: String
    var occasionDate: Date?
    var organiserID: String
    var organiserName: String
    var createdAt: Date
    var memberNames: [String] = []
    /// True until the circle's own record arrives; placeholders are never shown.
    var isPlaceholder: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \CircleClaim.circle)
    var claims: [CircleClaim] = []

    @Relationship(deleteRule: .cascade, inverse: \CircleContribution.circle)
    var contributions: [CircleContribution] = []

    init(zoneName: String, zoneOwnerName: String) {
        self.key = CircleKey.circle(zoneOwnerName: zoneOwnerName, zoneName: zoneName)
        self.zoneName = zoneName
        self.zoneOwnerName = zoneOwnerName
        self.recipientOwnerName = ""
        self.recipientName = ""
        self.occasion = ""
        self.organiserID = ""
        self.organiserName = ""
        self.createdAt = .now
    }
}

@Model
final class CircleClaim {
    @Attribute(.unique) var key: String
    var recordName: String
    /// Record name of the recipient's WishItem this claim is about.
    var itemRecordName: String
    // A snapshot of the gift, so it still makes sense if the recipient deletes it or a
    // member doesn't follow the recipient's wishlist.
    var itemTitle: String
    var itemPrice: Decimal?
    var currencyCode: String
    /// "solo": one person buys it. "split": several people chip in (see contributions).
    var mode: String
    /// Who claimed it, or who started the split and will buy it.
    var memberID: String
    var memberName: String
    /// Unique to this claim; its pledges carry it too. Empty on claims from before it existed.
    var claimID: String = ""
    var isBought: Bool = false
    var createdAt: Date
    var cloudSystemFields: Data?
    var circle: GiftCircle?

    init(circleKey: String, recordName: String) {
        self.key = CircleKey.child(circleKey: circleKey, recordName: recordName)
        self.recordName = recordName
        self.itemRecordName = ""
        self.itemTitle = ""
        self.currencyCode = "AUD"
        self.mode = ClaimMode.solo.rawValue
        self.memberID = ""
        self.memberName = ""
        self.createdAt = .now
    }
}

@Model
final class CircleContribution {
    @Attribute(.unique) var key: String
    var recordName: String
    var itemRecordName: String
    var memberID: String
    var memberName: String
    /// The claim this pledge is towards.
    var claimID: String = ""
    var amount: Decimal
    var currencyCode: String
    /// The contributor has paid their share to whoever is buying the gift.
    var isPaid: Bool = false
    var createdAt: Date
    var cloudSystemFields: Data?
    var circle: GiftCircle?

    init(circleKey: String, recordName: String) {
        self.key = CircleKey.child(circleKey: circleKey, recordName: recordName)
        self.recordName = recordName
        self.itemRecordName = ""
        self.memberID = ""
        self.memberName = ""
        self.amount = 0
        self.currencyCode = "AUD"
        self.createdAt = .now
    }
}

nonisolated enum ClaimMode: String {
    case solo, split
}

nonisolated enum CircleKey {
    static func circle(zoneOwnerName: String, zoneName: String) -> String {
        "\(zoneOwnerName)/\(zoneName)"
    }

    static func child(circleKey: String, recordName: String) -> String {
        "\(circleKey)/\(recordName)"
    }
}

extension CircleClaim {
    var claimMode: ClaimMode { ClaimMode(rawValue: mode) ?? .solo }

    /// This claim's contributions (only splits have any). Pledges left over from an
    /// earlier claim on the same gift have a different claim ID and are ignored.
    var contributions: [CircleContribution] {
        (circle?.contributions ?? []).filter { $0.itemRecordName == itemRecordName && $0.claimID == claimID }
    }

    var pledgedTotal: Decimal {
        contributions.reduce(Decimal.zero) { $0 + $1.amount }
    }

    var formattedPrice: String? {
        itemPrice.map { $0.formatted(.currency(code: currencyCode)) }
    }
}

extension GiftCircle {
    var isOrganisedByMe: Bool { zoneOwnerName == CloudIdentityConstants.currentUserOwnerName }

    /// The occasion's day in this user's calendar (see `OccasionDay`).
    var occasionDay: Date? { occasionDate.map { OccasionDay.local($0) } }

    /// Whether to show this circle to the user `me`. Fails closed: a circle someone else
    /// organised is only shown once the user's identity is known and it isn't them the
    /// circle is for. Circles the user organises are never about them.
    func isVisible(to me: String?) -> Bool {
        guard !isPlaceholder else { return false }
        if isOrganisedByMe { return true }
        guard let me else { return false }
        return recipientOwnerName != me
    }

    func claim(forItem itemRecordName: String) -> CircleClaim? {
        claims.first { $0.itemRecordName == itemRecordName }
    }
}

nonisolated enum CloudIdentityConstants {
    /// CloudKit's owner name for zones in the current user's own private database
    /// (CKCurrentUserDefaultName), spelt out so Shared code needn't import CloudKit.
    static let currentUserOwnerName = "__defaultOwner__"
}
