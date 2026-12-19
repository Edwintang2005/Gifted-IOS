//
//  CloudIdentity.swift
//  Gifted
//
//  This user's iCloud user record name. Gift circles use it to label "you" on claims
//  and pledges, and to recognise a circle that is about this user. It's cached so it's
//  known synchronously on later launches, before any circle data is fetched.
//

import CloudKit
import Foundation
import Observation
import os

@Observable
final class CloudIdentity {
    private(set) var userRecordName: String?

    @ObservationIgnored private lazy var container = CKContainer(identifier: AppConfig.cloudKitContainerID)
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let logger = Logger(subsystem: "com.edwintang.gifted", category: "Identity")
    @ObservationIgnored private static let cacheKey = AppConfig.userRecordNameKey

    init(defaults: UserDefaults = .standard, userRecordName: String? = nil) {
        self.defaults = defaults
        self.userRecordName = userRecordName ?? defaults.string(forKey: Self.cacheKey)
    }

    /// Looks the user up and keeps watching for account changes.
    func start() {
        Task {
            await refresh()
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged) {
                await refresh()
            }
        }
    }

    func refresh() async {
        do {
            let id = try await container.userRecordID()
            userRecordName = id.recordName
            defaults.set(id.recordName, forKey: Self.cacheKey)
            // The widget needs it too, to never show a circle about the user.
            AppConfig.sharedDefaults?.set(id.recordName, forKey: Self.cacheKey)
        } catch let error as CKError where error.code == .notAuthenticated {
            userRecordName = nil
            defaults.removeObject(forKey: Self.cacheKey)
            AppConfig.sharedDefaults?.removeObject(forKey: Self.cacheKey)
        } catch {
            // Offline or similar: keep the cached value.
            logger.error("Couldn't look up the iCloud user: \(error)")
        }
    }
}
