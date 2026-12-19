//
//  GiftCoordination.swift
//  Gifted
//
//  The claim / split controls on a friend's gift, the pledge sheet, and the small
//  status badges shown on friends' gift cards.
//

import SwiftData
import SwiftUI

// MARK: - Status

/// Where a gift stands within one circle.
enum GiftStatus: Equatable {
    case open
    case claimed(by: String, isMe: Bool, isBought: Bool)
    case split(pledged: Decimal, price: Decimal?, currencyCode: String, isBought: Bool)

    init(claim: CircleClaim?, me: String?) {
        guard let claim else {
            self = .open
            return
        }
        switch claim.claimMode {
        case .solo:
            self = .claimed(by: claim.memberName, isMe: claim.memberID == me, isBought: claim.isBought)
        case .split:
            self = .split(pledged: claim.pledgedTotal, price: claim.itemPrice,
                          currencyCode: claim.currencyCode, isBought: claim.isBought)
        }
    }

    /// Short text for a gift card badge, or nil when there's nothing to show.
    var badge: (text: String, systemImage: String)? {
        switch self {
        case .open:
            return nil
        case .claimed(_, let isMe, let isBought):
            if isBought { return ("Bought", "checkmark.seal.fill") }
            return (isMe ? "You're getting this" : "Claimed", "hand.raised.fill")
        case .split(let pledged, let price, _, let isBought):
            if isBought { return ("Bought", "checkmark.seal.fill") }
            guard let price, price > 0 else { return ("Splitting", "person.2.fill") }
            let percent = min(100, Int((NSDecimalNumber(decimal: pledged / price).doubleValue * 100).rounded()))
            return ("Split \u{00B7} \(percent)%", "person.2.fill")
        }
    }
}

extension Sequence where Element == GiftCircle {
    /// Circles to show this user: real ones, never a circle about the user themselves,
    /// and none of other people's while the user's identity is unknown.
    func visible(to me: String?) -> [GiftCircle] {
        filter { $0.isVisible(to: me) }
    }
}

struct GiftStatusBadge: View {
    let status: GiftStatus

    var body: some View {
        if let badge = status.badge {
            Label(badge.text, systemImage: badge.systemImage)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundStyle(.white)
                .background(Capsule().fill(Color.brandInk.opacity(0.85)))
                .padding(8)
        }
    }
}

// MARK: - Controls on a friend's gift

struct GiftCoordinationSection: View {
    let item: FriendItem

    @Environment(CircleService.self) private var circleService
    @Environment(CloudIdentity.self) private var identity
    @Query(sort: \GiftCircle.createdAt) private var allCircles: [GiftCircle]
    @AppStorage("profileName") private var profileName = ""

    @State private var busy = false
    @State private var errorMessage: String?
    @State private var pledge: PledgeRequest?
    @State private var showingStartCircle = false
    /// Decided once on appear, so the name field doesn't vanish after the first letter.
    @State private var askForName = false

    private struct PledgeRequest: Identifiable {
        enum Kind { case startSplit(GiftCircle), chipIn(CircleClaim) }
        let id = UUID()
        let kind: Kind
    }

    private var me: String? { identity.userRecordName }
    private var myName: String { profileName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var circles: [GiftCircle] {
        guard let owner = item.friend?.ownerName else { return [] }
        return allCircles.visible(to: me).filter { $0.recipientOwnerName == owner }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gift circles")
                .font(.headline)
                .foregroundStyle(Color.brandInk)

            // Shown up here so it's never hidden behind the tab bar.
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            if item.isReceived {
                card {
                    Label("\(item.friend?.displayName ?? "They") already received this.", systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if circles.isEmpty {
                noCircleCard
            } else {
                if askForName {
                    TextField("Your name, shown to other gifters", text: $profileName)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.givenName)
                        .submitLabel(.done)
                }
                ForEach(circles) { circle in
                    circleCard(circle)
                }
            }

        }
        .disabled(busy)
        .overlay { if busy { ProgressView() } }
        .onAppear { askForName = myName.isEmpty }
        .sheet(isPresented: $showingStartCircle) {
            if let friend = item.friend { StartCircleSheet(friend: friend) }
        }
        .sheet(item: $pledge) { request in
            pledgeSheet(for: request)
        }
    }

    // MARK: Cards

    private var noCircleCard: some View {
        card {
            Text("Buying this for \(item.friend?.displayName ?? "them")? Start a gift circle with the other gifters to claim it or split the cost. They'll never know.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Start a Gift Circle", systemImage: "person.3.fill") { showingStartCircle = true }
                .buttonStyle(.bordered)
        }
    }

    private func circleCard(_ circle: GiftCircle) -> some View {
        let claim = circle.claim(forItem: item.recordName)
        return card {
            HStack {
                Label(circle.occasion, systemImage: "gift")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandInk)
                Spacer()
                if let date = circle.occasionDay {
                    Text(date, format: .dateTime.day().month())
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            switch GiftStatus(claim: claim, me: me) {
            case .open:
                Text("Nobody's claimed this yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("I'll Get This") {
                        run { try await circleService.claim(GiftSnapshot(item), in: circle, myName: myName) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Split It") { pledge = PledgeRequest(kind: .startSplit(circle)) }
                        .buttonStyle(.bordered)
                }
                .disabled(myName.isEmpty)

            case .claimed(let name, let isMe, let isBought):
                Label(isMe ? "You're getting this" : "\(name) is getting this",
                      systemImage: isBought ? "checkmark.seal.fill" : "hand.raised.fill")
                    .font(.subheadline.weight(.medium))
                if isBought {
                    Text("Bought").font(.footnote).foregroundStyle(.secondary)
                }
                if isMe, let claim {
                    HStack {
                        Button(isBought ? "Not Bought Yet" : "Mark as Bought") {
                            run { try await circleService.setBought(claim, !isBought) }
                        }
                        .buttonStyle(.bordered)
                        Button("Release", role: .destructive) {
                            run { try await circleService.release(claim) }
                        }
                        .buttonStyle(.bordered)
                    }
                }

            case .split(let pledged, let price, let currencyCode, let isBought):
                if let claim { splitDetails(claim, pledged: pledged, price: price,
                                            currencyCode: currencyCode, isBought: isBought) }
            }
        }
    }

    @ViewBuilder
    private func splitDetails(_ claim: CircleClaim, pledged: Decimal, price: Decimal?,
                              currencyCode: String, isBought: Bool) -> some View {
        let isBuyer = claim.memberID == me
        let mine = claim.contributions.first { $0.memberID == me }

        Text(isBuyer ? "You're buying this, split with others"
                     : "\(claim.memberName) is buying this, split with others")
            .font(.subheadline.weight(.medium))
        if let price, price > 0 {
            ProgressView(value: min(1, NSDecimalNumber(decimal: pledged / price).doubleValue))
                .tint(Color.brandAccent)
            Text("\(pledged.formatted(.currency(code: currencyCode))) of \(price.formatted(.currency(code: currencyCode))) pledged")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        ForEach(claim.contributions.sorted { $0.createdAt < $1.createdAt }) { contribution in
            let isMine = contribution.memberID == me
            HStack {
                Text(isMine ? "You" : contribution.memberName)
                Spacer()
                Text(contribution.amount, format: .currency(code: contribution.currencyCode))
                    .monospacedDigit()
                // The contributor or the buyer can record that the money's been paid.
                if isMine || isBuyer {
                    Button {
                        run { try await circleService.setPaid(contribution, !contribution.isPaid) }
                    } label: {
                        Image(systemName: contribution.isPaid ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(contribution.isPaid ? "Paid" : "Not paid yet")
                } else if contribution.isPaid {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }

        if isBought {
            Label("Bought", systemImage: "checkmark.seal.fill").font(.footnote)
        }

        HStack {
            if mine == nil {
                Button("Chip In") { pledge = PledgeRequest(kind: .chipIn(claim)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(myName.isEmpty)
            } else {
                Button("Change Amount") { pledge = PledgeRequest(kind: .chipIn(claim)) }
                    .buttonStyle(.bordered)
                if !isBuyer {
                    Button("Withdraw", role: .destructive) {
                        run { try await circleService.withdrawPledge(from: claim) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            if isBuyer {
                Button(isBought ? "Not Bought Yet" : "Mark as Bought") {
                    run { try await circleService.setBought(claim, !isBought) }
                }
                .buttonStyle(.bordered)
            }
        }
        if isBuyer {
            Button("Cancel Split", role: .destructive) {
                run { try await circleService.release(claim) }
            }
            .font(.footnote)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: Pledging

    @ViewBuilder
    private func pledgeSheet(for request: PledgeRequest) -> some View {
        switch request.kind {
        case .startSplit(let circle):
            PledgeSheet(title: "Split \u{201C}\(item.title)\u{201D}",
                        message: "You'll buy the gift and the others chip in. How much are you putting in?",
                        currencyCode: item.currencyCode, price: item.price, othersPledged: 0, current: nil) { amount in
                run { try await circleService.startSplit(GiftSnapshot(item), in: circle, myAmount: amount, myName: myName) }
            }
        case .chipIn(let claim):
            let mine = claim.contributions.first { $0.memberID == me }
            PledgeSheet(title: "Chip in for \u{201C}\(claim.itemTitle)\u{201D}",
                        message: "\(claim.memberName) is buying it. How much are you putting in?",
                        currencyCode: claim.currencyCode, price: claim.itemPrice,
                        othersPledged: claim.pledgedTotal - (mine?.amount ?? 0), current: mine?.amount) { amount in
                run { try await circleService.pledge(amount, to: claim, myName: myName) }
            }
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

// MARK: - Pledge sheet

struct PledgeSheet: View {
    let title: String
    let message: String
    let currencyCode: String
    let price: Decimal?
    let othersPledged: Decimal
    let current: Decimal?
    let onSubmit: (Decimal) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private var amount: Decimal? { PriceParser.parse(text).flatMap { $0 > 0 ? $0 : nil } }
    private var remaining: Decimal? { price.map { max(0, $0 - othersPledged) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(message).foregroundStyle(.secondary)
                    HStack {
                        Text(currencyCode).foregroundStyle(.secondary)
                        TextField("Amount", text: $text)
                            .keyboardType(.decimalPad)
                            .font(.title2.weight(.semibold))
                    }
                    if let remaining, remaining > 0 {
                        Button("The rest: \(remaining.formatted(.currency(code: currencyCode)))") {
                            text = "\(remaining)"
                        }
                    }
                } footer: {
                    if let amount, let remaining, amount > remaining {
                        Text("That's more than the \(remaining.formatted(.currency(code: currencyCode))) still needed. You can still pledge it.")
                            .foregroundStyle(.orange)
                    } else if let price {
                        Text("\(othersPledged.formatted(.currency(code: currencyCode))) of \(price.formatted(.currency(code: currencyCode))) pledged by others.")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pledge") {
                        if let amount { onSubmit(amount) }
                        dismiss()
                    }
                    .disabled(amount == nil)
                }
            }
            .onAppear {
                if let current { text = "\(current)" }
            }
        }
        .presentationDetents([.medium])
    }
}
