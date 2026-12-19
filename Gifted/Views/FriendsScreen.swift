//
//  FriendsScreen.swift
//  Gifted
//
//  Friends whose wishlists this user can see. A friend appears here after the user
//  opens that friend's invite link.
//

import SwiftData
import SwiftUI

struct FriendsScreen: View {
    @Environment(FriendsSync.self) private var friendsSync
    @Environment(CloudIdentity.self) private var identity
    @Query(sort: \Friend.displayName) private var friends: [Friend]
    @Query(sort: \GiftCircle.createdAt) private var allCircles: [GiftCircle]

    @State private var showingShareSheet = false
    @State private var friendToRemove: Friend?

    var body: some View {
        List {
            Section {
                GradientTitle(text: "Friends")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }

            if friendsSync.isJoining {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Opening your friend's wishlists…")
                    }
                }
            }
            if let error = friendsSync.lastError {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }
            if let notice = friendsSync.notice {
                Section {
                    Label(notice, systemImage: "eye.slash")
                    Button("OK") { friendsSync.clearNotice() }
                }
            }

            if !upcomingCircles.isEmpty {
                Section("Gift Circles") {
                    ForEach(upcomingCircles) { circle in
                        NavigationLink(value: circle) {
                            CircleRow(circle: circle)
                        }
                    }
                }
            }
            if !pastCircles.isEmpty {
                Section {
                    DisclosureGroup("Past circles (\(pastCircles.count))") {
                        ForEach(pastCircles) { circle in
                            NavigationLink(value: circle) {
                                CircleRow(circle: circle)
                            }
                        }
                    }
                }
            }

            if !friends.isEmpty {
                Section(circles.isEmpty ? "" : "Friends") {
                    ForEach(friends) { friend in
                        NavigationLink(value: friend) {
                            FriendRow(friend: friend)
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) { friendToRemove = friend }
                        }
                    }
                }
            }
        }
        .overlay {
            if friends.isEmpty && circles.isEmpty && !friendsSync.isJoining {
                emptyState
            }
        }
        .navigationTitle("Friends")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Invite Friends", systemImage: "person.badge.plus") { showingShareSheet = true }
            }
        }
        // Registered here, at the root of the tab's stack, so every screen in it can link to these.
        .navigationDestination(for: Friend.self) { friend in
            FriendProfileView(friend: friend)
        }
        .navigationDestination(for: FriendItem.self) { item in
            FriendItemDetailView(item: item)
        }
        .navigationDestination(for: GiftCircle.self) { circle in
            CircleView(circle: circle)
        }
        .sheet(isPresented: $showingShareSheet) {
            ShareWishlistsSheet()
        }
        .confirmationDialog(
            "Remove \(friendToRemove?.displayName ?? "friend")?",
            isPresented: Binding(get: { friendToRemove != nil }, set: { if !$0 { friendToRemove = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let friend = friendToRemove { friendsSync.remove(friend) }
            }
        } message: {
            Text("You'll stop seeing their wishlists. They'd need to invite you again.")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No friends yet", systemImage: "person.2")
        } description: {
            Text("When a friend sends you their Gifted invite link, open it and their wishlists will show up here.")
        } actions: {
            Button("Invite Friends") { showingShareSheet = true }
                .buttonStyle(.borderedProminent)
        }
    }
}

extension FriendsScreen {
    private var circles: [GiftCircle] {
        allCircles.visible(to: identity.userRecordName)
            .sorted { ($0.occasionDate ?? .distantFuture) < ($1.occasionDate ?? .distantFuture) }
    }

    /// Circles whose occasion was more than a day ago are tucked away.
    private func isPast(_ circle: GiftCircle) -> Bool {
        guard let date = circle.occasionDate else { return false }
        return Occasion.daysUntil(date) < -1
    }

    private var upcomingCircles: [GiftCircle] { circles.filter { !isPast($0) } }
    private var pastCircles: [GiftCircle] { circles.filter(isPast).reversed() }
}

private struct CircleRow: View {
    let circle: GiftCircle

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "gift.fill")
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(.brandGradient))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(circle.recipientName)\u{2019}s \(circle.occasion)")
                    .font(.headline)
                    .foregroundStyle(Color.brandInk)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        let claimed = "\(circle.claims.count) claimed"
        guard let date = circle.occasionDate else { return claimed }
        return "\(Occasion.countdown(to: date)) \u{00B7} \(claimed)"
    }
}

private struct FriendRow: View {
    let friend: Friend

    var body: some View {
        HStack(spacing: 14) {
            FriendAvatar(name: friend.displayName, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.displayName)
                    .font(.headline)
                    .foregroundStyle(Color.brandInk)
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var summary: String {
        // The next occasion is the most useful thing to know about a friend.
        let next = friend.activeWishlists
            .compactMap { list in list.nextOccasion.map { (list.name, $0) } }
            .min { $0.1 < $1.1 }
        if let (name, date) = next {
            return "\(name) \(Occasion.countdown(to: date))"
        }
        let lists = friend.activeWishlists.count
        let gifts = friend.items.filter(\.isOnActiveList).count
        return "\(lists) \(lists == 1 ? "list" : "lists") · \(gifts) \(gifts == 1 ? "gift" : "gifts")"
    }
}

struct FriendAvatar: View {
    let name: String
    var size: CGFloat = 40

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(.brandGradient))
            .accessibilityHidden(true)
    }

    private var initials: String {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }
}
