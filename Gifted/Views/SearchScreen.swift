//
//  SearchScreen.swift
//  Gifted
//
//  Search across the user's own gifts and every friend's. With no search text it
//  suggests what friends most want and what they've added lately.
//

import SwiftData
import SwiftUI

struct SearchScreen: View {
    @Query(sort: \WishItem.createdAt, order: .reverse) private var myItems: [WishItem]
    @Query(sort: \FriendItem.createdAt, order: .reverse) private var allFriendItems: [FriendItem]
    @State private var query = ""

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var friendItems: [FriendItem] { allFriendItems.filter(\.isOnActiveList) }

    private func matches(_ gift: some GiftPresentable) -> Bool {
        gift.title.localizedStandardContains(trimmedQuery) || gift.notes.localizedStandardContains(trimmedQuery)
    }

    var body: some View {
        List {
            if trimmedQuery.isEmpty {
                suggestions
            } else {
                results
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Gifts, brands, notes")
        .navigationDestination(for: WishItem.self) { ItemDetailView(item: $0) }
        .navigationDestination(for: FriendItem.self) { FriendItemDetailView(item: $0) }
    }

    @ViewBuilder
    private var suggestions: some View {
        let mostWanted = friendItems.filter { $0.isMostWanted && !$0.isReceived }.prefix(10)
        let recent = friendItems.filter { !$0.isReceived }.prefix(10)
        if friendItems.isEmpty {
            ContentUnavailableView("Search your gifts", systemImage: "magnifyingglass",
                                   description: Text("Find anything on your lists, and on your friends\u{2019} once they\u{2019}ve invited you."))
                .listRowBackground(Color.clear)
        } else {
            if !mostWanted.isEmpty {
                Section("Most wanted by friends") {
                    ForEach(Array(mostWanted)) { item in
                        NavigationLink(value: item) { SearchRow(gift: item, owner: item.friend?.displayName) }
                    }
                }
            }
            Section("Recently added by friends") {
                ForEach(Array(recent)) { item in
                    NavigationLink(value: item) { SearchRow(gift: item, owner: item.friend?.displayName) }
                }
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        let mine = myItems.filter(matches)
        let theirs = Dictionary(grouping: friendItems.filter(matches)) { $0.friend?.displayName ?? "Friend" }
        if mine.isEmpty && theirs.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
                .listRowBackground(Color.clear)
        }
        if !mine.isEmpty {
            Section("My lists") {
                ForEach(mine) { item in
                    NavigationLink(value: item) { SearchRow(gift: item, owner: item.wishlist?.name) }
                }
            }
        }
        ForEach(theirs.keys.sorted(), id: \.self) { name in
            Section(name) {
                ForEach(theirs[name] ?? []) { item in
                    NavigationLink(value: item) { SearchRow(gift: item, owner: item.wishlist?.name) }
                }
            }
        }
    }
}

private struct SearchRow<Gift: GiftPresentable>: View {
    let gift: Gift
    let owner: String?

    var body: some View {
        HStack(spacing: 12) {
            ItemImage(data: gift.imageData, maxPixelSize: 160)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if gift.isMostWanted {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(Color.brandAccent)
                    }
                    Text(gift.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.brandInk)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    if let price = gift.formattedPrice { Text(price).foregroundStyle(Color.brandAccent) }
                    // Plain secondary text: a faded accent colour is too low-contrast.
                    if let owner { Text(owner).foregroundStyle(Color(.secondaryLabel)) }
                    if gift.isReceived { Text("Received").foregroundStyle(Color(.secondaryLabel)) }
                }
                .font(.footnote)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
