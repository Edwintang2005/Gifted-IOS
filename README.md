# Gifted App

A wishlist app for iPhone, written in SwiftUI. Save things you'd love to receive by pasting a product link, sharing a page from Safari, or snapping a photo. Your wishlists sync across your devices with iCloud, you can invite friends to see them, and friends can quietly coordinate who's buying what in gift circles. Gifted reminds you before friends' birthdays and lets you know when they add something new.

Supports: iPhone, iOS 17.0+

# Screenshots

<table>
  <tr>
    <td align="center"><img src="Screenshots/home.png" width="230" alt="A wishlist with a birthday countdown"><br><sub>Your wishlist, with an occasion countdown</sub></td>
    <td align="center"><img src="Screenshots/gift.png" width="230" alt="A gift's details"><br><sub>A gift, marked most wanted</sub></td>
    <td align="center"><img src="Screenshots/add-gift.png" width="230" alt="Adding a gift"><br><sub>Add a gift from a link or photo</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="Screenshots/friends.png" width="230" alt="Friends and gift circles"><br><sub>Friends and your gift circles</sub></td>
    <td align="center"><img src="Screenshots/friend-profile.png" width="230" alt="A friend's wishlist with claimed and split badges"><br><sub>A friend's list: what's claimed or split</sub></td>
    <td align="center"><img src="Screenshots/split.png" width="230" alt="Splitting a gift with other gifters"><br><sub>Split a gift with other gifters</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="Screenshots/gift-circle.png" width="230" alt="A gift circle"><br><sub>A gift circle the recipient can't see</sub></td>
    <td align="center"><img src="Screenshots/search.png" width="230" alt="Search across gifts"><br><sub>Search your and your friends' gifts</sub></td>
    <td align="center"><img src="Screenshots/widget.png" width="230" alt="Home screen widget"><br><sub>Upcoming occasions widget</sub></td>
  </tr>
</table>

<sub>Shown with the app's built-in sample data (launch with `-seedSampleData`).</sub>

# Significance

This app started as the project I used to learn Git, AWS and UI/UX design. Undertaken as a passion project, it is designed to mitigate the social awkwardness of trying to figure out what someone wants come gift-giving season. Users update it as they find products they would like, either by snapping a photo for a quick add or by importing website links.

The original version ran on AWS Amplify. Version 2 replaces it with CloudKit, so there are no accounts to create or servers to run.

# Architecture

| Folder | What's in it |
|---|---|
| `Shared/` | Code compiled into both the app and the share extension: SwiftData models, the share-extension inbox, link/price parsing, image downsizing. |
| `Gifted/Library/` | `Library`: every change to wishlists and items goes through here, so it's saved locally and queued for iCloud in one place. |
| `Gifted/Sync/` | `SyncManager` (your lists ↔ private database, plus creating the share) and `OwnRecordStore` (its record handling: zones, applying fetched records, conflicts), `FriendsSync` and `FriendStore` (friends' lists from the shared database), the gift-circle layer (`CircleService`, `CircleStore`, `CircleRecords`, `CloudIdentity`), and the model ↔ CKRecord mapping. |
| `Gifted/Intents/` | The "Add to Gifted" App Intent for Shortcuts and Siri. |
| `Gifted/Notifications/` | `GiftEvents` (changes worth telling the user about, raised while applying fetched records) and `Notifier` (local notifications and occasion reminders). |
| `Gifted/Views/` | SwiftUI screens. |
| `GiftedShareExtension/` | "Share → Gifted" from Safari, shopping apps or Photos. |
| `GiftedWidget/` | The "Upcoming Occasions" home and lock screen widget. |
| `GiftedTests/` | Unit tests (Swift Testing). |

- **Local first.** Data lives in a SwiftData store in the app group container. The app works fully offline and without an iCloud account.
- **Sync.** `CKSyncEngine` mirrors the store into a custom zone (`Wishlists`) in the user's private iCloud database. Keeping all of a user's lists in one zone lets them be shared as a whole. Private lists live in a second zone (`PrivateWishlists`) that's never shared.
- **Friends.** Sharing uses one zone-wide `CKShare`: an invite gives read-only access to all of the owner's wishlists. Invites are sent and managed with the system `UICloudSharingController`. Opening an invite link reaches `SceneDelegate`, then `FriendsSync`, which accepts it and mirrors that friend's zone from the shared database into separate read-only models (`Friend`, `FriendWishlist`, `FriendItem`). They're kept apart from your own models because record names are only unique within one person's zone.
- **Gift circles.** Each circle is its own zone, owned by the organiser and shared, invite-only and read-write, with the other gifters, never with the recipient. Claims and pledges are saved straight to iCloud by `CircleService`, so a claim race is settled by the server. The sync engines route circle records to `CircleStore` by zone name. If a circle ever reaches its own recipient, their app leaves it without showing anything. See [Roadmap.md](Roadmap.md#phase-3-gift-circles) for details.
- **Share extension.** The extension doesn't write to the database or talk to iCloud. It drops each saved item into an `Inbox` folder in the app group, and the app imports and uploads them the next time it becomes active.

# Building

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). After adding or removing files, or changing settings, regenerate it:

```bash
xcodegen generate
```

Before the first device build, open the project in Xcode, select the **Gifted** target, go to **Signing & Capabilities**, and check that the iCloud container `iCloud.com.edwintang.gifted` and the app group `group.com.edwintang.gifted` are registered and ticked. The **GiftedShareExtension** and **GiftedWidget** targets need the same app group. These identifiers are also in `Shared/AppConfig.swift`.

To fill an empty store with sample gifts, a pretend friend and a sample gift circle in a Debug build, add `-seedSampleData` to the scheme's launch arguments.

Development builds use CloudKit's **Development** environment, while TestFlight and App Store builds use **Production**. Before testing sharing over TestFlight, deploy the schema to Production in the [CloudKit Console](https://icloud.developer.apple.com). Two people can only share with each other when both are running builds that use the same environment.

# Roadmap

1. ~~Remove Amplify; local wishlist with iCloud sync; share extension~~
2. ~~Share wishlists with friends via invite links~~
3. ~~Gift circles: claim gifts or split them with other gifters, hidden from the recipient~~
4. ~~Notifications, occasions, search and polish~~
4b. ~~Private lists, archiving, widget, Shortcut~~
5. Release

See [Roadmap.md](Roadmap.md) for the detailed plan, open questions and known issues.

# Credits
Credits given to:
- Roger Yao for Code contributions and UI/UX design assistance
- Michelle Zhang for UI/UX insight
- Saf Basha and the wonderful team at Project Academy for insights and advice
