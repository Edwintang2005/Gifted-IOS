//
//  GiftedApp.swift
//  Gifted
//
//  Created by Edwin Tang on 3/12/2022.
//

import SwiftData
import SwiftUI
import UIKit
import WidgetKit

@main
struct GiftedApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    private let modelContainer: ModelContainer
    @State private var sync: SyncManager
    @State private var library: Library
    @State private var friends: FriendsSync
    @State private var identity: CloudIdentity
    @State private var circles: CircleService
    @State private var notifier: Notifier

    init() {
        let container: ModelContainer
        if AppEnvironment.isRunningTests {
            // Unit tests run inside the app; keep them away from the real store and iCloud.
            container = GiftedSchema.makeInMemoryContainer()
        } else {
            do {
                container = try GiftedSchema.makeContainer()
            } catch {
                fatalError("Couldn't open the Gifted database: \(error)")
            }
        }
        let sync = SyncManager(modelContext: container.mainContext)
        let library = Library(context: container.mainContext, sync: sync)
        #if DEBUG
        // Sample circles are organised by "someone else", so are only shown once there's
        // an identity; simulators often have none.
        let sampleIdentity = ProcessInfo.processInfo.arguments.contains("-seedSampleData")
            ? UserDefaults.standard.string(forKey: AppConfig.userRecordNameKey) ?? "_sample_me" : nil
        let identity = CloudIdentity(userRecordName: sampleIdentity)
        #else
        let identity = CloudIdentity()
        #endif
        let friends = FriendsSync(modelContext: container.mainContext, identity: identity)
        let circles = CircleService(context: container.mainContext, cloud: LiveCircleCloud(), identity: identity)
        let notifier = Notifier()
        sync.identity = identity
        // Friends' and circle changes may change what the widget shows, too.
        sync.onEvents = { events in
            notifier.post(events)
            WidgetCenter.shared.reloadAllTimelines()
        }
        friends.onEvents = { events in
            notifier.post(events)
            WidgetCenter.shared.reloadAllTimelines()
        }
        // Circles about the user are left as soon as it's known who the user is, and
        // everything showing circles is refreshed whenever that changes.
        identity.onChange = { me in
            friends.leaveCirclesAboutMe()
            WidgetCenter.shared.reloadAllTimelines()
            Task { await notifier.rescheduleOccasionReminders(context: container.mainContext, me: me) }
        }

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedSampleData") {
            SampleData.seedIfEmpty(library)
            SampleData.seedFriendIfNone(container.mainContext)
            SampleData.seedCircleIfNone(container.mainContext)
        }
        #endif

        if !AppEnvironment.isRunningTests {
            identity.start()
            sync.start()
            friends.start()
            ShareInvitations.handler = { metadata in
                Task { await friends.accept(metadata) }
            }
        }

        self.modelContainer = container
        _sync = State(initialValue: sync)
        _library = State(initialValue: library)
        _friends = State(initialValue: friends)
        _identity = State(initialValue: identity)
        _circles = State(initialValue: circles)
        _notifier = State(initialValue: notifier)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(.brandAccent)
                .environment(sync)
                .environment(library)
                .environment(friends)
                .environment(identity)
                .environment(circles)
                .environment(notifier)
        }
        .modelContainer(modelContainer)
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard !AppEnvironment.isRunningTests else { return }
            if phase == .background { WidgetCenter.shared.reloadAllTimelines() }
            guard phase == .active else { return }
            library.importInbox()
            Task {
                await identity.refresh()
                await sync.syncNow()
                await friends.syncNow()
                friends.leaveCirclesAboutMe()
                await notifier.refreshStatus()
                await notifier.rescheduleOccasionReminders(context: modelContainer.mainContext,
                                                           me: identity.userRecordName)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }
}

enum AppEnvironment {
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // CKSyncEngine listens for its own silent pushes once the app is registered.
        application.registerForRemoteNotifications()
        return true
    }

    /// Routes opened invite links to SceneDelegate.
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}
