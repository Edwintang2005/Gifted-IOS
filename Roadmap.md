# Gifted Roadmap

Where the CloudKit rebuild stands and what comes next. For how the app is built today, see the [README](README.md).

## Status

| Phase | What | State |
|---|---|---|
| 0 | Remove Amplify, move to your own team and bundle IDs, iOS 17+, XcodeGen | Done |
| 1 | Solo wishlist: local SwiftData store, iCloud sync with `CKSyncEngine`, add from link/photo, share extension | Done |
| 2 | Invite friends to see your wishlists (zone-wide `CKShare`); Friends tab | Done (assumed working; confirm with the two-device checklist below) |
| 3 | Gift circles: claim gifts and split costs, hidden from the recipient | Built and unit tested, **not yet tested with real iCloud accounts** |
| 4 | Notifications, occasions, search and polish | Built and unit tested, **notifications not yet tested on real devices** |
| 4b | Private lists, archiving, widget, Shortcut | Built and unit tested, **not yet tested on real devices** |
| Audit | "Before TestFlight" fixes from [Audit.md](Audit.md) | Done and unit tested, **not yet tested on real devices** |
| 5 | Release: TestFlight and App Store | Planned |

## Before phase 3: confirm phase 2 works

Claims in phase 3 point at items in a friend's shared zone, so sharing has to work before anything is built on top of it.

- [ ] Run the two-account test on real devices (both Debug builds, so both use the Development environment):
  1. On device A: My Lists → invite button → enter a name → Invite Friends → Copy Link.
  2. Open the link on device B. Gifted should switch to Friends and show A's lists.
  3. Add, edit and delete a gift on A; each change should appear on B within a few seconds.
  4. Change a photo on A; B should get the new image.
  5. Remove the friend on B, and separately Stop Sharing on A; A's lists should disappear from B.
  6. Sign out of iCloud on B; friends' data should be wiped.
- [ ] Open the invite link with Gifted closed (cold launch) as well as already running.
- [ ] Open your own invite link and check you get the "That's your own invite link" message.
- [ ] Check what the invite looks like in Messages; the thumbnail is currently missing (see Known issues).

## Phase 3: Gift circles

**Goal:** friends of a recipient work out who's buying what, and split expensive gifts, without the recipient ever seeing it. This was the feature the original app never finished.

**State:** built, with 16 new unit tests, and checked in the simulator with sample data. **Not yet tested with real iCloud accounts** (see the checklist below).

### How it works

Anyone in a CloudKit share can read everything in it, and a zone's owner can always read it. So claims can't live in the recipient's zone next to their wishlist. Each circle is its own zone, owned by the organiser and shared only with the other gifters:

```
Alice's private DB              Bob's private DB (Bob organises)
└─ Wishlists zone ──share──►    └─ Circle-<uuid> zone ──share (invite-only, read-write)──► Carol, Dan
   (Bob, Carol, Dan read)          ├─ GiftCircle        "circle"
                                   ├─ GiftClaim         "claim-<item>"          one per gift
                                   └─ GiftContribution  "contrib-<item>-<user>" one per person per split
```

- **Claim or split:** a gift is either claimed by one person ("I'll Get This") or split. In a split, whoever starts it buys the gift and the others pledge amounts. Contributors or the buyer can tick off who has paid. No money moves inside the app.
- **Claim races:** because there's exactly one claim record per gift, if two people claim at the same moment the second save is rejected by iCloud. That person sees "Carol has already claimed this", with Carol's claim shown.
- **Writes go straight to iCloud** (`CircleService`), not through the offline queue, so a claim is only shown once the server has accepted it. Circle actions therefore need a connection. The two sync engines still fetch everyone else's changes: the private database for circles you organise, the shared database for circles you've joined. Both route records by zone name (`ZoneKind`).
- **Snapshots:** a claim keeps a copy of the gift's title and price, so it still reads sensibly if the recipient deletes the gift, or if a member doesn't follow the recipient's wishlist.
- **Code:** `Gifted/Sync/CircleRecords.swift` (schema), `CircleStore.swift` (applies fetched records), `CircleService.swift` (actions), `CloudIdentity.swift` (who "you" are); screens are in `Gifted/Views/Circles/`.

### How the recipient is kept out

1. Circle shares are invite-only (no "anyone with the link"), so a forwarded invite can't let anyone else in.
2. The share's title is a generic "A Gifted surprise circle". The recipient's name only appears in the invite message the organiser sends to the people they choose.
3. If the recipient joins anyway, for example because someone invited them by mistake, their app sees it's a circle about them. It deletes the circle locally, leaves the share, and shows "Someone's planning a surprise for you, so Gifted left that circle without showing you anything." This happens when the circle arrives, and again at launch in case the user's identity wasn't known yet.
4. As a last safety net, the UI never shows a circle whose recipient is the current user.

### Decisions made (open to change)

| Question | Decision |
|---|---|
| Several circles for one recipient | Allowed. Starting a circle suggests asking for an invite to an existing one instead. Gift badges show the first claim found across your circles. |
| Finding other gifters | The organiser invites people with the standard sharing screen (Messages, Mail). |
| Gift deleted by the recipient | The claim stays and is labelled "No longer on their list". |
| Over-pledging | Warns, doesn't block. |
| Releasing | The claimer can release a claim; the buyer can cancel a split, which removes all its pledges; contributors can withdraw their own pledge. A split with no pledges left is removed. |
| Leaving | Members can leave. If the organiser deletes the circle, it's deleted for everyone. |
| After the occasion | Nothing automatic yet; archiving is in phase 4. |

### Before phase 4: test circles with three people

Use three iPhones (or iPhones plus simulators) signed into different iCloud accounts, all on Debug builds (Development environment): **A** is the recipient, **B** organises, **C** joins.

- [ ] B and C both follow A's wishlists (phase 2).
- [ ] B: A's profile → Start a Gift Circle → Create & Invite Gifters → invite C. C opens the link and sees the circle under Friends → Gift Circles.
- [ ] B claims gift 1; C sees "B is getting this" and a "Claimed" badge on the card.
- [ ] B and C both tap "I'll Get This" on gift 2 at the same moment; one wins and the other sees "… has already claimed this".
- [ ] C starts a split on gift 3; B chips in; both see the progress bar; ticking "paid" shows for both.
- [ ] **Privacy:** A's app shows nothing anywhere: no circle, no badges.
- [ ] **Privacy:** B adds A to the circle on purpose. A opens the invite: A's app leaves it, shows the surprise notice, and never displays the circle. B sees that A isn't a member.
- [ ] A deletes gift 1 from their list; the circle shows it as "No longer on their list".
- [ ] C leaves; B deletes the circle; it disappears for everyone.
- [ ] Before TestFlight: deploy the new record types (`GiftCircle`, `GiftClaim`, `GiftContribution`) to Production (see Phase 5).

## Phase 4: Notifications, occasions and polish

**State:** built, with 17 new unit tests, and checked in the simulator (light, dark and accessibility text sizes). Notifications **haven't been tested on real devices**, where the hard part is the silent iCloud push that wakes the app.

### What's in it

- **Occasions:** each list can have a date (tap the list name → Occasion Date…), which repeats yearly by default. It shows as a countdown on your list, on friends' profiles and in the Friends tab. Starting a gift circle pre-fills the friend's next occasion.
- **Gift details:** "Most wanted" (a star; friends see these first), quantity, and "Mark as Received". Received gifts sink to the bottom, and friends see "Received" with no claim buttons.
- **Refresh from Link:** in a gift's More menu. It updates the price and photo from the shop page, keeps your own name for the gift, and says what changed.
- **Notifications,** each with its own switch in Settings:
  - **Friends' new gifts:** one notification per friend, updated as they add more. Only gifts added after you started following them, so following someone doesn't flood you.
  - **Gift circle activity:** someone claims a gift or starts a split, a split is fully pledged, or someone joins. Only for circles you were already in, never your own actions, and never anything from a circle about you.
  - **Occasion reminders:** two weeks and two days before a friend's occasion, at 9am. If you're in a circle for it, the reminder says how much is claimed instead.
  - **Permission** is asked at a useful moment (after following a friend or creating a circle), not on first launch. Tapping a notification opens the Friends tab.
  - **How it works:** `FriendStore` and `CircleStore` report events while applying fetched changes (`Gifted/Notifications/GiftEvents.swift`), and `Notifier` turns them into local notifications. iCloud's silent pushes wake the app to fetch them.
- **Search tab:** searches your gifts and every friend's by title or notes. With nothing typed, it shows friends' most-wanted and recently added gifts.
- **Onboarding:** three pages on first launch.
- **Past circles:** circles whose date has passed move into a collapsed "Past circles" group.
- **Polish:**
  - The gradient title is lifted in dark mode so it's readable on black.
  - Gift grids switch to one column and longer titles at accessibility text sizes.
  - Countdowns use one wording everywhere.
  - Low-contrast labels are fixed.

### Before phase 5: test notifications on real devices

Two phones on Debug builds, signed into different iCloud accounts. A follows B; both allow notifications.

- [ ] B adds a gift; A gets "B added a gift" within a minute or so, with A's app closed.
- [ ] A follows a new friend C who already has gifts; A gets **no** notification for C's existing gifts.
- [ ] In a circle, B claims a gift; A is notified. A's own claims don't notify A.
- [ ] A split reaching its price notifies the circle.
- [ ] B gives a list a date 15 days away; A sees the countdown, and a reminder is scheduled for tomorrow at 9am (check in Settings → Notifications, or wait).
- [ ] **Privacy:** the recipient of a circle gets no circle notifications, ever.

Silent pushes are best-effort: iOS can delay them (Low Power Mode, a force-quit app), so some notifications may arrive late. That's expected.

## Phase 4b: Private lists, archiving, widget and Shortcut

**State:** built, with 9 new unit tests, and checked in the simulator. The widget was added to a simulator home screen and shows live data. Not yet tested across real devices.

- **Private lists:** list menu → Make Private / Show to Friends. A private list and its gifts live in a second iCloud zone (`PrivateWishlists`) that's never shared, so friends can't see them. Making a list private moves its records: they're deleted from the shared zone and created in the private one, under the same names. A deletion only removes a local copy that's still in the zone it was deleted from, so the user's other devices never lose a list that just moved. Moving a gift between a shared and a private list moves its record the same way.
- **Archiving:** list menu → Archive List. Archived lists are tucked into an "Archived" sub-menu, and (since the audit fixes) move to the private zone like private lists, so friends can't see them at all. Unarchive brings one back.
- **Widget:** "Upcoming Occasions", in small and medium home screen sizes plus rectangular and inline lock screen sizes. It counts down to friends' occasions and circle dates, including how many gifts are claimed. It reads the app's store from the app group, refreshes after each sync and just after midnight, and opens the Friends tab when tapped. The user's iCloud identity is shared with it through the app group, so it never shows a circle about the user.
- **"Add to Gifted" Shortcut:** an App Intent, available in Shortcuts and Siri without setup. Give it a link, or text containing one (e.g. from a share-sheet shortcut); it fills in the details from the page and drops the gift into the share-extension inbox. If the app is open, the gift appears straight away.
- **Code:** `Gifted/Sync/OwnRecordStore.swift` now holds the record-handling logic that used to live untested in `SyncManager`. `Shared/UpcomingOccasions.swift` is used by both reminders and the widget, so they agree. The theme moved to `Shared/` so the widget matches the app.

### Before phase 5: test on real devices

- [ ] Make a list private on device 1: it disappears from a friend's device, and stays intact (with photos) on your device 2.
- [ ] Make it shared again: the friend sees it again.
- [ ] Archive a list: the friend no longer sees it; their reminders for it stop.
- [ ] Add the widget; after a friend adds an occasion and you open Gifted, the widget updates.
- [ ] Shortcuts app: run "Add to Gifted" with a product link; the gift appears in the app.

## Audit fixes (December 2026)

The "Before TestFlight" items from [Audit.md](Audit.md), done and covered by 20 new unit tests (84 in total).

- **Surprise circles fail closed.** Someone else's circle is shown, notified about, reminded of or put in the widget only once the user's iCloud identity is known and the circle isn't about them. A circle invite is only accepted after the identity is confirmed. On an account change the cached identity is cleared straight away, and circles about the user are left whenever the identity changes.
- **Zone moves are safe across devices.** Each list and gift remembers where its server copy is (its archived system fields), separately from where it belongs.
  - A move made on another device wins, even when this device has unsent edits. The edits are kept and re-sent to the new zone instead of the list being deleted.
  - Records found in the wrong zone are moved to where they belong. This covers a gift added on one device while another made its list private, and lists archived before archiving went private.
  - Making a list private and shared again before syncing no longer loses edits.
- **First sync on a new device fetches before it sends,** so an empty default list can't land beside, or on top of, the user's real one. An unneeded default list is then dropped.
- **Retries:** saves that failed (e.g. iCloud full) are re-queued on every sync. Failed deletes are remembered and retried, so friends don't keep seeing deleted gifts. Events from a replaced sync engine are ignored.
- **Archived lists go private:** see Phase 4b. Wishlist records now carry an `isPrivate` field, because the zone alone no longer says whether a list is private.
- **Invite-only sharing:** "anyone with the link" is gone, and existing shares are switched to invite-only the next time sharing is opened.
- **Gift circles:** releasing a gift (or cancelling a split) first checks the claim on the server is still the same one, so a device that hasn't caught up can't delete someone else's newer claim. Each claim has a `claimID`; pledges carry it, are saved together with the claim, and fail if the split has been cancelled. Leftover pledges from an earlier claim no longer count towards a new one.
- **Prices:** numeric JSON-LD prices (`"price": 19.99,`) were read as 1999, and are now read correctly. Ranges ("$1,299 - $1,499") take the first price.
- **Occasion dates** are stored as a calendar day (midday UTC), so 14 March is 14 March for friends in every time zone. Older dates are read as before. 29 February birthdays fall on the 28th in other years.
- **Settings:** Delete All My Data, plus Privacy Policy ([PRIVACY.md](PRIVACY.md)) and Help & Feedback links.

### Before TestFlight: test on real devices

Use Debug builds on every device: a Debug build uses the Development environment and a TestFlight build uses Production, so they can't see each other's shares. A share whose zone never appears after accepting usually means the devices are on different environments.

First of all, on two accounts, A and B:

- [ ] B follows A, then starts a circle for A and adds A by mistake. A must never see it. If A does, the identity check is wrong: a friend's zone owner name doesn't match their own `userRecordID().recordName`, and the recipient check needs redesigning before anything ships.

Then:

- [ ] On a fresh install signed into an account with a private default list, the list stays private, with no second "My Wishlist".
- [ ] Rename a list on device 2 while offline, make it private on device 1, then bring device 2 online. The list survives on both, private, with the new name.
- [ ] Archive a list: it disappears from a friend's device. Unarchive it: it comes back.
- [ ] Two members: B releases a gift on one device while C claims it. B's other, stale device then taps Release: C's claim stays.
- [ ] A friend in Los Angeles sees the same occasion date as the owner in Sydney.
- [ ] Delete All My Data on a test account: lists, shares and organised circles are gone from iCloud (check in the CloudKit Console), and friends lose access.

## Later

- **iPad:** kept iPhone-only for 1.0 (decided 2026-12-19). Needs a layout pass and 13" screenshots.
- **Price-drop alerts:** skipped for now (decided 2026-12-19). iOS background time is too occasional for timely alerts, and shops may block frequent checks.
- **Archiving automatically** after a one-off occasion passes (archiving is manual today).

## Phase 5: Release

- [ ] Deploy the CloudKit schema to Production in the CloudKit Console. Record types: `Wishlist`, `WishItem`, `GiftCircle`, `GiftClaim`, `GiftContribution`. Phase 4 added fields: `Wishlist.occasionDate`, `Wishlist.occasionRepeatsYearly`, `WishItem.isMostWanted`, `WishItem.quantity`, `WishItem.isReceived`; phase 4b added `Wishlist.isArchived`; the audit fixes added `Wishlist.isPrivate`, `GiftClaim.claimID` and `GiftContribution.claimID`. (Private lists use a second zone, which the app creates itself; there's nothing to deploy for it.) A type or field appears in Development only after a Debug build has saved it, so first, on a device: create a list with an occasion date, a most-wanted gift with a photo and a quantity, mark one received, make a list private and archive another, share your lists, and make a circle with a claim and a split that someone pledges to. TestFlight and App Store builds use Production, and two people can only share if both builds use the same environment.
  - **Share a list and create a circle before deploying.** Sharing needs the system record type `cloudkit.share`, which CloudKit only adds to Development the first time a share is actually saved, and it can't be added by hand in the Console. Deploy without it and the first share anyone makes in the App Store build fails with "Cannot create new type cloudkit.share in production schema". (Learnt the hard way in Red String.)
  - After deploying, switch the Console to Production and check that all five record types **and `cloudkit.share`** are listed. Deploy again after adding any field: Production never creates anything itself.
  - **Decide on encryption first.** A field's encryption is fixed when the field is created, and an existing field can't be made encrypted later (only replaced by a new field). Gift names, notes and links are currently stored unencrypted, so CloudKit (Apple) can read them, though no one else can. If they should be end-to-end encrypted, as Red String does with `encryptedValues`, change it before the first Production deploy and reset the Development schema.
- [x] App icon meets App Store rules (1024×1024, no transparency). Consider refreshing the design.
- [x] Privacy manifest (`Gifted/PrivacyInfo.xcprivacy`) declaring UserDefaults use.
- [x] `ITSAppUsesNonExemptEncryption = NO`, so there are no export compliance questions on upload.
- [x] iPhone only, version 1.0.
- [x] Settings: **Delete All My Data** deletes the iCloud zones, leaves all shares and wipes local data.
- [x] Privacy policy: [PRIVACY.md](PRIVACY.md), linked from Settings at `AppConfig.privacyPolicyURL`. Push it to `main` before submitting, and enter the same URL in App Store Connect. App Privacy answers: "Data Not Collected".
- [ ] Screenshots, App Store description, TestFlight beta with a few friend groups.
- [x] Sample data is Debug-only (`#if DEBUG`), and the scheme passes no launch arguments.

## Known issues and tech debt

- **No thumbnail in invites:** `UIImage(named: "AppIcon")` returns nil, so Messages shows no picture for invites. Add a dedicated image asset for it.
- **Price sort with mixed currencies:** sorting compares raw numbers across currencies, and the list total is hidden when currencies differ.
- **Coarse conflict policy:** the last device to save a record wins, and edits made at the same time on two devices aren't merged field by field.
- **`SyncManager` itself is untested:** its record logic now lives in the tested `OwnRecordStore`, but its CKSyncEngine wiring (account changes, retries) can only be tested on devices.
- **Share extension items wait for the app:** they're only imported and uploaded when Gifted next opens. A background task could pick them up sooner.
- **Sample friend side effect:** in Debug builds, removing the `-seedSampleData` friend queues a zone deletion for a share that doesn't exist. It's harmless, but noisy in the logs.
- **Leftover pledges stay in iCloud:** a pledge made by someone whose device hadn't seen a split cancelled stays in the circle's zone, but it's tied to the old claim, so it's ignored. It's deleted with the circle.
- **Circle members can change any record in the circle:** CloudKit read-write shares don't restrict edits per record, so the app only *chooses* to limit, say, marking bought to the claimer. That's fine between friends, but don't rely on it as security.
- **Circle actions need a connection:** they're saved straight to iCloud so claims are confirmed. Offline taps show an error rather than queueing.
- **Member names depend on iCloud:** the circle lists members using the names iCloud shares with participants. If it shares none, the list says members appear once they've joined.
- **Notifications depend on silent pushes:** iOS decides when to deliver them, so friend and circle notifications can be late. Occasion reminders are scheduled locally and are on time.
- **Share extension can't set "most wanted" or quantity:** edit the gift in the app afterwards.
- **No UI tests:** add a small XCUITest smoke suite (add gift, edit, share extension import).
