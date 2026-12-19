//
//  Library.swift
//  Gifted
//
//  Every change to wishlists and items goes through here so it's saved locally and
//  queued for iCloud in one place. Views read with @Query and write with Library.
//

import CloudKit
import Foundation
import Observation
import os
import SwiftData

/// The editable fields of an item, used by the editor and the share-extension import.
struct ItemDraft: Equatable {
    var title = ""
    var price: Decimal?
    var currencyCode = Locale.current.currency?.identifier ?? "AUD"
    var link: URL?
    var notes = ""
    var imageData: Data?
    var isMostWanted = false
    var quantity = 1

    var isValid: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension ItemDraft {
    init(_ item: WishItem) {
        self.init(title: item.title, price: item.price, currencyCode: item.currencyCode,
                  link: item.link, notes: item.notes, imageData: item.imageData,
                  isMostWanted: item.isMostWanted, quantity: item.quantity)
    }
}

@Observable
final class Library {
    @ObservationIgnored let context: ModelContext
    @ObservationIgnored private let sync: SyncChangeRecorder?
    @ObservationIgnored private let inbox: Inbox
    @ObservationIgnored private let logger = Logger(subsystem: "com.edwintang.gifted", category: "Library")

    init(context: ModelContext, sync: SyncChangeRecorder?, inbox: Inbox = Inbox()) {
        self.context = context
        self.sync = sync
        self.inbox = inbox
    }

    // MARK: - Wishlists

    func allWishlists() -> [Wishlist] {
        (try? context.fetch(FetchDescriptor<Wishlist>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// Every user has at least one list. Uses a fixed ID so devices agree on it.
    @discardableResult
    func ensureDefaultWishlist() -> Wishlist {
        if let existing = allWishlists().first { return existing }
        let list = Wishlist(id: AppConfig.defaultWishlistID, name: AppConfig.defaultWishlistName,
                            createdAt: .distantPast)
        context.insert(list)
        commit(saved: [list.id])
        return list
    }

    @discardableResult
    func createWishlist(named name: String) -> Wishlist {
        let list = Wishlist(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        context.insert(list)
        commit(saved: [list.id])
        return list
    }

    func rename(_ list: Wishlist, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != list.name else { return }
        list.name = trimmed
        list.needsUpload = true
        commit(saved: [list.id])
    }

    /// Sets or clears the date a list is for. Friends see the countdown.
    func setOccasion(of list: Wishlist, date: Date?, repeatsYearly: Bool) {
        list.occasionDate = date.map { OccasionDay.stored($0) }
        list.occasionRepeatsYearly = repeatsYearly
        list.needsUpload = true
        commit(saved: [list.id])
    }

    func delete(_ list: Wishlist) {
        let recordIDs = Self.copies(of: list) + list.items.flatMap { Self.copies(of: $0) }
        context.delete(list) // Cascades to its items.
        commit(deleted: recordIDs)
    }

    /// Makes a list private (friends can no longer see it) or shares it again.
    func setPrivate(_ list: Wishlist, _ isPrivate: Bool) {
        guard list.isPrivate != isPrivate else { return }
        changeVisibility(of: list) { $0.isPrivate = isPrivate }
    }

    /// Archived lists are hidden from friends and tucked away in the list menu.
    func setArchived(_ list: Wishlist, _ isArchived: Bool) {
        guard list.isArchived != isArchived else { return }
        changeVisibility(of: list) { $0.isArchived = isArchived }
    }

    /// When a change hides a list from friends or shows it again, the list and its gifts
    /// move to the other iCloud zone: deleted from one, created in the other.
    private func changeVisibility(of list: Wishlist, _ change: (Wishlist) -> Void) {
        let oldZone = list.zoneID
        change(list)
        list.needsUpload = true
        guard list.zoneID != oldZone else {
            commit(saved: [list.id])
            return
        }
        let objects = [list.id] + list.items.map(\.id)
        let oldCopies = Self.copies(of: list, inZone: oldZone) + list.items.flatMap { Self.copies(of: $0, inZone: oldZone) }
        list.items.forEach(prepareForNewZone)
        commit(saved: objects, deleted: oldCopies.filter { $0.zoneID != list.zoneID })
    }

    // MARK: - Items

    @discardableResult
    func addItem(_ draft: ItemDraft, to list: Wishlist, id: String = UUID().uuidString, createdAt: Date = .now) -> WishItem {
        let item = WishItem(
            id: id,
            title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
            price: draft.price,
            currencyCode: draft.currencyCode,
            link: draft.link,
            notes: draft.notes,
            imageData: draft.imageData,
            createdAt: createdAt
        )
        item.isMostWanted = draft.isMostWanted
        item.quantity = max(1, draft.quantity)
        context.insert(item)
        item.wishlist = list
        commit(saved: [item.id])
        return item
    }

    func update(_ item: WishItem, with draft: ItemDraft) {
        item.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        item.price = draft.price
        item.currencyCode = draft.currencyCode
        item.link = draft.link
        item.notes = draft.notes
        item.isMostWanted = draft.isMostWanted
        item.quantity = max(1, draft.quantity)
        if item.imageData != draft.imageData {
            item.imageData = draft.imageData
            item.imageNeedsUpload = true
        }
        item.needsUpload = true
        commit(saved: [item.id])
    }

    /// Marks a gift as received so friends don't buy it too. It stays on the list.
    func setReceived(_ item: WishItem, _ received: Bool) {
        guard item.isReceived != received else { return }
        item.isReceived = received
        item.needsUpload = true
        commit(saved: [item.id])
    }

    func move(_ item: WishItem, to list: Wishlist) {
        guard item.wishlist?.id != list.id else { return }
        let oldZone = item.zoneID
        let oldCopies = Self.copies(of: item, inZone: oldZone)
        item.wishlist = list
        item.needsUpload = true
        if oldZone != item.zoneID {
            // Between a shared and a hidden list, so the record changes zone too.
            prepareForNewZone(item)
            commit(saved: [item.id], deleted: oldCopies.filter { $0.zoneID != item.zoneID })
        } else {
            commit(saved: [item.id])
        }
    }

    func delete(_ item: WishItem) {
        let recordIDs = Self.copies(of: item)
        context.delete(item)
        commit(deleted: recordIDs)
    }

    // MARK: - Share extension inbox

    /// Moves items saved from the share extension into the store. Returns how many arrived.
    @discardableResult
    func importInbox() -> Int {
        let pending = inbox.pendingEntries()
        guard !pending.isEmpty else { return 0 }

        var imported = 0
        for (entry, imageData) in pending {
            // The inbox may be re-read if the app was killed mid-import.
            let entryID = entry.id
            let alreadyImported = (try? context.fetchCount(
                FetchDescriptor<WishItem>(predicate: #Predicate { $0.id == entryID }))) ?? 0 > 0
            if !alreadyImported {
                let list = entry.wishlistID.flatMap(wishlist(id:)) ?? ensureDefaultWishlist()
                let draft = ItemDraft(title: entry.title, price: entry.price, currencyCode: entry.currencyCode,
                                      link: entry.link, notes: entry.notes, imageData: imageData)
                addItem(draft, to: list, id: entry.id, createdAt: entry.createdAt)
                imported += 1
            }
            inbox.remove(entry)
        }
        return imported
    }

    // MARK: - Helpers

    private func wishlist(id: String) -> Wishlist? {
        try? context.fetch(FetchDescriptor<Wishlist>(predicate: #Predicate { $0.id == id })).first
    }

    /// A record in a new zone is a new record, so everything is uploaded, photo included.
    /// The old system fields are kept: they say where the old copy is, and that the
    /// object has synced before.
    private func prepareForNewZone(_ item: WishItem) {
        item.needsUpload = true
        item.imageNeedsUpload = item.imageData != nil
    }

    /// Every record an object may have in iCloud: where it belongs, and where its last
    /// synced copy is if that's elsewhere (e.g. a move not yet sent).
    private static func copies(of list: Wishlist, inZone zone: CKRecordZone.ID? = nil) -> [CKRecord.ID] {
        unique([CloudSchema.recordID(for: list.id, in: zone ?? list.zoneID), list.serverRecordID])
    }

    private static func copies(of item: WishItem, inZone zone: CKRecordZone.ID? = nil) -> [CKRecord.ID] {
        unique([CloudSchema.recordID(for: item.id, in: zone ?? item.zoneID), item.serverRecordID])
    }

    private static func unique(_ ids: [CKRecord.ID?]) -> [CKRecord.ID] {
        var seen = Set<CKRecord.ID>()
        return ids.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    private func commit(saved: [String] = [], deleted: [CKRecord.ID] = []) {
        do {
            try context.save()
        } catch {
            logger.error("Couldn't save: \(error)")
            return
        }
        // Deletes first: a move deletes from the old zone and saves into the new one.
        if !deleted.isEmpty { sync?.recordDeletes(deleted) }
        if !saved.isEmpty { sync?.recordSaves(saved) }
    }
}
