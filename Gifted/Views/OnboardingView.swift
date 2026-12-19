//
//  OnboardingView.swift
//  Gifted
//
//  Shown once, on first launch: the three things worth knowing.
//

import SwiftUI

struct OnboardingView: View {
    let onFinish: () -> Void

    @State private var page = 0

    private struct Page {
        let symbol: String
        let title: String
        let text: String
    }

    private let pages = [
        Page(symbol: "gift.fill", title: "Keep a wishlist",
             text: "Paste a product link and Gifted fills in the name, photo and price. Or snap a photo of something you spot in a shop."),
        Page(symbol: "square.and.arrow.up", title: "Add from anywhere",
             text: "On any product page, tap Share and choose Gifted. It\u{2019}s added to your list next time you open the app."),
        Page(symbol: "person.2.fill", title: "Share with friends",
             text: "Invite friends to see your lists. Buying for someone? Start a gift circle with the other gifters to claim and split gifts. They\u{2019}ll never see it."),
    ]

    var body: some View {
        VStack(spacing: 24) {
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { index in
                    let page = pages[index]
                    VStack(spacing: 20) {
                        Image(systemName: page.symbol)
                            .font(.system(size: 72))
                            .foregroundStyle(.brandGradient)
                            .accessibilityHidden(true)
                        Text(page.title)
                            .font(.largeTitle.bold())
                            .foregroundStyle(Color.brandInk)
                            .multilineTextAlignment(.center)
                        Text(page.text)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 32)
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button {
                if page < pages.count - 1 {
                    withAnimation { page += 1 }
                } else {
                    onFinish()
                }
            } label: {
                Text(page < pages.count - 1 ? "Next" : "Get Started")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 32)

            Button("Skip", action: onFinish)
                .opacity(page < pages.count - 1 ? 1 : 0)
                .padding(.bottom)
        }
        .padding(.top, 40)
        .background(Color(.systemGroupedBackground))
    }
}
