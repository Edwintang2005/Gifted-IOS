//
//  CircleView.swift
//  Gifted
//
//  One gift circle: who's in it, what's been claimed or split, and what you owe.
//

import SwiftData
import SwiftUI

struct CircleView: View {
    let circle: GiftCircle

    @Environment(CircleService.self) private var circleService
    @Environment(CloudIdentity.self) private var identity
    @Environment(SyncManager.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @Query private var friendItems: [FriendItem]
    @Query private var friends: [Friend]

    @State private var busy = false
    @State private var errorMessage: String?
    @State private var confirmingLeave = false

    private var me: String? { identity.userRecordName }

    var body: some View {
        if circle.modelContext == nil || circle.isDeleted {
            ContentUnavailableView("Circle ended", systemImage: "person.3",
                                   description: Text("This gift circle has been deleted or you've left it."))
        } else {
            content
        }
    }

    private var claims: [CircleClaim] {
        circle.claims.sorted { $0.createdAt < $1.createdAt }
    }

    private var recipient: Friend? {
        friends.first { $0.ownerName == circle.recipientOwnerName }
    }

    private func friendItem(for claim: CircleClaim) -> FriendItem? {
        friendItems.first {
            $0.recordName == claim.itemRecordName && $0.friend?.ownerName == circle.recipientOwnerName
        }
    }

    private var content: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(circle.occasion, systemImage: "gift.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.brandAccent)
                    GradientTitle(text: "For \(circle.recipientName)")
                    if let date = circle.occasionDay {
                        Text("\(date.formatted(.dateTime.weekday(.wide).day().month())) \u{00B7} \(Occasion.countdown(to: date))")
                            .foregroundStyle(.secondary)
                    }
                    Text(circle.isOrganisedByMe ? "You organise this circle" : "Organised by \(circle.organiserName)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
            }

            Section {
                if circle.memberNames.isEmpty {
                    Text("Members appear here once they've joined.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(circle.memberNames, id: \.self) { name in
                        Label(name, systemImage: "person.fill")
                    }
                }
                if circle.isOrganisedByMe {
                    Button("Invite Gifters", systemImage: "person.badge.plus", action: invite)
                }
            } header: {
                Text("Members")
            } footer: {
                Text("\(circle.recipientName) can't see this circle.")
            }

            if let summary = mySummary {
                Section("Your part") {
                    Text(summary)
                }
            }

            Section("Gifts") {
                if claims.isEmpty {
                    Text("Nothing claimed yet. Open \(circle.recipientName)\u{2019}s wishlist to claim a gift or start a split.")
                        .foregroundStyle(.secondary)
                    if let recipient {
                        NavigationLink(value: recipient) {
                            Label("\(circle.recipientName)\u{2019}s Wishlists", systemImage: "gift")
                        }
                    }
                } else {
                    ForEach(claims) { claim in
                        if let item = friendItem(for: claim) {
                            NavigationLink(value: item) { ClaimRow(claim: claim, me: me, isOrphaned: false) }
                        } else {
                            ClaimRow(claim: claim, me: me, isOrphaned: true)
                        }
                    }
                }
            }

            Section {
                Button(circle.isOrganisedByMe ? "Delete Circle" : "Leave Circle", role: .destructive) {
                    confirmingLeave = true
                }
            } footer: {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
        }
        .disabled(busy)
        .overlay { if busy { ProgressView() } }
        .navigationTitle("\(circle.recipientName)\u{2019}s \(circle.occasion)")
        .toolbarTitleDisplayMode(.inline)
        .confirmationDialog(
            circle.isOrganisedByMe ? "Delete this circle for everyone?" : "Leave this circle?",
            isPresented: $confirmingLeave, titleVisibility: .visible
        ) {
            Button(circle.isOrganisedByMe ? "Delete Circle" : "Leave Circle", role: .destructive, action: leave)
        } message: {
            Text(circle.isOrganisedByMe
                 ? "All claims and pledges in it will be deleted for every member."
                 : "You'll stop seeing its claims. Your own claims and pledges stay for the others.")
        }
    }

    /// e.g. "You're getting 2 gifts ($239.00) and have pledged $40.00 to splits, $40.00 not yet paid."
    private var mySummary: String? {
        guard let me else { return nil }
        let mySolo = claims.filter { $0.claimMode == .solo && $0.memberID == me }
        let myPledges = claims.flatMap(\.contributions).filter { $0.memberID == me }
        guard !mySolo.isEmpty || !myPledges.isEmpty else { return nil }

        var parts: [String] = []
        if !mySolo.isEmpty {
            let gifts = "\(mySolo.count) \(mySolo.count == 1 ? "gift" : "gifts")"
            parts.append("You're getting \(gifts)\(Self.totalText(mySolo.compactMap { claim in claim.itemPrice.map { (claim.currencyCode, $0) } }))")
        }
        if !myPledges.isEmpty {
            let pledged = Self.totalText(myPledges.map { ($0.currencyCode, $0.amount) }, bare: true)
            let unpaid = myPledges.filter { !$0.isPaid }
            var text = "You've pledged \(pledged) to splits"
            if !unpaid.isEmpty {
                text += ", \(Self.totalText(unpaid.map { ($0.currencyCode, $0.amount) }, bare: true)) not yet paid"
            }
            parts.append(text)
        }
        return parts.joined(separator: ". ") + "."
    }

    /// Totals amounts per currency, e.g. "$120.00" or "$120.00 + US$40.00".
    private static func totalText(_ amounts: [(String, Decimal)], bare: Bool = false) -> String {
        guard !amounts.isEmpty else { return "" }
        let byCurrency = Dictionary(grouping: amounts, by: \.0)
            .mapValues { $0.reduce(Decimal.zero) { $0 + $1.1 } }
        let text = byCurrency.sorted { $0.key < $1.key }
            .map { $0.value.formatted(.currency(code: $0.key)) }
            .joined(separator: " + ")
        return bare ? text : " (\(text))"
    }

    private func invite() {
        run {
            let share = try await circleService.inviteShare(for: circle)
            CloudSharingPresenter.present(
                share: share, container: sync.cloudContainer,
                itemTitle: CircleSharing.inviteTitle(for: circle),
                permissions: CloudSharingPresenter.circlePermissions)
        }
    }

    private func leave() {
        run {
            try await circleService.leave(circle)
            dismiss()
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await action()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct ClaimRow: View {
    let claim: CircleClaim
    let me: String?
    let isOrphaned: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(claim.itemTitle)
                    .font(.headline)
                    .foregroundStyle(Color.brandInk)
                    .lineLimit(2)
                Spacer()
                if let price = claim.formattedPrice {
                    Text(price).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text(statusText)
                .font(.subheadline)
                .foregroundStyle(claim.isBought ? Color.brandAccent : .secondary)
            if isOrphaned {
                Label("No longer on their list", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    private var statusText: String {
        let who = claim.memberID == me ? "You" : claim.memberName
        switch claim.claimMode {
        case .solo:
            return claim.isBought ? "\(who) bought it" : "\(who) \(who == "You" ? "are" : "is") getting it"
        case .split:
            let people = claim.contributions.count
            let pledged = claim.pledgedTotal.formatted(.currency(code: claim.currencyCode))
            let base = "Split by \(people) \(people == 1 ? "person" : "people") \u{00B7} \(pledged) pledged"
            return claim.isBought ? "\(base) \u{00B7} bought by \(who == "You" ? "you" : who)" : base
        }
    }
}
