//
//  OwnRecordStore.swift
//  Gifted
//
//  The user's own lists and gifts as SyncManager sees them: which iCloud zone each
//  belongs in, building records to send, and applying what comes back. Kept separate
//  from SyncManager (which talks to CKSyncEngine) so it can be tested.
//
//  A list lives in the shared "Wishlists" zone or, if private, the never-shared
//  "PrivateWishlists" zone, and its gifts live with it. Making a list private moves its
//  records: deleted from one zone, created in the other, under the same record names.
//  So a deletion only removes a local object that's still in the zone it was deleted
//  from; otherwise a list that just moved would be deleted on the user's other devices.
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

    func apply(modifications records: [CKRecord], deletions: [(CKRecord.ID, CKRecord.RecordType)]) {
        let own = records.filter { [.wishlists, .privateWishlists].contains(ZoneKind($0.recordID.zoneID)) }
        // Lists first so items in the same batch can link to them.
        for record in own where record.recordType == CloudSchema.RecordType.wishlist {
            upsertWishlist(from: record)
        }
        for record in own where record.recordType == CloudSchema.RecordType.item {
            upsertItem(from: record)
        }
        for (recordID, recordType) in deletions {
            deleteLocal(recordID, type: recordType)
        }
    }

    /// Deletes the local copy only if it's still in the zone the record was deleted from.
    func deleteLocal(_ recordID: CKRecord.ID, type: CKRecord.RecordType? = nil) {
        let id = recordID.recordName
        if type != CloudSchema.RecordType.item, let list = wishlist(id: id), list.zoneID == recordID.zoneID {
            context.delete(list)
        } else if type != CloudSchema.RecordType.wishlist, let item = item(id: id), item.zoneID == recordID.zoneID {
            context.delete(item)
        }
    }

    private func upsertWishlist(from record: CKRecord) {
        let id = record.recordID.recordName
        let list = wishlist(id: id) ?? {
            let new = Wishlist(id: id, name: "")
            context.insert(new)
            new.needsUpload = false
            return new
        }()
        let hasUnsentEdits = list.needsUpload && list.cloudSystemFields != nil
        if !hasUnsentEdits {
            list.apply(record)
            list.needsUpload = false
        }
        list.cloudSystemFields = record.encodedSystemFields
    }

    private func upsertItem(from record: CKRecord) {
        let id = record.recordID.recordName
        let item = item(id: id) ?? {
            let new = WishItem(id: id, title: "")
            context.insert(new)
            new.needsUpload = false
            return new
        }()
        let hasUnsentEdits = item.needsUpload && item.cloudSystemFields != nil
        if !hasUnsentEdits {
            item.apply(record)
            item.needsUpload = false
            if let listID = WishItem.wishlistID(in: record), item.wishlist?.id != listID {
                item.wishlist = wishlist(id: listID) ?? placeholderWishlist(id: listID, zone: record.recordID.zoneID)
            }
        }
        item.cloudSystemFields = record.encodedSystemFields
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

    /// Objects changed locally that haven't been confirmed as saved.
    func unsyncedRecordIDs() -> [CKRecord.ID] {
        let lists = (try? context.fetch(FetchDescriptor<Wishlist>(predicate: #Predicate { $0.needsUpload }))) ?? []
        let items = (try? context.fetch(FetchDescriptor<WishItem>(predicate: #Predicate { $0.needsUpload }))) ?? []
        return lists.map(\.recordID) + items.map(\.recordID)
    }
}
