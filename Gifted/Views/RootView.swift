//
//  RootView.swift
//  Gifted
//

import SwiftData
import SwiftUI

struct RootView: View {
    enum Tab: Hashable {
        case mine, friends, search
    }

    @Environment(FriendsSync.self) private var friends
    @Environment(Notifier.self) private var notifier
    @Environment(Library.self) private var library
    @Environment(CloudIdentity.self) private var identity
    @Environment(\.modelContext) private var modelContext
    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding = false
    @State private var tab: Tab = .mine

    var body: some View {
        @Bindable var notifier = notifier
        TabView(selection: $tab) {
            NavigationStack {
                WishlistScreen()
            }
            .tabItem { Label("My Lists", systemImage: "gift") }
            .tag(Tab.mine)

            NavigationStack {
                FriendsScreen()
            }
            .tabItem { Label("Friends", systemImage: "person.2") }
            .tag(Tab.friends)

            NavigationStack {
                SearchScreen()
            }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }
            .tag(Tab.search)
        }
        // Opening a friend's invite link lands on the Friends tab.
        .onChange(of: friends.isJoining) { _, joining in
            if joining {
                tab = .friends
            } else if friends.lastError == nil {
                // Just followed someone: now notifications are worth asking about.
                Task { await notifier.requestIfUndetermined() }
            }
        }
        // Reminders scheduled before permission was granted may not have stuck.
        .onChange(of: notifier.status) { _, status in
            if status == .authorized {
                Task { await notifier.rescheduleOccasionReminders(context: modelContext, me: identity.userRecordName) }
            }
        }
        // A gift added by the "Add to Gifted" Shortcut while the app is open.
        .onReceive(NotificationCenter.default.publisher(for: .giftedInboxChanged)) { _ in
            library.importInbox()
        }
        // The widget links here.
        .onOpenURL { url in
            if url.scheme == "gifted", url.host() == "friends" { tab = .friends }
        }
        // Every notification is about friends or circles.
        .onChange(of: notifier.wantsFriendsTab) { _, wants in
            if wants {
                tab = .friends
                notifier.wantsFriendsTab = false
            }
        }
        .fullScreenCover(isPresented: Binding(get: { !hasSeenOnboarding && !AppEnvironment.isRunningTests },
                                              set: { if !$0 { hasSeenOnboarding = true } })) {
            OnboardingView { hasSeenOnboarding = true }
        }
    }
}
