# Gifted audit — December 2026

A full review of the CloudKit rebuild (branch `main` at `ac01558`), covering bugs, functionality, design assumptions, release readiness and improvements. Four reviewers each covered one area: own-data sync, sharing and gift circles, screens and extensions, and design and release. The most important findings were then re-checked against the code.

How sure each finding is:
- **Checked**: re-read in the code after the review and confirmed.
- **Traced**: followed through the code by the reviewer, but not re-checked.
- **Device**: depends on CloudKit or iOS behaviour that only a real device can confirm.

**Status (19 December 2026):** the code fixes in section 1 are done (findings 1–10, plus Delete All My Data and the privacy and support links); see "Audit fixes" in [Roadmap.md](Roadmap.md). Still open from section 1: the two-account device test, and deploying the Production schema. Sections 2–6 are unchanged except where a fix also covered them. Line numbers refer to `ac01558`, from before the fixes.

---

## 1. Fix before release

### Data loss and privacy

| # | Issue | Where | Confidence |
|---|---|---|---|
| 1 | **The surprise guard fails open.** A circle about you is hidden only if your iCloud identity is already known (`if let me = …`, `visible(to: nil)` shows everything). On a fresh install or after an account switch, a recipient added by mistake sees the circle, its claims and its notifications until the next time the app comes to the foreground. A test asserts this fail-open behaviour. | `Gifted/Sync/CircleStore.swift:70`, `Gifted/Views/Circles/GiftCoordination.swift:54`, `Shared/UpcomingOccasions.swift:43`, `GiftedWidget/GiftedWidget.swift:68`, `Gifted/Sync/CloudIdentity.swift:50` | Checked |
| 2 | **Making a list private can delete it on another device.** Device B has an unsent edit to list L when device A makes L private. B skips applying the incoming record, so its `isPrivate` stays false. The deletion from the shared zone then matches L's derived zone, and L and every gift on it are deleted on B. B's change token has moved on, so the list never comes back on B. The same applies to a gift moved between lists. | `Gifted/Sync/OwnRecordStore.swift:73-95`, `:106-114` | Checked |
| 3 | **The same record name can exist in both zones.** A new device creates the shared default list before its first fetch, while the original device keeps that list private. The original device then sees the shared copy and flips the list to shared, so later edits to its gifts go to the zone friends can see. | `Shared/AppConfig.swift:17`, `Gifted/Library/Library.swift:57-63`, `Gifted/Views/WishlistScreen.swift:82` | Traced (timing-dependent) |
| 4 | **A gift added while its list goes private stays in the shared zone.** Nothing moves gifts whose record sits in a different zone from their list, so friends keep seeing the gift. | `Gifted/Sync/RecordMapping.swift:116`, `Gifted/Sync/OwnRecordStore.swift:82-114` | Traced (timing-dependent) |
| 5 | **"Archived" doesn't hide a list from friends.** Archived lists stay in the shared zone, and only friends' apps filter them out. The share sheet promises friends can't see them. | `Gifted/Views/ShareWishlistsSheet.swift:40`, `Gifted/Sync/RecordMapping.swift:91`, `Shared/FriendModels.swift:158` | Checked |
| 6 | **"Anyone with the link" is enabled for wishlists.** A forwarded link exposes every non-private list, including notes and photos. People who join by public link probably don't appear in "Friends who've joined". It also increases the App Review risk under guideline 1.2 (user-generated content). | `Gifted/Views/ShareWishlistsSheet.swift:131` | Checked (participant count: Device) |

### Wrong data

| # | Issue | Where | Confidence |
|---|---|---|---|
| 7 | **Numeric JSON-LD prices are read as 100×.** The capture `[0-9][0-9.,]*` takes the JSON comma, so `"price": 19.99,` parses as 1999. This affects the editor, the share extension, the Shortcut and "Refresh from Link", which overwrites the price without asking. The test covers only quoted prices. | `Shared/PageMetadataParser.swift:39`, `Shared/PriceParser.swift:19-25` | Checked |
| 8 | **Occasion dates shift by a day across time zones.** The occasion is stored as an absolute `Date` with the time of day it was picked. A Sydney 14 March shows as 13 March in London or Los Angeles, and countdowns, reminders and the widget all follow. | `Gifted/Views/OccasionSheet.swift:26,43`, `Shared/FriendModels.swift:122-128` | Checked |
| 9 | **Releasing or cancelling a split deletes by fixed record name with no ownership or change-tag check.** A stale second device can delete someone else's newer claim on the same gift. `release()` deletes only the pledges this device knows about, so other pledges survive, inflate later splits and can leave "Split It" failing every time. | `Gifted/Sync/CircleService.swift:176-189`, `:156-167`, `:217-226` | Checked (delete path), Traced (orphan effects) |
| 10 | **Failed uploads aren't retried until the next cold launch, and failed deletes never are.** With iCloud storage full, saves fail and are logged but not re-queued, and freeing space does nothing until the app is relaunched. A failed delete leaves the record on the server and visible to friends. | `Gifted/Sync/SyncManager.swift:394-402` | Checked |

### Release blockers (from the Roadmap; still open)
- The social layer has never run on two real iCloud accounts (Roadmap.md:95-98). **Test first** that a zone's `ownerName` equals the other user's `userRecordID().recordName`. Every surprise-privacy check relies on that equality, and Apple doesn't document it.
- The CloudKit schema hasn't been deployed to Production.
- There is no privacy policy or support link in the app or in App Store Connect.
- There is no "Delete All My Data". It is probably not required, since there's no account sign-up, but it should ship anyway.
- Roadmap.md:245 is out of date: the sample data is already Debug-only.

---

## 2. Other bugs

### Sync (own data)
- **Toggling private and back before the first move syncs** throws away the edits made in between. The conflict handler treats nil system fields as "never synced". It may also clear the photo, because it applies the image from the error's server record. `Gifted/Library/Library.swift:218-227`, `Gifted/Sync/OwnRecordStore.swift:146-166`. Traced.
- **A list deleted on one device while another adds a gift** leaves the gift orphaned on the server and visible to friends. On the first device it reappears under a placeholder list called "Wishlist". `Gifted/Sync/OwnRecordStore.swift:111-124`. Traced.
- **When a local edit wins a conflict, other fields are ignored.** For example, a newer photo from another device is never picked up. `Gifted/Sync/OwnRecordStore.swift:106-114`. Traced.
- **The sync engine is replaced inside its own account-change callback**, and events from the old engine aren't filtered out. A late `stateUpdate` can overwrite the new engine's state file. `Gifted/Sync/SyncManager.swift:229, 297-304`. Device.
- **Signing out of iCloud deletes every local list**, including edits that were never uploaded. `Gifted/Sync/SyncManager.swift:297-301`. Checked (design choice, but unguarded).
- **The default list comes back.** Delete "My Wishlist" and any fresh install recreates and uploads it. `Gifted/Library/Library.swift:57-63`. Traced.
- **Smaller issues:**
  - If the state file is lost, local copies overwrite the server.
  - A failed local save still advances the sync state.
  - A missing asset file clears the photo.
  - Temporary `upload-<id>.jpg` files are never deleted.
  - `lastSyncedAt` is set even when the sync cycle failed.
  - All record handling runs on the main actor, so a first sync of a large library will freeze the UI.

### Sharing and circles
- **A member's claims stay locked after they leave or are removed.** Only the claimer can release a claim. Let the organiser release any claim, and offer "release my claims" when leaving. `Gifted/Views/Circles/GiftCoordination.swift:199, 285`, `CircleView.swift:136`. Traced.
- **Members who don't follow the recipient see every claim as "No longer on their list"** and can't claim anything, with no explanation. `Gifted/Views/Circles/CircleView.swift:105-108`. Checked.
- **Any member can break a circle for everyone.** Editing `recipientOwnerName` on the circle record makes another member's app leave the circle, and deleting the circle record removes it for everyone. The claimer's identity is self-asserted rather than taken from `creatorUserRecordID`. `Gifted/Sync/CircleStore.swift:70, 108`. Traced.
- **Removing a friend and then re-accepting their invite can undo the re-join** if the queued zone delete is sent after the new accept. `Gifted/Sync/FriendsSync.swift:104-109, 225`. Device.
- **"Stop Sharing" on a circle leaves the organiser with a dead circle**, and inviting to it then always fails. `Gifted/Sync/CircleService.swift:109-111`. Traced.
- **Smaller issues:**
  - `startCircle` leaves an empty zone behind if creating the circle fails partway.
  - A failed delete when leaving a circle zone is only logged.
  - Members are identified by display name, so two people with the same name collide.
  - Claim snapshots keep the old price after the owner changes it.
  - `nameComponents` is often nil for participants, so member lists and "joined" notices may be empty in practice.

### Screens, extensions and notifications
- **The link fetcher downloads whole responses before truncating them**, with no content-type check and no limit on image size. Sharing a link to a video, PDF or huge image can exceed the share extension's memory limit. `Shared/LinkDetailsFetcher.swift:73-88`. Checked.
- **A fetched price is applied in the wrong currency** when the page gives no currency, so US$129 is saved as A$129. "Refresh from Link" applies this without confirming, and also replaces a photo the user chose. `Gifted/Views/ItemEditorView.swift:206`, `Gifted/Views/ItemDetailView.swift:90-97`. Traced.
- **Links typed without `https://` become `http://`**, which App Transport Security blocks, so no details are found. `Shared/LinkDetailsFetcher.swift:49-58`. Traced.
- **Price ranges and quantities parse badly**: "$1,299 - $1,499" gives 1299.001499, and "2x 15.00" gives 215. `Shared/PriceParser.swift:12`. Traced (scripted).
- **Reminders are rescheduled only when the app comes to the foreground.** Changes that arrive by background sync aren't scheduled, a removed friend's reminders can still fire, and yearly reminders stop if the app isn't opened. `Gifted/Notifications/Notifier.swift:97-117`, `Gifted/App/GiftedApp.swift:46-53`. Traced.
- **Pages cut at 2 MB mid-character, or not in UTF-8**, fall back to Latin-1 and show garbled titles. `Shared/LinkDetailsFetcher.swift:77`. Traced.
- **The share extension loads the full photo into memory** before downsampling. `GiftedShareExtension/ShareModel.swift:139-145`. Traced.
- **Deleting an item while "Refresh from Link" is running** updates a deleted model. `Gifted/Views/ItemDetailView.swift:83-108`. Traced.
- **The `PasteButton` closure is MainActor-isolated** and may be called off the main thread (Swift 6 trap). `Gifted/Views/ItemEditorView.swift:90`. Device.
- **The accent colour #4C9F94 fails contrast**: about 3.1:1 on white, against 4.5:1 needed. It's used for prices, countdowns and button text. `Shared/Theme.swift:22`. Traced.
- **Smaller issues:**
  - Imports can land in archived lists.
  - Save failures are silent, and the inbox entry is removed anyway.
  - The list total ignores quantity, and sorting by price mixes currencies.
  - The widget has a single timeline entry.
  - A 29 February date shows as 1 March in non-leap years.
  - A one-off date in the past is accepted.
  - The Shortcut can run past its time budget.
  - The editor doesn't warn about unsaved changes.
  - Onboarding pages don't scroll at large text sizes.
  - Nothing is ready for localisation.

---

## 3. Design assumptions

| Assumption | Verdict | What goes wrong |
|---|---|---|
| Everyone is on iPhone with iCloud | Largest product risk | One Android friend leaves a circle unable to cover the whole group. There's no web fallback. |
| Friends exist only through CKShare invites | Fine for small groups | Following is one-way. Nothing prompts the other person to share back. |
| A gifter needs two invites: the recipient's lists and the organiser's circle | Fragile | Without the wishlist invite, circle members can't claim anything (see "Sharing and circles"). |
| Circle invites are invite-only | Right for privacy | The invitee's Apple Account must match the email or phone the organiser typed. Expect "couldn't open that invite" support requests. |
| One zone-wide share for all non-private lists | Fine for 1.0 | There's no per-audience sharing, and adding it later means migrating zones. |
| The recipient is identified by `zone.ownerName == userRecordID().recordName` | Unverified | If the two strings differ, the recipient sees circles about themselves. **This is the first device test.** |
| Surprise privacy is enforced in the app, not on the server | Acceptable between friends | Until their app leaves, a recipient added by mistake has read access on the server. |
| One claim record per gift | Conflicts with `quantity` | A gift with quantity 3 can only be claimed once. |
| The organiser owns the circle zone | Weak | If the organiser deletes it or leaves, every claim and pledge is lost. There's no hand-over. |
| Circle members are trusted | Documented | Any member can edit or delete any record in the circle. |
| No server | Right for cost and privacy | Notifications rely on silent pushes, which iOS drops for force-quit apps. There are no price-drop alerts, crash telemetry or moderation. |
| Photos use the user's own iCloud quota | Fine (1200 px, JPEG 0.8) | A full quota stops sync, with no banner warning the user. |
| The SwiftData schema never changes | Risky after 1.0 | There's no `VersionedSchema`. A failed open is a `fatalError`, so the app crashes on every launch. |
| The store is in the app group and written during background pushes | Usually fine | It could cause `0xdead10cc` kills. Watch the TestFlight crash logs. |
| The Production schema is deployed by hand | Process risk | Any field never saved from a Debug build will be missing in Production. |

---

## 4. Release readiness

Already correct:
- The privacy manifests are accurate. UserDefaults is the only required-reason API in use.
- `ITSAppUsesNonExemptEncryption = NO` is set.
- The camera usage string is present.
- "Data Not Collected" is defensible for the privacy label.
- The app works without an account.
- `aps-environment = development` is normal, because App Store export re-signs it. Check it on the first archive.

To do:
- Convert the app icon from JPEG to PNG, and consider dark and tinted variants.
- Add the invite thumbnail asset. Today it is always nil.
- Write App Review notes and record a demo video. Reviewers can't try friends or circles with a single account.
- Decide on public links (finding 6).
- Settle the reviewer-flagged spoofed Safari User-Agent and its hard-coded `en-AU`.

---

## 5. Code health and tests

Strengths:
- `Library` is the single write path.
- The record stores (own records, friends, circles) are pure and testable.
- `CircleCloud` is a protocol with a fake for tests.
- The share extension is decoupled from the app through the file inbox.
- About 70 tests in total.

Untested critical behaviour:
- `SyncManager`: account changes, its error branches, the retry and edit-count logic, and `prepareShare`.
- `FriendsSync.accept`, leaving, and the sign-out wipe.
- `LiveCircleCloud`. The fake encodes assumed server behaviour.
- Identity when it is nil or stale. The current test asserts fail-open.
- Zone moves with unsent edits (findings 2–4).
- Numeric JSON-LD prices (finding 7).
- Notifier scheduling, and the widget timeline.
- Store migration.
- There are no UI tests.

Structure:
- `Shared/` is compiled into three targets instead of being a package.
- `SyncManager` and `FriendsSync` duplicate the state and reset code.
- `UserDefaults` keys are repeated as string literals.
- `ShareInvitations` and `CloudSharingPresenter` keep static mutable state.
- Tests run inside the app and rely on a single environment check to stay away from the real store.

Build setup:
- There is no CI.
- The generated `.xcodeproj` is committed and can drift from `project.yml`.
- The Xcode and XcodeGen versions aren't pinned.
- The build number is hard-coded.

---

## 6. Recommended plan

**Before TestFlight** (code fixes done 19 December 2026; steps 1 and 8's schema deploy remain)
1. Run the two-account device test, starting with the identity equality.
2. Make the surprise guard fail closed (#1):
   - Resolve identity before accepting a circle invite.
   - Hide circles from the shared database while identity is unknown.
   - Clear the cached identity on account change.
   - Re-run "leave circles about me" whenever identity changes.
3. Fix zone handling (#2–4):
   - Decide a record's zone from its archived system fields, not from `isPrivate`.
   - Always adopt the server's zone, even when a local edit wins.
   - Move child gifts left behind in the old zone.
   - Create the default list only after the first fetch.
4. Fix the price regex (#7) and store occasions as calendar dates (#8).
5. Make circle deletes conditional, and tie pledges to their claim (#9).
6. Re-queue unsynced changes on every sync, and keep a record of pending deletes (#10).
7. Archive: either move archived lists to the private zone or reword the share sheet. Decide on public links (#5, #6).
8. Add privacy and support links, and Delete All My Data. Deploy the Production schema.

**Soon after 1.0**
- Add a `VersionedSchema` and a recovery screen in place of the `fatalError`.
- Limit download size in the link fetcher and stream share-extension images.
- Upgrade typed `http` links to `https`.
- Show a preview before "Refresh from Link" applies changes.
- Reschedule reminders after background sync. Add a day-of reminder.
- Let the organiser release any claim. Explain the "needs the wishlist invite" state.
- Make claims respect quantity.
- Prompt "Share yours back" after accepting an invite.
- Deep-link notifications to the specific circle, friend or list.
- Darken the accent colour for text.
- Add a string catalogue, CI with XcodeGen and the tests, and a small UI smoke-test suite.

**Later**
- A web or read-only view for friends not on iPhone.
- Lists shared with different groups of friends.
- Export.
- Organiser hand-over for circles.
- iPad.
