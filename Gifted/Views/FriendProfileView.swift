//
//  FriendProfileView.swift
//  Gifted
//
//  A friend's wishlists, read-only.
//

import SwiftData
import SwiftUI

struct FriendProfileView: View {
    let friend: Friend

    @Environment(FriendsSync.self) private var friendsSync
    @Environment(CloudIdentity.self) private var identity
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \GiftCircle.createdAt) private var allCircles: [GiftCircle]
    @State private var selectedListKey: String?
    @State private var confirmingRemove = false
    @State private var showingStartCircle = false

    /// Gift circles for this friend that the user is in.
    private var circles: [GiftCircle] {
        allCircles.visible(to: identity.userRecordName).filter { $0.recipientOwnerName == friend.ownerName }
    }

    /// The most notable status for a gift across this friend's circles.
    private func status(of item: FriendItem) -> GiftStatus {
        circles.lazy
            .compactMap { $0.claim(forItem: item.recordName) }
            .map { GiftStatus(claim: $0, me: identity.userRecordName) }
            .first ?? .open
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var columns: [GridItem] { GiftGrid.columns(for: dynamicTypeSize) }

    var body: some View {
        // The friend can stop sharing at any time, which deletes them locally.
        if friend.modelContext == nil || friend.isDeleted {
            ContentUnavailableView("No longer shared", systemImage: "person.crop.circle.badge.xmark",
                                   description: Text("These wishlists aren't shared with you any more."))
        } else {
            content
        }
    }

    private var lists: [FriendWishlist] {
        friend.activeWishlists.sorted { $0.createdAt < $1.createdAt }
    }

    private var selectedList: FriendWishlist? {
        lists.first { $0.key == selectedListKey } ?? lists.first
    }

    private var content: some View {
        // Most wanted first, received last.
        let items = (selectedList?.items ?? [])
            .sorted { ($0.isMostWanted ? 0 : 1, $1.createdAt) < ($1.isMostWanted ? 0 : 1, $0.createdAt) }
            .receivedLast()
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    FriendAvatar(name: friend.displayName, size: 56)
                    GradientTitle(text: friend.displayName)
                }

                circleBanner

                if lists.count > 1 {
                    listChips
                }

                if let list = selectedList, let occasion = list.nextOccasion {
                    Label("\(list.name) \u{00B7} \(occasion.formatted(.dateTime.day().month(.wide))) \u{00B7} \(Occasion.countdown(to: occasion))",
                          systemImage: "calendar")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.brandAccent)
                }

                if items.isEmpty {
                    ContentUnavailableView(
                        "Nothing here yet", systemImage: "gift",
                        description: Text("\(friend.displayName) hasn't added any gifts to this list."))
                        .padding(.top, 40)
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(items) { item in
                            NavigationLink(value: item) {
                                ItemCard(item: item)
                                    .overlay(alignment: .topLeading) { GiftStatusBadge(status: status(of: item)) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(friend.displayName)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Start a Gift Circle", systemImage: "person.3.fill") { showingStartCircle = true }
                    Button("Remove Friend", systemImage: "person.badge.minus", role: .destructive) {
                        confirmingRemove = true
                    }
                }
            }
        }
        .sheet(isPresented: $showingStartCircle) {
            StartCircleSheet(friend: friend)
        }
        .confirmationDialog("Remove \(friend.displayName)?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                dismiss()
                friendsSync.remove(friend)
            }
        } message: {
            Text("You'll stop seeing their wishlists. They'd need to invite you again.")
        }
    }

    /// Links to the circles for this friend, or an invitation to start one.
    @ViewBuilder
    private var circleBanner: some View {
        if circles.isEmpty {
            Button {
                showingStartCircle = true
            } label: {
                Label("Buying for \(friend.displayName)? Start a gift circle with the other gifters.",
                      systemImage: "person.3.fill")
                    .font(.subheadline)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.brandAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.brandInk)
        } else {
            ForEach(circles) { circle in
                NavigationLink(value: circle) {
                    HStack {
                        Label("\(circle.occasion) gift circle", systemImage: "person.3.fill")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(circle.claims.count) claimed")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .foregroundStyle(Color.brandInk)
                    .background(Color.brandAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var listChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(lists) { list in
                    let isSelected = list.key == selectedList?.key
                    Button {
                        selectedListKey = list.key
                    } label: {
                        Text(list.name)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(isSelected ? Color.white : Color.brandInk)
                            .background(Capsule().fill(isSelected ? Color.brandAccent : Color.cardBackground))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

struct FriendItemDetailView: View {
    let item: FriendItem

    var body: some View {
        if item.modelContext == nil || item.isDeleted {
            ContentUnavailableView("Gift removed", systemImage: "gift")
        } else {
            GiftDetailContent(gift: item, listName: item.wishlist?.name) {
                GiftCoordinationSection(item: item)
                    .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(item.title)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if let link = item.link {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: link)
                    }
                }
            }
        }
    }
}
