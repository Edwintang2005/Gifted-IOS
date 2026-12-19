//
//  CloudIdentity.swift
//  Gifted
//
//  This user's iCloud user record name. Gift circles use it to label "you" on claims
//  and pledges, and to recognise a circle that is about this user. It's cached so it's
//  known synchronously on later launches, before any circle data is fetched.
//
//  While it's unknown (signed out, a fresh install that hasn't reached iCloud yet, or
//  just after switching accounts) circles from other people are hidden, so a circle
//  about this user can never be shown before it's recognised.
//

import CloudKit
import Foundation
import Observation
import os

@Observable
final class CloudIdentity {
    private(set) var userRecordName: String?

    /// Called whenever the identity changes, including to nil.
    @ObservationIgnored var onChange: ((String?) -> Void)?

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
                // The cached name belongs to the previous account: forget it before
                // anything from the new account is shown, then look the new one up.
                reset()
                await refresh()
            }
        }
    }

    /// Looks the user up. Returns the identity, or nil if it isn't known.
    @discardableResult
    func refresh() async -> String? {
        do {
            let id = try await container.userRecordID()
            set(id.recordName)
        } catch let error as CKError where error.code == .notAuthenticated {
            set(nil)
        } catch {
            // Offline or similar: keep the cached value, which is only ever this account's.
            logger.error("Couldn't look up the iCloud user: \(error)")
        }
        return userRecordName
    }

    /// Forgets the identity, e.g. when the iCloud account changes.
    func reset() {
        set(nil)
    }

    private func set(_ name: String?) {
        if let name {
            defaults.set(name, forKey: Self.cacheKey)
            // The widget needs it too, to never show a circle about the user.
            AppConfig.sharedDefaults?.set(name, forKey: Self.cacheKey)
        } else {
            defaults.removeObject(forKey: Self.cacheKey)
            AppConfig.sharedDefaults?.removeObject(forKey: Self.cacheKey)
        }
        guard name != userRecordName else { return }
        userRecordName = name
        onChange?(name)
    }
}
