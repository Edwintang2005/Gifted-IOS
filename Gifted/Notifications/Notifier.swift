//
//  Notifier.swift
//  Gifted
//
//  Turns other people's changes into local notifications, and schedules reminders
//  before friends' occasions. CKSyncEngine wakes the app with silent pushes when
//  something changes in iCloud, so these arrive even when Gifted isn't open.
//
//  A recipient is never told anything about their own gifts: circles about the user
//  are dropped before any event is raised, and friend events only cover other people's
//  wishlists.
//

import Foundation
import Observation
import os
import SwiftData
import UserNotifications

@Observable
final class Notifier: NSObject {
    enum Kind: String, CaseIterable, Identifiable {
        case friendGifts, circleActivity, occasions

        var id: Self { self }

        var title: String {
            switch self {
            case .friendGifts: "Friends\u{2019} new gifts"
            case .circleActivity: "Gift circle activity"
            case .occasions: "Occasion reminders"
            }
        }

        var defaultsKey: String { "notify.\(rawValue)" }

        /// On unless the user has turned it off in Settings.
        var isEnabled: Bool {
            UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
        }
    }

    private(set) var status: UNAuthorizationStatus = .notDetermined
    /// Set when the user taps a notification; the UI shows the Friends tab.
    var wantsFriendsTab = false

    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private let logger = Logger(subsystem: "com.edwintang.gifted", category: "Notifications")
    @ObservationIgnored private static let reminderPrefix = "occasion-"

    override init() {
        super.init()
        // Set early so a tap that launches the app is still handled.
        center.delegate = self
    }

    // MARK: - Permission

    func refreshStatus() async {
        status = await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            logger.error("Notification permission request failed: \(error)")
        }
        await refreshStatus()
    }

    /// Asks once, at a moment the value is obvious (after following a friend or
    /// starting a circle), rather than on first launch.
    func requestIfUndetermined() async {
        await refreshStatus()
        if status == .notDetermined { await requestAuthorization() }
    }

    // MARK: - Activity

    func post(_ events: [GiftEvent]) {
        for event in events {
            let message = NotificationMessage(event)
            guard message.kind.isEnabled else { continue }
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.body
            content.threadIdentifier = message.thread
            content.sound = .default
            center.add(UNNotificationRequest(identifier: message.identifier, content: content, trigger: nil))
        }
    }

    // MARK: - Occasion reminders

    /// Clears every scheduled and delivered notification, e.g. after deleting all data.
    func removeAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// Replaces all scheduled occasion reminders with ones for the current data.
    func rescheduleOccasionReminders(context: ModelContext, me: String?) async {
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(Self.reminderPrefix) })
        guard Kind.occasions.isEnabled else { return }

        for reminder in OccasionReminders.plan(UpcomingOccasions.load(from: context, me: me)) {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.threadIdentifier = "occasions"
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            do {
                try await center.add(UNNotificationRequest(
                    identifier: Self.reminderPrefix + reminder.id, content: content, trigger: trigger))
            } catch {
                logger.error("Couldn't schedule reminder: \(error)")
            }
        }
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run { wantsFriendsTab = true }
    }
}

// MARK: - Wording

/// What a notification says for each event. Separate from delivery so it can be tested.
struct NotificationMessage: Equatable {
    var kind: Notifier.Kind
    var identifier: String
    var thread: String
    var title: String
    var body: String

    init(_ event: GiftEvent) {
        switch event {
        case let .friendAddedGifts(ownerName, friendName, titles):
            kind = .friendGifts
            // One notification per friend, replaced as they add more.
            identifier = "friend-\(ownerName)"
            thread = identifier
            title = titles.count == 1 ? "\(friendName) added a gift" : "\(friendName) added \(titles.count) gifts"
            body = ListFormatter.localizedString(byJoining: Array(titles.prefix(3)))
                + (titles.count > 3 ? " and more" : "")

        case let .circleClaim(circleKey, circleTitle, memberName, itemTitle, isSplit):
            kind = .circleActivity
            identifier = "claim-\(circleKey)-\(itemTitle)"
            thread = "circle-\(circleKey)"
            title = circleTitle
            body = isSplit ? "\(memberName) started a split for \(itemTitle). Chip in?"
                           : "\(memberName) is getting \(itemTitle)."

        case let .splitFullyPledged(circleKey, circleTitle, itemTitle):
            kind = .circleActivity
            identifier = "funded-\(circleKey)-\(itemTitle)"
            thread = "circle-\(circleKey)"
            title = circleTitle
            body = "\(itemTitle) is fully pledged."

        case let .circleMemberJoined(circleKey, circleTitle, memberName):
            kind = .circleActivity
            identifier = "joined-\(circleKey)-\(memberName)"
            thread = "circle-\(circleKey)"
            title = circleTitle
            body = "\(memberName) joined the gift circle."
        }
    }
}

/// Plans reminders before friends' occasions: two weeks and two days ahead, at 9am.
enum OccasionReminders {
    typealias Occasion = UpcomingOccasion

    struct Reminder: Equatable {
        var id: String
        var fireDate: Date
        var title: String
        var body: String
    }

    static let daysBefore = [14, 2]
    /// iOS keeps at most 64 pending notifications per app; leave room for others.
    static let limit = 40

    static func plan(lists: [Occasion], circles: [Occasion], now: Date = .now,
                     calendar: Calendar = .current) -> [Reminder] {
        plan(UpcomingOccasions.merge(lists: lists, circles: circles, calendar: calendar), now: now, calendar: calendar)
    }

    static func plan(_ occasions: [Occasion], now: Date = .now, calendar: Calendar = .current) -> [Reminder] {

        var reminders: [Reminder] = []
        for occasion in occasions {
            for days in daysBefore {
                guard let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: occasion.date)),
                      let fireDate = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                      fireDate > now
                else { continue }
                let when = days == 2 ? "in 2 days" : "in 2 weeks"
                let body: String
                switch occasion.claimedCount {
                case .some(0): body = "Nothing's been claimed in your gift circle yet."
                case .some(let count): body = "\(count) \(count == 1 ? "gift" : "gifts") claimed in your gift circle so far."
                case .none: body = "Have a look at what\u{2019}s on their list."
                }
                reminders.append(Reminder(id: "\(occasion.id)-\(days)", fireDate: fireDate,
                                          title: "\(occasion.title) is \(when)", body: body))
            }
        }
        return Array(reminders.sorted { $0.fireDate < $1.fireDate }.prefix(limit))
    }
}
