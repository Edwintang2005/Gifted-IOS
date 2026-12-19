//
//  ItemDetailView.swift
//  Gifted
//

import SwiftData
import SwiftUI

struct ItemDetailView: View {
    let item: WishItem

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Wishlist.createdAt) private var lists: [Wishlist]

    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var isRefreshing = false
    @State private var refreshMessage: String?

    var body: some View {
        // Guard against rendering an item that was just deleted (here or by sync).
        if item.modelContext == nil || item.isDeleted {
            ContentUnavailableView("Gift removed", systemImage: "gift")
        } else {
            content
        }
    }

    private var content: some View {
        GiftDetailContent(gift: item, listName: item.wishlist?.name)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(item.title)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Edit") { editing = true }
                    moreMenu
                }
            }
            .sheet(isPresented: $editing) {
                ItemEditorView(mode: .edit(item))
            }
            .overlay { if isRefreshing { ProgressView("Checking the shop\u{2026}") } }
            .alert("Refresh from Link", isPresented: Binding(get: { refreshMessage != nil },
                                                           set: { if !$0 { refreshMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(refreshMessage ?? "")
            }
            .confirmationDialog("Delete this gift?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Gift", role: .destructive) {
                    library.delete(item)
                    dismiss()
                }
            } message: {
                Text("It will be removed from all your devices.")
            }
    }

    private var moreMenu: some View {
        Menu("More", systemImage: "ellipsis.circle") {
            Button(item.isReceived ? "Not Received Yet" : "Mark as Received",
                   systemImage: item.isReceived ? "arrow.uturn.backward" : "checkmark.circle") {
                library.setReceived(item, !item.isReceived)
            }
            if let link = item.link {
                ShareLink(item: link) { Label("Share Link", systemImage: "square.and.arrow.up") }
                Button("Refresh from Link", systemImage: "arrow.clockwise") { Task { await refresh(from: link) } }
            }
            if lists.count > 1 {
                Menu("Move To", systemImage: "folder") {
                    ForEach(lists.filter { $0.id != item.wishlist?.id }) { list in
                        Button(list.name) { library.move(item, to: list) }
                    }
                }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
        }
    }

    /// Updates the price and photo from the shop page; the name the user gave it stays.
    private func refresh(from link: URL) async {
        isRefreshing = true
        let details = await LinkDetailsFetcher.fetch(link)
        isRefreshing = false

        var draft = ItemDraft(item)
        var changes: [String] = []
        if let price = details.price, price != item.price || details.currencyCode.map({ $0 != item.currencyCode }) == true {
            let old = item.formattedPrice
            draft.price = price
            draft.currencyCode = details.currencyCode ?? item.currencyCode
            let new = price.formatted(.currency(code: draft.currencyCode))
            changes.append(old.map { "Price changed from \($0) to \(new)." } ?? "Price set to \(new).")
        }
        if let image = details.imageData, image != item.imageData {
            draft.imageData = image
            changes.append("Photo updated.")
        }
        if changes.isEmpty {
            refreshMessage = details.price == nil && details.imageData == nil
                ? "Couldn\u{2019}t read the shop page. It may be unavailable or block apps."
                : "Everything\u{2019}s up to date."
        } else {
            library.update(item, with: draft)
            refreshMessage = changes.joined(separator: " ")
        }
    }
}

/// The body of a gift's detail page, shared by the user's own items and friends' items.
/// Friends' gifts add the gift-circle controls as a footer.
struct GiftDetailContent<Gift: GiftPresentable, Footer: View>: View {
    let gift: Gift
    var listName: String?
    @ViewBuilder var footer: Footer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ItemImage(data: gift.imageData, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: gift.imageData == nil ? 220 : nil)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    if gift.isReceived {
                        Label("Received", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.brandAccent)
                    } else if gift.isMostWanted {
                        Label("Most wanted", systemImage: "star.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.brandAccent)
                    }
                    Text(gift.title)
                        .font(.title2.bold())
                        .foregroundStyle(Color.brandInk)
                        .textSelection(.enabled)
                    if let price = gift.formattedPrice {
                        Text(gift.quantity > 1 ? "\(price) each \u{00B7} wants \(gift.quantity)" : price)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.brandAccent)
                    } else if gift.quantity > 1 {
                        Text("Wants \(gift.quantity)")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.brandAccent)
                    }
                    if let listName {
                        Label(listName, systemImage: "list.bullet")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if !gift.notes.isEmpty {
                    Text(gift.notes)
                        .font(.body)
                        .textSelection(.enabled)
                }

                if let link = gift.link {
                    Link(destination: link) {
                        Label("View in Store", systemImage: "safari")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Text(link.host() ?? link.absoluteString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                footer
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

extension GiftDetailContent where Footer == EmptyView {
    init(gift: Gift, listName: String?) {
        self.init(gift: gift, listName: listName) { EmptyView() }
    }
}
