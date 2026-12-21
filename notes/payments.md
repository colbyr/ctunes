# Payments: free download, 14-day trial, $9.99 once

**Status: built in 1.2.0, on TestFlight, not released.** The app on the
store is still 1.1.0, paid up front at $9.99. What is left before the
price changes is under Release, below.

## Context

Two earlier plans, in order:

1. Free download, a 7-day trial and a $9.99/year subscription. Dropped
   before any of it was built: a subscription with no service behind it
   invites a Guideline 3.1.2(a) rejection ("you must provide ongoing value
   to the customer"). That part still stands; there is no subscription.
2. Paid up front, $9.99, one time (2026-10-24). No StoreKit code, nothing
   for review to question. This is what shipped. Its reasoning is in
   `notes/launch.md` (Pricing recommendation).

App Store Connect on 2026-11-30:

| | |
|---|---|
| Impressions | over 6,000 |
| Product page views | 158 |
| Units | 3, one of them the developer's |

Two sales is too few to measure a rate, and 2 in 157 is ordinary for a
$9.99 paid app. That is the point: the model caps it. Nobody can tell from
a listing whether the app reaches their server or beats Plexamp, which is
free, and $9.99 is the price of finding out. The old note kept a way out
for exactly this ("only if sales show 'will it work with my server?' is
costing buyers").

## Decisions

| Question | Decision | Why |
|---|---|---|
| Model | Free download, 14 days of everything, then a one-time $9.99 unlock | The trial answers "does it reach my server" and "is it nicer than Plexamp" with the whole app in hand. |
| Trial, not a feature gate | Timed | CarPlay, downloads and Siri are what the price buys and what a screenshot can't show. Free browsing and streaming forever is a whole player for anyone who listens at home. |
| Mechanism | Apple's own trial for a non-subscription app (Guideline 3.1.1): a $0 non-consumable named "14-day Trial" | The old note said a one-time purchase's trial needs a home-made clock. It doesn't: the clock is that transaction's signed purchase date, which survives a reinstall and follows the Apple ID to a second device. |
| Subscription | Still none | 3.1.2(a), above. "Pay once" stays in the pitch. |
| Price | $9.99, unchanged | One change at a time, or the numbers can't say which one worked. |
| Earlier buyers | Unlocked for good | `AppTransaction.originalAppVersion` is a version that was sold (below). |
| Family Sharing | Off for the unlock | Decided 2026-12-06, against the first plan to match the paid app. It can't be turned off once on. |

## Agreed 2026-11-30

- **Trial length**: 14 days.
- **After the trial**: browsing and streaming stay; downloads, CarPlay,
  Siri and the widgets lock. Listeners and mixes stay free (both
  halves reversed 2026-12-03, below: mixes and listeners lock, Siri
  and the widgets don't).
- **Files already downloaded** stay on disk and keep playing; only new
  downloads lock. A pin still coming down reads as waiting.
- **Where the trial starts**: one sheet the first time a library opens
  and has loaded, so the server question is answered before StoreKit
  shows up. Start Free Trial, Unlock Now, or Not Now, which is the free
  side with the offer a tap on any Download away.

## Changed 2026-12-03, from a TestFlight pass

- **Locked, nothing shows as downloaded.** The first build kept every
  mark and read a pin still coming down as waiting, so a cover's button
  on a downloaded album offered Remove with the trial over. Now no tile,
  row or track carries a mark, the cover's button is the bare arrow, and
  it, every menu's Download and the Downloaded filter's chip raise the
  offer. A filter left on reads as off. The files still play, online
  and off, as the terms promise.
- **The Storage page is the exception**: it lists what is on disk and
  removes it, locked or not, or the space could never be had back.
- **Settings' Full Version row** is the same row in every state, an
  open lock during a trial and once unlocked, a closed one before a
  trial and after one ends. Unlocked, it opens the page's thank-you.
- **Mixes and listeners are part of the full app.** They are what only
  this app does, and a free side that kept them gave away the reason to
  pay: what was left to buy was downloads and three ways in, which
  Plexamp has. Favorites stay free: hearts are Plex's own ratings, the
  page is a playlist like any other, and Play and Shuffle on it are a
  whole collection, below.
- **Locked, the mix row stays where it is**, pins and recents alike,
  each card of two or more picks with a lock where its style glyph was,
  its art and name greyed and faint, and no menu. The lock alone was
  too subtle under full-color art. Such a card, the Mix button, Create
  Mix on any menu and a widget's link to a multi-pick mix raise the
  offer. A card of one pick still plays, below. Nothing is deleted:
  pins, recents and the
  builder's unplayed picks come back with the unlock.
- **One collection played whole is free**: Play, Shuffle and Mix Albums
  on an album, an artist, a playlist or the favorites, from its page or
  its menu. It is still recorded as a recent, so the row is current the
  day it unlocks. The line is the builder and its cards, not the
  shuffle.
- **Locked, nobody is listening.** No veto applies anywhere, the chips
  draw off, and a chip, the plus, a menu's Listeners item and Settings'
  Listeners row raise the offer. The roster, the vetoes and who was
  listening are kept (and still sync) and apply again with the unlock.
  So an ended trial can put a vetoed artist back in front of the kids:
  that is the feature stopping, and the terms say listeners stop.
- **Siri is free; the streaming quality setting is not** (same day,
  after the first locked build). The offer lists six things: mixes,
  listeners, downloads, CarPlay, widgets, streaming quality, and the
  terms name them. Siri no longer answers
  "that needs the full Disc Changer": every App Shortcut plays one
  collection, which is free on the screens too.
- **Sound analysis is part of the full app** (2026-12-18,
  `notes/sonic-analysis.md`), the offer's seventh thing, third in its
  list: "Sound Analysis: Smoother shuffles, with tempo and key", and the
  terms name it. It was free for one build that same day, which read
  "should not be behind the pay wall" as written; the build after put it
  behind. Locked, nothing is analysed or synced, every shuffle is the
  plain spread shuffle, a track's menu has no tempo and key, the
  playlist editor has no clash ears, Settings' Sound Analysis row
  wears a lock and raises the offer, and so does Play Similar (the
  server's own sonic analysis, kept with the rest). What a trial read is
  kept, on the device and in iCloud, and counts again with the unlock.
  **The listing, its screenshot of the offer and the site still name
  six.**
- **The widgets stay locked.** They were freed for an hour and put
  back: their cards are the pinned mixes, so a free widget played a mix
  whose card in the app wore a lock. `PlayMixIntent` is turned away
  locked for the same reason, which only the Shortcuts app can reach,
  since a locked widget draws no button.
  Freed again 2026-12-21, with a lock on each mix: below.
- **Favorites are free all the way through, their card included.**
  The heart was locked for an hour and freed again: it is the server's
  own rating, every Plex client sets it, and a heart that refuses reads
  as broken rather than basic. With the heart working, a lock on the
  Shuffle Favorites card was the confusing part, so a card whose picks
  are the favorites alone was made no mix.
- **A card of one pick is no mix** (`AppModel.locks(mix:)`, 2026-12-05).
  At first every card but the favorites' locked, a recent of one album
  too, while the album's own page still played it and recorded the
  play as that very recent: the same confusion as the heart. One pick,
  a recent or a pin, plays locked, from the row and from
  `PlayMixIntent`. Its menu's Create Mix, Edit Mix and Pin… still raise
  the offer. Two or more picks lock, and so does an old pin with none,
  which plays the whole library.
- **Locked, every stream is the original.** The quality chosen is kept
  and applies again with the unlock; the prefetch window follows, so
  the play cache holds originals too. Settings shows Streaming Quality
  as Original, and Download Quality and Download on Cellular as they
  were left, each with a lock where the control was and the offer on a
  tap. Download on Cellular stays in force as it was left: it only ever
  holds the cache back, and turning it on behind someone's back would
  spend their data.
- **The home screen has a banner for it** (`TrialBanner`), under the
  title: a ring that empties with the days left, in a warning color
  for the last three, an ink pill with the price once the trial has
  ended, and the way back to the offer for someone who closed the
  welcome with Not Now. It opens the offer rather than buying: a trial
  starts from the screen with its terms. Its × leaves only the ring,
  in the bar beside Settings, which brings the banner back; one closed
  while the trial ran comes back by itself when the trial ends.
- **Nothing new lands in the downloads folder while locked.** The pin
  queue was already held; two side doors were not. A pinned track not
  yet down was fetched by the play cache when it came up to play and
  filed as a download, and a track newly under a pin (a new heart with
  the favorites pinned) whose file was in the play cache was renamed
  into the downloads. Both now stay in the play cache until the unlock
  takes them over (`TrackCache`, tested). The play cache itself still
  runs: it is how streaming plays, and it is evicted.

## Changed 2026-12-21: CarPlay and the widgets are free

What is sold is what only this app does (listeners, Autoplay, smooth
shuffles, mixes), plus downloads and the streaming quality. CarPlay is
in Plexamp for nothing, so it was a reason to leave rather than to pay.

- **A mix is still a mix there.** Freeing the widgets once before let a
  widget play a card the app had locked. So the rule of the Music screen
  travels: one pick plays, two or more lock (`AppModel.locks(mix:)`,
  `WidgetFeed.locks(_:)`).
- **On a widget** a locked mix is greyed with a lock and opens the offer;
  the small widget left on its default takes the first card that plays.
- **In the car** a locked mix has no row: nothing there can unlock it.
  Its message root is gone. The rows are read when the car connects and
  only ever raised after, so a trial that ends mid-drive keeps them.
- The offer lists six things and the terms name the same six. **The
  unlock's description in App Store Connect** names CarPlay and widgets
  until it is edited (`app-store-listing/in-app-purchases.txt`), and its
  review screenshot is of the old list. The site too.

## Design

`Access` (PlexKit, tested) is the answer: `unlocked`, `trial(ends:)`,
`expired(ended:)` or `notStarted`, worked out from three facts.
`Purchases` (app target, owned by `AppRuntime`) reads the facts from
StoreKit and keeps them in `UserDefaults`:

| Fact | Read from |
|---|---|
| Bought while the app had a price | `AppTransaction.shared`: production, and `originalAppVersion` in `Access.paidVersions` |
| The unlock is owned | `Transaction.latest(for: "com.colbyr.ctunes.unlock")`, not revoked |
| When the trial started | `Transaction.latest(for: "com.colbyr.ctunes.trial14")`, its `originalPurchaseDate` |

- **The first version, not a date, for earlier buyers** (changed
  2026-12-06, before 1.2.0 was submitted). A copy was bought when
  `originalAppVersion` is one of the versions that were sold:
  `Access.paidVersions`, 1.0, 1.0.1 and 1.1.0, as the build numbers iOS
  reports (37, 1, 13: they never ran in order, so it is a list and not
  "older than") and as the marketing versions Apple documents for an app
  running in macOS, since nobody has seen which one the iPad app reports
  on a Mac. It was a date first, `paidUntil`, set a little past the
  price change: that had to be guessed before App Review, and a release
  that slipped past it left a build in which a copy paid for afterwards
  read as never bought. The version needs only an order kept (Release,
  below) and leaves one gap: a copy of the first free version bought in
  the minutes before the price changes is offered the trial. At this
  volume a refund or a promo code for the unlock covers it.
  **No later build may be numbered 1, 13 or 37**, or a free copy reads
  as bought: `CURRENT_PROJECT_VERSION` is 38, Xcode only raises it on
  upload, and `scripts/testflight.sh` refuses a lower one.
- **Sandbox and TestFlight report a fixed 2013 purchase date**, so only a
  production receipt can say "bought". A tester's purchases are sandbox
  ones: Start Free Trial and Unlock cost nothing there.
- **A read that fails never locks anyone.** Until `AppTransaction` has
  answered once, the app is open and nothing is offered. A product with
  no record leaves the saved fact alone (a device that hasn't heard from
  the store says the same thing as one that never bought), and only a
  refund or a family member leaving takes the unlock away. An
  `AppTransaction` that comes back unverified is an answer only when
  there was none before (nothing bought, so the trial is offered) and
  takes nothing back: a wrong device clock fails the check on a copy
  that was paid for, and it used to overwrite the saved "bought".
- **The trial's own clock is the device's.** Someone who sets the date
  back to dodge $9.99 was not going to pay it. `isFull` reads the clock
  on every ask, so a trial doesn't outlive its end in a process that
  stays in memory playing music. **The asks that are observed need a
  push**: `followAccess` and the car follow `isFull` through
  `Observations`, which fires when `access` changes, not when the clock
  passes `ends`, so the locks, the stream quality and the widgets' feed
  waited for the next scene activation. `Purchases.settleAtTrialEnd`
  waits the trial out and resolves again at its end, which also puts
  the "trial ended" sheet up in an app that is in front.
- **Before the trial starts the sheet says** how long it is, what stops
  after, and the price (3.1.1): `UnlockView.terms`. The price is
  `Product.displayPrice`, never a string in the app.
- **The gates.** The runtime mirrors `purchases.isFull` into
  `AppModel.locked`, which the screens read and which sets
  `ListenerRoster.locked` and `Downloads.locked`; a tap asks
  `AppModel.permitted(_:)`, which is `purchases.require` and has raised
  the offer when it says no. Listeners: locked, the roster answers that
  nobody is active, so `roster.hidden` is empty for every caller (the
  screens, the car, Siri, a mix) with no call site changed. Mixes: the
  cards, the Mix button, `LibraryActions.open` for the mixer's routes,
  the deep link and `MixDraft.play`. Streaming quality:
  `AudioPlayer.streamQualityLocked`, read through
  `effectiveStreamQuality`. Downloads: every new pin and retry
  is turned away with
  the offer (`Downloads.permit`), the cache holds its pin queue
  (`TrackCache.setPinsAllowed`) so a reconcile fetches nothing either,
  and the screens draw no download state (`Downloads.state` is `.none`
  while locked; the Storage page reads `Downloads.onDisk`).
  CarPlay: a locked mix's row is left out.
  Widgets: the feed carries `locked` and a mix's card draws a lock that
  links to `ctunes://unlock`, since a button that plays nothing is worse than
  saying so; `IntentPlayback.play(mixID:)` throws
  `IntentFailure.locked` for a pin of anything but one pick. Siri and
  the rest of the Shortcuts app ask nothing.
- **Expiry never cuts a drive.** What is unlocked is read when the car
  connects and only ever raised after that. The "trial ended" sheet goes
  up the next time the app is in front.
- **The sheet goes up from the topmost host** (`hostsUnlockOffer()`): the
  library, Settings and the Now Playing presentation each present it
  while they are up, since a sheet can't go up from under another.
  **With two windows open it is the topmost host in the window that
  asked** (`Purchases.presents`), which is the one touched last
  (`TouchedScene` in `WindowScenes.swift`): the last host of them all
  could be in the other window, where the sheet rose unseen. UIKit
  doesn't say which window is in use (both scenes are foreground-active,
  each with its own key window since iPadOS 15), so a recognizer on
  each window notes where a touch begins and fails at once. Not tried
  with two windows: the simulator can't be tapped from the terminal.

## Testing

Nobody can wait out 14 days, a sandbox purchase can't be undone, and the
simulator has no App Store account at all. So:

- **`Access` is unit tested** (`AccessTests`), the cache's pin hold in
  `TrackCacheTests`.
- **`CTUNES_DEV_ACCESS=fresh|trial|ending|expired|unlocked`** starts a
  debug build in that state, its notices not yet shown.
- **The Tester section of Settings**, on a TestFlight build: press and
  hold the version line at the foot of Settings for a second and a half.
  It forces any state, and with anything but Real chosen the two buttons
  are pretend, so the whole flow can be walked as often as wanted. It is
  shown and honoured only when the verified `AppTransaction` is not
  production, which also means App Review could find it; the long press
  is what keeps it out of their way.
- **A locked screen with no notice over it**: the override and the
  notice's date as launch arguments, which `UserDefaults` reads ahead of
  what is stored and never saves. `simctl launch <device>
  com.colbyr.ctunes -access.override '<data>…</data>'
  -access.endedNoticed '<date>…</date>'`, the data being base64 of
  `{"state":"expired","setAt":818000000}` and the date `setAt` less a
  day (`2026-12-02T14:13:20Z`); `-access.welcomed YES` does the same
  for `fresh`. `-albumDownloadedOnly YES` turns the filter on.
- **`CTUNES_DEV_MIX`, `CTUNES_DEV_LISTENERS_SHEET` and `CTUNES_DEV_PIN`
  go through the gates** a tap would, so with a locked state the offer
  goes up in their place. `CTUNES_DEV_LISTENING` with a seeded veto
  shows the vetoes dropping: "2 albums hidden" unlocked, "Everything"
  locked.
- **The quality lock** shows in the player's log: with `-streamQuality
  kbps192` as a launch argument, an album not on disk loads as
  `stream(192k)` in a trial and as `stream` locked.
  `CTUNES_DEV_INTENT=play:<album>` starts one with no tap, which also
  shows Siri playing while locked; `mix:<title>` is the widget's tap
  and logs `failed: locked` for any pin but the favorites'.
- **No `.storekit` file.** The scheme reference can't be checked from the
  terminal, and the simulator launched by `simctl` ignores it anyway.

Not yet seen working: a real sandbox purchase (it needs the products in
App Store Connect), the widgets' locked drawing (the feed's flag is
checked, in the App Group's `widget.json`), and the car's locked root,
which the terminal can't open. The simulator can't be tapped
either, so a locked card, chip and menu item were each read as drawn
and their gate seen through a dev hook, never pressed.

## Release

1. The two in-app purchases exist in App Store Connect (created
   2026-11-30 through the API, both non-consumable, Ready to Submit, in
   every territory, the welcome sheet as review screenshot):
   `com.colbyr.ctunes.trial14`, reference and display name "14-day Trial"
   (the guideline's naming convention), $0.00; and
   `com.colbyr.ctunes.unlock`, "Full Version", $9.99. **Family Sharing is
   off on the unlock** and stays off (decided 2026-12-06): once on it
   can't be turned off. Neither has been submitted for review.
2. A first in-app purchase is reviewed with an app version: attach both
   to 1.2.0's submission.
3. **Submit a build numbered 38 or more**, never build 20 or any other
   below it: those read earlier buyers by a date that has passed. No
   date is set anywhere, so how long App Review takes changes nothing.
4. Release that version by hand, and change the price to Free as soon
   as it is on sale, in that order. A copy bought in between is offered
   the trial. **The price never goes to free over 1.1.0**: that gives
   the whole app away with no way to take it back, since a free copy of
   1.1.0 reads as bought for good.
5. Listing copy, below.
6. **The in-app purchases' review screenshot** is the welcome sheet
   with the six features it lists, shot again on 2026-12-06
   (`CTUNES_DEV_ACCESS=fresh`). The unlock's description and review
   note name the same six.
7. Review notes: `app-store-listing/review-notes.txt`. The demo Plex
   account as before (`notes/app-review-account.md`), the two products,
   where the offer shows, and the Tester switch for seeing a trial
   that has ended.

## Listing copy

The listing's text is `app-store-listing/*.txt`, on the 1.2.0 record
since 2026-12-06: `description.txt`, `promotion.txt`, `whats-new.txt`
and `review-notes.txt`, with `in-app-purchases.txt` for the two
products. The description says which parts are free (FREE TO PLAY:
browsing, search, streaming, playlists, favorites, Siri) and which the
trial covers (THE FULL VERSION), or the first review is "it locked my
mixes". **Nothing promises that anything stays free or unlocked**: no
"for good", "forever" or "for as long as you like", in the listing or
in the app, since what is free may change. No dollar figure either:
the price differs by territory.

## What to expect, and what to watch

The trial product is also the funnel's missing step, with no tracking:
App Store Connect counts units of each in-app purchase, so it reads
impressions → page views → downloads → trial starts → unlocks.

On the same traffic, if a fifth to a third of page views install a free
app and one in ten to one in five of those unlock (rules of thumb, not
measurements), that is 3 to 10 sales against 2. Better, and still small:
158 page views is the ceiling whatever the model. Two things move that:

- 97% of impressions never open the page. A Get button in the search
  result instead of $9.99 helps there as well, and installs straight from
  the result without a page view.
- "Free to try" is what makes a post in r/PleX and the Plex forums worth
  making (`notes/launch.md`, Phase 5). "$9.99, trust me" was not.
