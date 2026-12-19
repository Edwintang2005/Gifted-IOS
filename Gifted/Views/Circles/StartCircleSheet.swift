//
//  StartCircleSheet.swift
//  Gifted
//
//  Starts a gift circle for a friend, then opens the sharing screen to invite the
//  other people buying for them.
//

import CloudKit
import SwiftUI

struct StartCircleSheet: View {
    let friend: Friend

    @Environment(CircleService.self) private var circles
    @Environment(SyncManager.self) private var sync
    @Environment(Notifier.self) private var notifier
    @Environment(\.dismiss) private var dismiss
    @AppStorage("profileName") private var profileName = ""

    @State private var occasion = "Birthday"
    @State private var hasDate = false
    @State private var date = Calendar.current.date(byAdding: .month, value: 1, to: .now) ?? .now
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var created: (circle: GiftCircle, share: CKShare)?

    private var trimmedName: String { profileName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedOccasion: String { occasion.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if let created {
                    createdView(created.circle)
                } else {
                    form
                }
            }
            .onAppear(perform: prefillFromWishlist)
            .navigationTitle("New Gift Circle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: created == nil ? .cancellationAction : .confirmationAction) {
                    Button(created == nil ? "Cancel" : "Done") {
                        // Once a circle exists, its activity is worth hearing about.
                        if created != nil { Task { await notifier.requestIfUndetermined() } }
                        dismiss()
                    }
                }
            }
        }
    }

    private func createdView(_ circle: GiftCircle) -> some View {
        ContentUnavailableView {
            Label("Circle created", systemImage: "checkmark.circle.fill")
        } description: {
            Text("Invite the other people buying for \(circle.recipientName). You can invite more people any time from the circle.")
        } actions: {
            Button("Invite Gifters", action: presentSharing)
                .buttonStyle(.borderedProminent)
        }
    }

    private var form: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "gift.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.brandGradient)
                    Text("Gift circle for \(friend.displayName)")
                        .font(.title2.bold())
                        .foregroundStyle(Color.brandInk)
                    Text("Invite the other people buying for \(friend.displayName). In the circle you can claim gifts so nobody doubles up, and split the expensive ones. \(friend.displayName) never sees the circle.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            Section("Occasion") {
                TextField("Birthday, Christmas…", text: $occasion)
                Toggle("Date", isOn: $hasDate.animation())
                if hasDate {
                    DatePicker("Date", selection: $date, in: Date.now..., displayedComponents: .date)
                }
            }

            Section {
                TextField("Your name", text: $profileName)
                    .textContentType(.givenName)
            } header: {
                Text("Your name")
            } footer: {
                Text("Shown to the other gifters next to your claims and pledges.")
            }

            Section {
                Button(action: create) {
                    HStack {
                        Text("Create & Invite Gifters")
                        Spacer()
                        if isCreating { ProgressView() }
                    }
                }
                .disabled(trimmedName.isEmpty || trimmedOccasion.isEmpty || isCreating
                          || sync.account != .available)
            } footer: {
                if sync.account != .available {
                    Text("Sign in to iCloud to start a gift circle.")
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else {
                    Text("If someone else has already started a circle for \(friend.displayName), ask them to invite you instead so everyone sees the same claims.")
                }
            }
        }
    }

    private func create() {
        isCreating = true
        errorMessage = nil
        Task {
            defer { isCreating = false }
            do {
                created = try await circles.startCircle(
                    for: friend, occasion: trimmedOccasion, occasionDate: hasDate ? date : nil, myName: trimmedName)
                presentSharing()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Starts from the friend's soonest occasion, if one of their lists has a date.
    private func prefillFromWishlist() {
        let next = friend.activeWishlists
            .compactMap { list in list.nextOccasion.map { (list.name, $0) } }
            .min { $0.1 < $1.1 }
        guard let (name, nextDate) = next else { return }
        occasion = name
        date = nextDate
        hasDate = true
    }

    private func presentSharing() {
        guard let created else { return }
        CloudSharingPresenter.present(
            share: created.share, container: sync.cloudContainer,
            itemTitle: CircleSharing.inviteTitle(for: created.circle),
            permissions: CloudSharingPresenter.circlePermissions)
    }
}

enum CircleSharing {
    /// The invite message title. Only people the organiser invites ever see it.
    static func inviteTitle(for circle: GiftCircle) -> String {
        "\(circle.recipientName)\u{2019}s \(circle.occasion) gift circle"
    }
}
