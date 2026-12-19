//
//  SettingsView.swift
//  Gifted
//

import SwiftData
import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(SyncManager.self) private var sync
    @Environment(Notifier.self) private var notifier
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Status")
                        Spacer()
                        Label(accountText, systemImage: accountIcon)
                            .foregroundStyle(sync.account == .available ? Color.brandAccent : .secondary)
                    }
                    if sync.account == .available {
                        if let lastSyncedAt = sync.lastSyncedAt {
                            LabeledContent("Last Synced") {
                                Text(lastSyncedAt, format: .relative(presentation: .named))
                            }
                        }
                        if let error = sync.lastError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                    Button {
                        Task { await sync.syncNow() }
                    } label: {
                        HStack {
                            Text("Sync Now")
                            if sync.isSyncing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(sync.account != .available || sync.isSyncing)
                } header: {
                    Text("iCloud")
                } footer: {
                    Text(accountFooter)
                }

                notificationsSection

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.versionString)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await sync.refreshAccountStatus()
                await notifier.refreshStatus()
            }
        }
    }

    @ViewBuilder
    private var notificationsSection: some View {
        Section {
            switch notifier.status {
            case .notDetermined:
                Button("Turn On Notifications") { Task { await notifier.requestAuthorization() } }
            case .denied:
                Button("Allow in Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            default:
                ForEach(Notifier.Kind.allCases) { kind in
                    NotificationToggle(kind: kind)
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text(notifier.status == .denied
                 ? "Notifications are off for Gifted in the Settings app."
                 : "When friends add gifts, when someone claims or splits a gift in your circles, and before friends\u{2019} occasions. You\u{2019}re never told anything about your own gifts.")
        }
    }

    private var accountText: String {
        switch sync.account {
        case .available: "Syncing"
        case .noAccount: "Not Signed In"
        case .restricted: "Restricted"
        case .temporarilyUnavailable: "Needs Attention"
        case .unknown: "Checking…"
        }
    }

    private var accountIcon: String {
        switch sync.account {
        case .available: "checkmark.icloud"
        case .noAccount, .restricted: "xmark.icloud"
        case .temporarilyUnavailable, .unknown: "icloud"
        }
    }

    private var accountFooter: String {
        switch sync.account {
        case .noAccount:
            "Sign in to iCloud in the Settings app to keep your wishlists on all your devices. Until then they're saved on this device only."
        case .restricted:
            "iCloud is restricted on this device, so your wishlists are saved on this device only."
        case .temporarilyUnavailable:
            "Your Apple Account needs attention. Open the Settings app and sign in again; your wishlists will sync once that's done."
        default:
            "Your wishlists are stored in your private iCloud account. Only friends you invite can see them."
        }
    }
}

private extension Bundle {
    var versionString: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

private struct NotificationToggle: View {
    let kind: Notifier.Kind
    @AppStorage private var isOn: Bool
    @Environment(Notifier.self) private var notifier
    @Environment(\.modelContext) private var modelContext
    @Environment(CloudIdentity.self) private var identity

    init(kind: Notifier.Kind) {
        self.kind = kind
        _isOn = AppStorage(wrappedValue: true, kind.defaultsKey)
    }

    var body: some View {
        Toggle(kind.title, isOn: $isOn)
            .onChange(of: isOn) {
                // Reminders are scheduled ahead of time, so update them straight away.
                if kind == .occasions {
                    Task {
                        await notifier.rescheduleOccasionReminders(context: modelContext, me: identity.userRecordName)
                    }
                }
            }
    }
}
