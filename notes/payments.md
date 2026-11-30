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
| Earlier buyers | Unlocked for good | `AppTransaction.originalPurchaseDate` before a cutoff (below). |
| Family Sharing | On for the unlock | As the paid app had it. It can't be turned off once on. |

## Agreed 2026-11-30

- **Trial length**: 14 days.
- **After the trial**: browsing and streaming stay; downloads, CarPlay,
  Siri and the widgets lock. Listeners and mixes stay free.
- **Files already downloaded** stay on disk and keep playing; only new
  downloads lock. A pin still coming down reads as waiting.
- **Where the trial starts**: one sheet the first time a library opens
  and has loaded, so the server question is answered before StoreKit
  shows up. Start Free Trial, Unlock Now, or Not Now, which is the free
  side with the offer a tap on any Download away.

## Design

`Access` (PlexKit, tested) is the answer: `unlocked`, `trial(ends:)`,
`expired(ended:)` or `notStarted`, worked out from three facts.
`Purchases` (app target, owned by `AppRuntime`) reads the facts from
StoreKit and keeps them in `UserDefaults`:

| Fact | Read from |
|---|---|
| Bought while the app had a price | `AppTransaction.shared`: production, and `originalPurchaseDate` before `Purchases.paidUntil` |
| The unlock is owned | `Transaction.latest(for: "com.colbyr.ctunes.unlock")`, not revoked |
| When the trial started | `Transaction.latest(for: "com.colbyr.ctunes.trial14")`, its `originalPurchaseDate` |

- **A date, not a build number, for earlier buyers.** The first sketch
  compared `originalAppVersion` to the first free build, which needs the
  release and the price change to land together. `paidUntil` is a date
  set a little past the change and has no such race. **It is nil while
  the app still has a price**, when every production copy is a buyer's,
  so this build changes nothing for anyone who paid.
- **Sandbox and TestFlight report a fixed 2013 purchase date**, so only a
  production receipt can say "bought". A tester's purchases are sandbox
  ones: Start Free Trial and Unlock cost nothing there.
- **A read that fails never locks anyone.** Until `AppTransaction` has
  answered once, the app is open and nothing is offered. A product with
  no record leaves the saved fact alone (a device that hasn't heard from
  the store says the same thing as one that never bought), and only a
  refund or a family member leaving takes the unlock away.
- **The trial's own clock is the device's.** Someone who sets the date
  back to dodge $9.99 was not going to pay it. `isFull` reads the clock
  on every ask, so a trial doesn't outlive its end in a process that
  stays in memory playing music.
- **Before the trial starts the sheet says** how long it is, what stops
  after, and the price (3.1.1): `UnlockView.terms`. The price is
  `Product.displayPrice`, never a string in the app.
- **The gates.** Downloads: every new pin and retry is turned away with
  the offer (`Downloads.permit`), and the cache holds its pin queue
  (`TrackCache.setPinsAllowed`) so a reconcile fetches nothing either.
  CarPlay: a message root. Siri and the Shortcuts app:
  `IntentPlayback.ready()` throws `IntentFailure.locked`. Widgets: the
  feed carries `locked` and they draw a lock that links to
  `ctunes://unlock`, since a button that plays nothing is worse than
  saying so.
- **Expiry never cuts a drive.** The car's root is read when the car
  connects and only ever raised after that. The "trial ended" sheet goes
  up the next time the app is in front.
- **The sheet goes up from the topmost host** (`hostsUnlockOffer()`): the
  library, Settings and the Now Playing presentation each present it
  while they are up, since a sheet can't go up from under another.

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
- **No `.storekit` file.** The scheme reference can't be checked from the
  terminal, and the simulator launched by `simctl` ignores it anyway.

Not yet seen working: a real sandbox purchase (it needs the products in
App Store Connect), the widgets' locked drawing, and the car's locked
root, which the terminal can't open.

## Release

1. The two in-app purchases exist in App Store Connect (created
   2026-11-30 through the API, both non-consumable, Ready to Submit, in
   every territory, the welcome sheet as review screenshot):
   `com.colbyr.ctunes.trial14`, reference and display name "14-day Trial"
   (the guideline's naming convention), $0.00; and
   `com.colbyr.ctunes.unlock`, "Full Version", $9.99. **Family Sharing is
   off on the unlock** and still to decide: once on it can't be turned
   off. Neither has been submitted for review.
2. A first in-app purchase is reviewed with an app version: attach both
   to 1.2.0's submission.
3. **Set `Purchases.paidUntil`** to a day or two past the planned price
   change, in the build that is submitted. Left nil, every copy from the
   store is unlocked for good.
4. Release that version by hand, and change the price to Free the same
   hour. **The price never goes to free over 1.1.0**: that gives the
   whole app away with no way to take it back.
5. Listing copy, below.
6. Review notes: the demo Plex account as before
   (`notes/app-review-account.md`), plus that the trial starts from the
   sheet over the library and Settings → Full Version.

## Listing copy

`app-store-listing/promotion.txt` and `description.txt` both lead with
"Pay once". That becomes "Try everything free for 14 days. After that, one
purchase unlocks it for good: no subscription, no ads, no tracking." No
dollar figure in the listing: the price differs by territory.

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
