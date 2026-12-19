//
//  AddGiftIntent.swift
//  Gifted
//
//  "Add to Gifted" for Shortcuts and Siri. Give it a product link (or some text that
//  contains one, e.g. from a share-sheet shortcut) and it fills in the name, photo and
//  price from the page. Like the share extension, it drops the gift into the app group
//  inbox, which the app imports and uploads the next time it's opened.
//

import AppIntents
import Foundation

struct AddGiftIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Gifted"
    static let description = IntentDescription(
        "Adds a gift to your wishlist from a product link, filling in its name, photo and price.")
    static let openAppWhenRun = false

    @Parameter(title: "Link or text containing a link")
    var input: String

    @Parameter(title: "Name", description: "Used if the page doesn't give one.")
    var name: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$input) to Gifted") {
            \.$name
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = LinkDetailsFetcher.url(from: input) else {
            throw AddGiftError.noLink
        }
        let details = await LinkDetailsFetcher.fetch(url)
        let title = details.title ?? name ?? url.host() ?? "Gift"
        let entry = InboxEntry(
            title: title,
            price: details.price,
            currencyCode: details.currencyCode ?? Locale.current.currency?.identifier ?? "AUD",
            link: url
        )
        try Inbox().add(entry, imageData: details.imageData)
        // The intent runs inside the app, which may already be open; import now if so.
        NotificationCenter.default.post(name: .giftedInboxChanged, object: nil)
        return .result(dialog: "Added \u{201C}\(title)\u{201D} to Gifted.")
    }
}

nonisolated enum AddGiftError: Error, CustomLocalizedStringResourceConvertible {
    case noLink

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noLink: "That doesn\u{2019}t contain a web link. Share a product page or paste its address."
        }
    }
}

/// Makes the action show up in Shortcuts and Siri without any setup.
nonisolated struct GiftedShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddGiftIntent(),
            phrases: [
                "Add to \(.applicationName)",
                "Add a gift to \(.applicationName)",
            ],
            shortTitle: "Add Gift",
            systemImageName: "gift"
        )
    }
}
