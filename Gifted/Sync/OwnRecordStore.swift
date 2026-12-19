//
//  OwnRecordStore.swift
//  Gifted
//
//  The user's own lists and gifts as SyncManager sees them: which iCloud zone each
//  belongs in, building records to send, and applying what comes back. Kept separate
//  from SyncManager (which talks to CKSyncEngine) so it can be tested.
//
//  A list lives in the shared "Wishlists" zone or, if private or archived, the
//  never-shared "PrivateWishlists" zone, and its gifts live with it. Moving a list
//  between them moves its records: deleted from one zone, created in the other, under
//  the same record names. Each object remembers where its server copy is (its archived
//  system fields), which can differ from where it belongs while a move is in progress.
//
//  Rules for fetched changes:
//  - Another device's move wins: a record arriving from a zone other than where this
//    device last saw it carries the list's new privacy, which is adopted even when this
//    device has unsent edits of its own (those are then re-sent to the new zone).
//  - A deletion only removes a local object that belongs in, and was last seen in, the
//    zone it was deleted from. Otherwise a list that just moved would be deleted.
//  - A record found in the wrong zone (e.g. a gift another device added to a list just
//    as this one made the list private) is moved to where it belongs.
//
//  Conflict policy:
//  - An object that has never reached the server loses to the server's copy
//    (e.g. the default wishlist created on a second device before its first sync).
//  - An object that has synced before and has unsent local edits wins.
//

import CloudKit
import Foundation
import SwiftData

struct OwnRecordStore {
    let context: ModelContext

    /// Follow-up work from applying fetched changes.
    struct FetchFollowUp: Equatable {
        /// Server copies in the wrong zone, to delete once their replacements are queued.
        var strandedRecordIDs: [CKRecord.ID] = []
    }

    // MARK: Lookups

    func wishlist(id: String) -> Wishlist? {
        try? context.fetch(FetchDescriptor<Wishlist>(predicate: #Predicate { $0.id == id })).first
    }

    func item(id: String) -> WishItem? {
        try? context.fetch(FetchDescriptor<WishItem>(predicate: #Predicate { $0.id == id })).first
    }

    /// The record ID an object should be saved under right now, or nil if it no longer exists.
    func recordID(forObjectID id: String) -> CKRecord.ID? {
        wishlist(id: id)?.recordID ?? item(id: id)?.recordID
    }

    /// The record to send for a pending save. Nil if the object was deleted, or has
    /// moved zones since the save was queued (its save in the new zone is queued too).
    func makeRecord(for recordID: CKRecord.ID) -> CKRecord? {
        let id = recordID.recordName
        if let list = wishlist(id: id) {
            return list.zoneID == recordID.zoneID ? list.makeRecord() : nil
        }
        if let item = item(id: id) {
            return item.zoneID == recordID.zoneID ? item.makeRecord() : nil
        }
        return nil
    }

    // MARK: Fetched changes

    @discardableResult
    func apply(modifications records: [CKRecord], deletions: [(CKRecord.ID, CKRecord.RecordType)]) -> FetchFollowUp {
        let own = records.filter { [.wishlists, .privateWishlists].contains(ZoneKind($0.recordID.zoneID)) }
        var followUp = FetchFollowUp()
        // Lists first so items in the same batch can link to them.
        for record in own where record.recordType == CloudSchema.RecordType.wishlist {
            upsertWishlist(from: record, followUp: &followUp)
        }
        for record in own where record.recordType == CloudSchema.RecordType.item {
            upsertItem(from: record, followUp: &followUp)
        }
        for (recordID, recordType) in deletions {
            deleteLocal(recordID, type: recordType)
        }
        return followUp
    }

    /// Deletes the local copy only if it belongs in, and was last seen in, the zone the
    /// record was deleted from.
    func deleteLocal(_ recordID: CKRecord.ID, type: CKRecord.RecordType? = nil) {
        let id = recordID.recordName
        func isThere(zone: CKRecordZone.ID, server: CKRecord.ID?) -> Bool {
            zone == recordID.zoneID && (server == nil || server?.zoneID == recordID.zoneID)
        }
        if type != CloudSchema.RecordType.item, let list = wishlist(id: id),
           isThere(zone: list.zoneID, server: list.serverRecordID) {
            context.delete(list)
        } else if type != CloudSchema.RecordType.wishlist, let item = item(id: id),
                  isThere(zone: item.zoneID, server: item.serverRecordID) {
            context.delete(item)
        }
    }

    private func upsertWishlist(from record: CKRecord, followUp: inout FetchFollowUp) {
        let id = record.recordID.recordName
        let zone = record.recordID.zoneID
        let existing = wishlist(id: id)
        let list = existing ?? {
            let new = Wishlist(id: id, name: "")
            context.insert(new)
            new.needsUpload = false
            return new
        }()
        let lastSeenZone = list.serverRecordID?.zoneID
        let hasUnsentEdits = existing != nil && list.needsUpload && list.cloudSystemFields != nil
        // This device is moving the list out of this zone; the record is the old copy.
        let isMovingAway = hasUnsentEdits && lastSeenZone == zone && list.zoneID != zone

        if !hasUnsentEdits {
            list.apply(record)
            list.needsUpload = false
        } else if lastSeenZone != zone {
            // Another device moved it. Keep this device's edits, but in the new zone.
            list.applyVisibility(record)
        }
        list.cloudSystemFields = record.encodedSystemFields

        if list.zoneID != zone && !isMovingAway {
            // In the wrong zone, e.g. archived before archived lists became private.
            moveToItsZone(list, strandedRecordID: record.recordID, followUp: &followUp)
        }
    }

    private func upsertItem(from record: CKRecord, followUp: inout FetchFollowUp) {
        let id = record.recordID.recordName
        let zone = record.recordID.zoneID
        let existing = item(id: id)
        let item = existing ?? {
            let new = WishItem(id: id, title: "")
            context.insert(new)
            new.needsUpload = false
            return new
        }()
        let lastSeenZone = item.serverRecordID?.zoneID
        let hasUnsentEdits = existing != nil && item.needsUpload && item.cloudSystemFields != nil
        let isMovingAway = hasUnsentEdits && lastSeenZone == zone && item.zoneID != zone

        if !hasUnsentEdits {
            item.apply(record)
            item.needsUpload = false
            relink(item, to: record)
        } else {
            if lastSeenZone != zone {
                // Another device moved it to another list: follow it there.
                relink(item, to: record)
            }
            if !item.imageNeedsUpload {
                // Local edits win, but they didn't touch the photo: take the newest one.
                item.applyImage(ItemRecordFields(record))
            }
        }
        item.cloudSystemFields = record.encodedSystemFields

        if item.zoneID != zone && !isMovingAway {
            // Saved to a list's old zone, e.g. added on another device just as this one
            // made the list private. Move it to where its list is.
            followUp.strandedRecordIDs.append(record.recordID)
            item.needsUpload = true
            item.imageNeedsUpload = item.imageData != nil
        }
    }

    private func relink(_ item: WishItem, to record: CKRecord) {
        if let listID = WishItem.wishlistID(in: record), item.wishlist?.id != listID {
            item.wishlist = wishlist(id: listID) ?? placeholderWishlist(id: listID, zone: record.recordID.zoneID)
        }
    }

    /// Re-homes a list found in the wrong zone, and any of its gifts there with it.
    private func moveToItsZone(_ list: Wishlist, strandedRecordID: CKRecord.ID, followUp: inout FetchFollowUp) {
        followUp.strandedRecordIDs.append(strandedRecordID)
        list.needsUpload = true
        for item in list.items {
            if let server = item.serverRecordID, server.zoneID != list.zoneID {
                followUp.strandedRecordIDs.append(server)
            }
            item.needsUpload = true
            item.imageNeedsUpload = item.imageData != nil
        }
    }

    /// Stands in for a list whose record hasn't arrived yet; filled in when it does.
    private func placeholderWishlist(id: String, zone: CKRecordZone.ID) -> Wishlist {
        let list = Wishlist(id: id, name: "Wishlist")
        context.insert(list)
        list.needsUpload = false
        list.isPrivate = zone == CloudSchema.privateZoneID
        return list
    }

// MARK: Sent changes

    func markSaved(_ record: CKRecord, editedSinceSend: Bool) {
        let id = record.recordID.recordName
        if let list = wishlist(id: id), list.zoneID == record.recordID.zoneID {
            list.cloudSystemFields = record.encodedSystemFields
            list.needsUpload = editedSinceSend
        } else if let item = item(id: id), item.zoneID == record.recordID.zoneID {
            item.cloudSystemFields = record.encodedSystemFields
            item.needsUpload = editedSinceSend
            if !editedSinceSend { item.imageNeedsUpload = false }
        }
    }

    func clearSystemFields(id: String) {
        wishlist(id: id)?.cloudSystemFields = nil
        item(id: id)?.cloudSystemFields = nil
    }

    /// Returns true if the local version should be re-sent on top of the server's.
    func resolveConflict(id: String, serverRecord: CKRecord) -> Bool {
        if let list = wishlist(id: id) {
            let localWins = list.cloudSystemFields != nil
            if !localWins {
                list.apply(serverRecord)
                list.needsUpload = false
            }
            list.cloudSystemFields = serverRecord.encodedSystemFields
            return localWins
        }
        if let item = item(id: id) {
            let localWins = item.cloudSystemFields != nil
            if !localWins {
                item.apply(serverRecord)
                item.needsUpload = false
            } else if !item.imageNeedsUpload {
                item.applyImage(ItemRecordFields(serverRecord))
            }
            item.cloudSystemFields = serverRecord.encodedSystemFields
            return localWins
        }
        return false
    }

    // MARK: Bulk

    /// Deletes local lists (and their gifts), all of them or only those in one zone.
    func deleteLists(inZone zone: CKRecordZone.ID? = nil) {
        for list in (try? context.fetch(FetchDescriptor<Wishlist>())) ?? [] where zone == nil || list.zoneID == zone {
            context.delete(list)
        }
        if zone == nil {
            for item in (try? context.fetch(FetchDescriptor<WishItem>())) ?? [] {
                context.delete(item)
            }
        }
    }

    /// Everything, marked for upload, as record IDs in their current zones.
    func markEverythingForUpload() -> [CKRecord.ID] {
        let lists = (try? context.fetch(FetchDescriptor<Wishlist>())) ?? []
        let items = (try? context.fetch(FetchDescriptor<WishItem>())) ?? []
        lists.forEach { $0.needsUpload = true }
        items.forEach {
            $0.needsUpload = true
            $0.imageNeedsUpload = $0.imageData != nil
        }
        return lists.map(\.recordID) + items.map(\.recordID)
    }

    /// The default list made on this device before its first sync, if it turned out to
    /// be unneeded: never synced, still empty, and the user's other lists have arrived.
    /// Deletes it and returns its record ID so its pending save can be dropped.
    func discardUnusedDefaultList() -> CKRecord.ID? {
        guard let list = wishlist(id: AppConfig.defaultWishlistID), list.cloudSystemFields == nil,
              list.items.isEmpty,
              ((try? context.fetchCount(FetchDescriptor<Wishlist>())) ?? 0) > 1
        else { return nil }
        let recordID = list.recordID
        context.delete(list)
        return recordID
    }

    /// Objects changed locally that haven't been confirmed as saved.
    func unsyncedRecordIDs() -> [CKRecord.ID] {
        let lists = (try? context.fetch(FetchDescriptor<Wishlist>(predicate: #Predicate { $0.needsUpload }))) ?? []
        let items = (try? context.fetch(FetchDescriptor<WishItem>(predicate: #Predicate { $0.needsUpload }))) ?? []
        return lists.map(\.recordID) + items.map(\.recordID)
    }
}
