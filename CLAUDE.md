# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

ctunes is an iOS Plex music client — sign in, browse a music library, play an
album with lock screen controls. `PLAN.md` holds the milestone status and the
reasoning behind the design decisions below.

## Commands

```
make test        # PlexKit tests, native on macOS, ~40ms, no network or simulator
make live-test   # adds 2 tests against the real server (token from 1Password)
make token       # PIN flow → stores a dev token in 1Password
make sim         # build for simulator
make sim-run     # build, install, launch in simulator
make run         # build, install, launch on the attached iPhone
make devices     # list attached devices
make testflight  # tests, Release archive, upload to TestFlight (API key, not Xcode's account)
make feedback    # TestFlight comments, screenshots and crash logs → build/feedback/
make autofix-install  # hourly LaunchAgent: feedback, reviews, Linear → fix, TestFlight, Linear report
make autofix-dry      # one run now that pushes, uploads and files nothing
make autofix-herdr    # from a Herdr terminal: runs open there, as interactive Claude
```

The autofix job (`scripts/autofix/`) works in two worktrees under
`~/.local/share/ctunes-autofix/`: this repo on branch `autofix`, which
tracks `origin/main` and is pushed to `main` once a build uploads, and
`~/src/colbyr.com` detached, where a Disc Changer page fix goes on an
`autofix/…` branch and a pull request. It follows
`scripts/autofix/prompt.md` as it is on `origin/main`, so a change to the
prompt takes effect once pushed. With a Herdr tab chosen and Herdr's
core in the login session (`hc exec launchctl managername` is `Aqua`), a
run is an interactive Claude in a terminal there (`session.sh`), closed
by the next hourly run once idle for 30 minutes; otherwise it runs
headless under launchd. A core started from an SSH login has no keychain
or SSH agent: `hc server restart --fresh` from Terminal.app fixes it.

Run one test by name: `swift test --filter <TestName>`. The suite-name filter
(`--filter "Live server"`) does **not** match swift-testing suites — gate live
tests with the `PLEX_LIVE` environment variable instead, which `make live-test`
sets.

**`LibraryView`'s body is at the type checker's limit in a Release
build.** One more modifier on it failed `make testflight` with "unable to
type-check this expression in reasonable time" while every Debug build
passed. Hang anything new off it from `ContentView` or behind a
`ViewModifier` (`offersFullVersion`), and trust only an archive.

Device targets auto-detect the first connected iPhone; override with
`make run DEVICE=<udid>`. Device builds need Developer Mode on the phone
(Settings → Privacy & Security) and a valid signing identity.

## Architecture

Two pieces, split so the interesting logic is testable without a simulator:

- **`Sources/PlexKit/`** — an SPM package with no UIKit or SwiftUI dependency.
  It also declares a macOS platform purely so `swift test` runs natively in
  seconds rather than booting a simulator.
- **`Sources/SonicKit/`** — on-device audio analysis
  (`notes/sonic-analysis.md`): Accelerate and AVFAudio, no PlexKit, tested
  the same way. `Sources/sonic/` is its command line, `swift run -c release
  sonic <file>…` for a line of JSON a track and `sonic tags <file>…` for
  SoundAnalysis's labels; `scripts/sonic/` measures it against essentia on
  tracks fetched from the server (under `build/sonic/`).
- **`App/ctunes/`** — the SwiftUI app. `App/ctunes.xcodeproj` is hand-written
  using file-system synchronized groups, so **new source files need no project
  edits** — they are picked up from the directory automatically.
- **`App/ctunesWidgets/`** — the WidgetKit extension (target
  `ctunesWidgets`), and **`App/Shared/`** — the folder both targets
  compile (the feed shape, `PlayMixIntent`, `ArtworkTint`). **Info.plists
  live outside the synchronized folders** (`App/Info.plist`,
  `App/ctunesWidgets-Info.plist`): inside one the folder copies it as a
  resource and the build fails on a duplicate output.

Swift 6 language mode with `SWIFT_STRICT_CONCURRENCY = complete`, deployment
target iOS 26.

### Flow

`AppRuntime.shared` builds the one `AppModel`, `AudioPlayer` and
`TrackCache`, kicks off bootstrap, and wires the player's `connectionLost`
hook, the `adopt` on a library swap and the stop on sign-out, following the
model through `Observations`. It lives outside any view because the phone
window and the CarPlay scene are peers: a car can launch the app with the
phone locked and no window at all. `ContentView` reads it; so does
`CarPlaySceneDelegate`. **Nothing that must run for playback to work may
live in a SwiftUI view's `.task` or `.onChange`.**

`AppModel` (`@MainActor @Observable`) owns the state machine:
`loading → signedOut → linking → connecting → signedIn`, plus
`connectFailed`. On launch it restores a keychain token and, when a
`server.json` and a section choice are saved, **opens the library from
disk at once** (`openSavedLibrary`, state `signedIn`) while discovery runs
behind it; a first launch waits on the connecting screen. **What a person
keeps is filed under the Plex account** (`AppModel.account`, the `uuid`
from plex.tv's `/api/v2/user`, looked up at sign-in and kept in the
keychain beside the token so it answers offline): the listeners, the
shortcuts, Quick Mix's picks, recent searches and the section
choice, the library-scoped ones through `AppModel.storageKey(_:)`. Device
settings, downloads, the play cache and artwork tints are not.

**There is one library object per server and section** (`CachedLibrary`
in PlexKit, `notes/unified-library.md`), held as `model.library` typed
`any LibrarySource` and replaced only when the account, server or section
changes (`libraryGeneration`). It reads from the offline store's saved
copy of every request (`LibraryKey`: the section's albums, artists,
favorites, history and playlists; an album's tracks, an artist's albums
and tracks, a playlist's items; one file each, dated by its mtime) and
asks the attached server behind it when the copy is older than 60s
(`revalidateAfter`), or waits on the server for a miss; a miss with no
connection throws `PlexError.offline`. A failed revalidation changes
nothing on screen, is reported to the model once, and leaves the key
alone for 15s. Every saved copy that lands bumps `model.libraryRevision`,
which the screens key their `.task(id:)` on, so a re-run inside the floor
is disk only. **Screens never seed from disk, never catch a transport
error and never call `connectionLost`**: a thrown read keeps what the
screen has. Writes (hearts, playlist edits) go to the connection or throw
`.offline` and refresh the keys they touched; `favoriteOverrides` on the
model still layers a toggled heart over the track values the screens
hold, and the pinned favorites and playlists are reconciled against the
saved lists as they change (`libraryDidSave`). `tracks(inSection:)` is
never saved (megabytes for one page); search asks the server when
connected and matches the pinned tracks otherwise. Attaching a connection
revalidates only the loaded keys that are stale: on a cold start the root
reads from disk before discovery finishes, and asking for every loaded
key made every launch refetch the lot.

**Whether the server answers is `model.connection`, not a state**
(`ConnectionMonitor`): `connected(server)`, `searching` or `unreachable`.
The monitor runs discovery, attaches a `PlexLibrary` connection to the
library or detaches it, and probes again when the library or the player
reports a transport failure (`connectionLost` → `failed`). **Discovery
rides out the handoff** (`discover(patience:)`): Wi-Fi drops seconds
before cellular is up and `waitsForConnectivity` is off, so a transport
failure is retried for up to 25s on a probe after a failure, 20s behind
the saved library at launch, 10s on the connecting screen, none for a tap
or the timer; plex.tv answering and no connection answering is the server
itself away and gets one more try. `selectServer` gives better-ranked
probes a 1s grace once a lower one answers, since every local address is
dead away from home. A phone that walked from Wi-Fi to cellular still
holds the LAN address, so the probe comes first and the connection is
swapped in place when the same server answers elsewhere (the same address
answering re-asks what is on screen); only when nothing answers is the
connection detached. The probe is coalesced across the screens that
failed together and not repeated within 15s, and **a failure on an
address already left never probes**: a `URLError` whose `failingURL` host
isn't the current address is answered with a retry alone, the library
tries a fetch that failed on a replaced connection once on the new one,
and the player reloads an item whose `itemBaseURL` the library has moved
off on its own. **Unreachable, the monitor looks again on its own**
(10s doubling to 60s) while the process lives, i.e. while audio plays or
the app is up; the timer clears its handle before it runs the attempt,
since a connect that lands cancels the timer. Scene activation
(`UIScene.didActivateNotification` in `AppRuntime`, so the car's scene
counts) calls `sceneActivated`: unreachable it tries again, throttled to
30s unless tapped; connected on a local address it pings with a 3s
timeout first so the screens don't each sit on the 10s timeout. `.searching`
shows no banner for its first 4s (`searchingSlow`), then a spinner line
over the saved library; `.unreachable` shows the banner with Try again
and dims tiles with no file. The stack and the queue survive every change
by construction. `AudioPlayer.adopt` runs on every change of
`model.connection` as well as of the library: with a connection it drops
the cache's failure backoff and resumes a queue parked by
`resumeOnReconnect`, without one it only empties the prefetch window.
`AudioPlayer` asks the same `connectionLost` when a stream fails every
retry and when one **stalls**: any streamed item sat in `waiting` for 4s
with no growth in `loadedTimeRanges` (the reload is a fresh transcode
session too, so the same-address transcode rebuild is only the fallback
inside the probe's throttle); recovered, it reloads at `currentTime` from
the new address, and with no connection it advances when the next entry
is on disk and otherwise **pauses in place and plays again from there
when `adopt` brings a server back** (`resumeOnReconnect`), instead of
running the queue out over entries with no file and no stream.
`loadCurrentItem` does the same when nothing from the cursor on has a
file and there is no connection (`waitForServer`): the cursor goes back
to the entry asked for, the player empties, and `adopt` or a press of
play loads it, so an album tapped while launch is still searching waits
for the server rather than skipping every track. `TrackCache.retain`
cancels an in-flight fetch whose address the window has moved away from.
`PlexClient.apiSession` times a request out at 10s, not the shared
session's 60s, so a dead address fails fast, fails a whole transfer at
60s so a list that trickles over a weak link gives up and the saved copy
stands, and `PlexClient.data` retries a `GET` once on `-1005`, the first
request after a network change on a keep-alive the server dropped.
**Whether and how a track plays is one answer**,
`LibrarySource.availability(of:quality:)`: a file on disk as good as the
quality asked (a pinned one as it is, anything on disk with no server),
else the server's stream, else nothing; `canPlay` is the yes or no. The
player's item choice, `nextEntryIsOnDisk`, `Downloads.canPlay` and through
it every row, filter, CarPlay list and Siri path read it; never write
`!offline || isAvailable` again. **A miss a screen is waiting on owns the
pipe**: while one is out the library holds stale hits' revalidations and
the cache holds the pin queue (never the window prefetch), and a miss
past 3s is `model.slowConnection`, the "Slow connection" line under the
spinners (`LoadingPlaceholder`) and the banner's third mode. Discovery
and the connection flips log under category `Connection`, the library's
fetches and failures under `Library`. Hearts and every write
are refused with no connection. Reachability is decided by the server
answering, never by `NWPathMonitor`. **A link that is weak rather than
dead counts as connected** (`notes/offline-degraded.md`): the probe is
tiny and answers. That is why every read is local-first: the saved copy
shows at once whatever the link, and only a miss waits on the server.

**CarPlay** (`App/ctunes/CarPlay/`, `notes/carplay.md`) is a second
scene: `CarPlaySceneDelegate` is named in `App/Info.plist` under the
`CPTemplateApplicationSceneSessionRoleApplication` role, which is why
`UIApplicationSupportsMultipleScenes` is on (an iPad can open several
windows; all share the runtime). `CarPlayController` builds a tab bar of
four `CPListTemplate`s (Mixes, On Rotation, Artists, Playlists)
from the same library fetches as the browse root, minus listener vetoes,
and hands taps to `AudioPlayer`. **Four tabs, not five**: a small screen
draws the bar as titles with no icons and cut three of five short, the
widest being Recently Added, which On Rotation covers. **Mixes is the
phone's row of cards as a list**: the pins in their order, then the ten
latest recents, a row playing in one tap (`model.tracks(of:)`, every
veto, the style's order), its art the one pick's cover or up to four
tiled; a row whose every pick is hidden is left out. The favorites are
the first row of Playlists, as their tile leads on the phone, and push a
list of their own. **A whole collection played from the car is recorded
like one from a page** (`recordMix`), so it is a recent in the car and
on the phone. Now Playing is the system's, fed by the
same now-playing info and remote commands as the lock screen, so shuffle
and repeat there are `MPRemoteCommandCenter` events. The entitlement
`com.apple.developer.carplay-audio` is in `App/ctunes.entitlements`; a
simulator build embeds it in the binary's `__entitlements` section. The
car screen can't be opened from the terminal under Xcode 27 (DeviceHub
replaced Simulator.app); test in DeviceHub or on the phone.

**Widgets** (`App/ctunesWidgets/`, `App/Shared/`, `notes/widgets.md`)
are a second process that sees none of the app's storage, so the browse
root writes what they draw into the App Group `group.com.colbyr.ctunes`
(`WidgetFeedWriter` → `widget.json` plus `thumbs/`, a JPEG per cover
keyed like the tint cache) as its shortcut cards settle, and reloads the
timelines; the feed is self-describing, so the widget links no PlexKit.
`ShortcutWidget` is one card as a button (small and lock-screen circle,
configurable by `SelectMixIntent`), `ShortcutsWidget` the rows (medium,
large) with a `Link` chevron. Every button is `PlayMixIntent`, an
`AudioPlaybackIntent` compiled into both binaries whose body is
`#if !WIDGET` and runs `IntentPlayback.play(mixID:)` in the app's
process; `MixQuery` answers from the model in the app and the feed in
the widget. The `ctunes://` scheme (`DeepLinks`, held by `AppRuntime`,
taken by `LibraryView`) opens `mix/<uuid>`, `favorites` and
`album|artist|playlist/<ratingKey>`; a URL can land before the stack
exists. The fetches a card, a menu and the intent share are on the model
(`LibraryFetches.swift`), not `LibraryActions`. `-allowProvisioningUpdates`
registers the App Group and the widget's App ID on its own.

**Siri** (`App/ctunes/Siri/`, `notes/siri.md`) is two layers. The App
Shortcuts: five `AudioPlaybackIntent`s (Shuffle Favorites, Play On
Rotation, Play and Shuffle a playlist by name, Resume) behind
`CtunesShortcuts`, which run in the app process with no window and no
Apple Intelligence. And the `.audio` app schema (iOS 27, which is why
the deployment target is 27): `ArtistEntity`, `AlbumEntity`,
`SongEntity` and `PlaylistEntity` mapped over the DTOs with ids of
`server:ratingKey` (`SiriID`), the `AudioEntity` union, and
`PlayAudioIntent`, whose entity Siri resolves through
`AudioSearchQuery`: an `IntentValueQuery` over `MediaIntents.AudioSearch`
that runs `LibrarySearch.hits` over the catalog, the playlists and the
server's track search (`IntentPlayback.search`), or hands over the top
of On Rotation for "play music". The catalog is `AppRuntime.catalog`
(`LibraryCatalog.swift`), which the browse root fills and an intent
fills itself when no root has. **The schema is checked by the build**
against `AppIntentSchemas.sqlite` in the toolchain: every property in
the schema has to be declared, optional or not, the schema properties
are wrapped so an init sets the plain ones first, and a union case
needs an `EntityStringQuery` beside the value query; the note lists
what else it rejected. Every intent
goes through `IntentPlayback.ready()`, which waits on
`AppModel.ready()` for launch to settle (out of `loading`, `connecting`
and `reconnecting`, 12s at most) and speaks an `IntentFailure` for
`signedOut` and `connectFailed`; `.offline` plays what is on disk. The
play paths are the screens' and the car's (vetoes, offline
availability, the spread shuffle), not `LibraryActions`, which needs
the presentation objects a view owns. `PlaylistEntity`'s query is how
Siri learns the names; `AppRuntime.followPlaylists` re-registers the
shortcuts when they change. `IntentPlayback.play(_:attributes:location:)`
builds the queue an entity's own page would (the artist in release
order, the album, the song's album from that song with the song always
kept, the playlist under every veto), `.shuffle` is the spread shuffle
with a song kept first, `.repeat` is `setRepeat(.all)`, and `.next` and
`.tail` go through `playNext` and `addToQueue`. The home screen name is "Disc Changer" (the
store's is "Infinite Disc Changer for Plex"); "Infinite Disc Changer" and
the old "Tunes" work as the app name through `INAlternativeAppNames`. **Nothing here needs an entitlement or an
extension**; the metadata is extracted at build time
(`Metadata.appintents` in the bundle, five actions).

The app runs on iPhone and iPad (and so on Apple silicon Macs as "Designed
for iPad"), and on iPhone Duo (`notes/iphone-duo.md`). Now Playing has one host, in `LibraryView`, driven by the
`NowPlayingPresentation` flag in the environment: in a narrow window it
is a sheet on a compact width (the header scrolls with the
queue and the system drag closes it) and a full-screen cover with a title
bar on a regular one; a window 960pt or wider, or wider than tall and at
least 800 (a Duo open in landscape is ~850 usable), gets a **leading
column** beside the stack, half the width capped at 560; on a Duo it
ends on the crease while the device is bent like a book and takes 46%
of the usable width while it is flat (off centre like Mail), and it meets the
browser on a soft gradient (`Color.columnEdge`), not a hairline. The
track is one block everywhere (`trackDetails`): the title, up to two
lines, over "Artist · Album" on one line, the heart at the trailing
edge; under the art when the art leads the screen, level with the art's
foot beside it in the cover's stacked split. Nothing sits above the
art. The cover lays the header out as an `ArrangementView` (iOS 27.1); stacked,
the art, names and transport share the first pane (45%) and Up Next
fills the other, side by side the transport heads the queue's pane.
**Half folded like a laptop** a page's scroll view reads the active
horizontal fold (`readsCrease`, `DuoLayout.swift`) and its header pads
down to it (`fillsToCrease`) so the browser starts under the crease;
it scrolls away as usual. Grids are three across under 560pt, fixed, so the page beside the
column reads the same bent and flat, and four across from 560
(`BrowseTile.columns`), the Duo's 669pt upright. **The column is the phone's screen with no title**: one
`List` scrolling the header away with the queue, the artist line level
with the stack's inline title beside it, the art centred
and sized from a measurement of the column (its width less the margins,
no taller than 40% of its height) rather than the row's width, and no
`NavigationStack`, which beside the browser's stack reserved the
vertical bar's inset. The column rule is
`NowPlayingPresentation.wantsColumn`, and the cover applies it to its
own size too, since a full-screen presentation takes the host's view
out of the window. **The sheet and the cover are bound to
`presentingIn`, the size class one update behind the environment**: a
Duo opened from its outer display with the sheet up flipped the size
class with the flag still set, and the cover binding presented a cover
in the same pass that dropped the flag, one SwiftUI took as dismissed
and nothing could close.
**A vertical bar** (the Duo closed, or
open in landscape) is read off `toolbarVerticalEdge` by
`VerticalBarProbe` into `LibraryNavigator.hasVerticalBar`. Search
stays the bottom pill beside the mini player (mid-strip, tried and
dropped), and the root's Settings is an ordinary toolbar item, which the
strip stacks at its head (drawn by hand 46% down, also dropped), over
a separate AirPlay (`StripAirPlayItem`, which taps a hidden picker the
page hosts; first under back on the detail pages, and on Mix through
`stripAirPlay`). The album,
artist, playlist and Favorites pages keep their ···, Play and Shuffle
as toolbar items, which the strip stacks at its head under back; those
pages and Quick Mix keep their Play and Shuffle cards off the page from
the start (`iconsInBar`). On the Duo in every pose (a strip, or a
fold: `LibraryNavigator.hasFold`) the root's band of mixes stops at the
grid's edge (`mixBand`). **The band is sunk into the page on every
device**: shaded inward all the way round (`BandShade`, a blurred line
cut to the band, dropped as if lit from above), over the cards so they
slip under an end; beside the Now Playing column its leading end is left
to the column's own shadow. Open on its side (`centersTitles`, a
vertical bar in a landscape window) those pages centre their title and
subtitle over the bar as a `.principal` item (`centeredStripTitle`),
leaving the native subtitle empty; the album and artist pages do so
under any strip, closed too (`centersTitle(overArt:)`), shifted onto
the art's measured centre (`centred(onX:)`), since the bar's own centre
runs ~10pt into the strip. The album's hand-drawn title is `BarTitle`,
sized to the native one and leading on a regular width. The mini player, the mix bar and the search
pill stop short of the strip like the page's content (under it, the ×
met the back button the keyboard pushes down), and with a search open
the mini player steps aside for the field. The closed Duo's Now Playing sheet has a
stack of its own so the heart, AirPlay (`AirPlayStripButton`, a symbol
tapping a hidden `AVRoutePickerView`; the picker itself would sit in a
bar of its own), repeat and shuffle are strip items (a fixed
`ToolbarSpacer` does split the glass into separate buttons), and the
art under the names is sized so Up Next and half a row show
(`fitStripArt`). An artist tapped in Now Playing, or any route from an
item menu, goes through `LibraryNavigator.open(_:)` in the environment,
since the host owns the path. The host measures the window itself rather than
reading the size class: a Mac window only turns compact a hair above its
640pt minimum, so `.inspector` kept the column at every usable width.
Screens set the flag; none presents the cover themselves. **The column never animates as the window arrives**: the host's
measurements in the background (the app switcher's snapshot lays the
window out in the other orientation and back) wait for the scene's
return, and from launch or the background until a second after the
scene is active every change is applied with animations off. **The
cover must be handed `.environment(player)`, `.environment(nowPlaying)`
and `.environment(navigator)` explicitly**: when a Mac window is dragged across the compact/regular
boundary UIKit re-hosts the open presentation without the inherited
environment and traps. The album, artist and Now Playing screens take
their ground from the art (`ArtworkTint`, `artworkBackground(_:)`): the
cover's dominant color, computed off the main actor the first time any
size of it loads (a grid tile counts), keyed by the cover's thumb path
rather than the URL, kept in `Application Support/ctunes/ArtworkTints-v2.json`
across launches, and washed into the parchment at the top. **Now Playing
washes with the whole sleeve instead** (`artworkBackground(_:mapped:)`):
`UIImage.colorMap()`, four colors by four (eight showed the sleeve's
shapes as streaks), as a `MeshGradient` under the same fade, each color
at `ArtworkTint.mapWash`, stronger than the plain wash. The map is
computed and kept like the tint, in `ArtworkMaps-v1.json`, and where the
header scrolls with the queue the wash scrolls off with it
(`scrollsAway`). The same tint
is the page's `artworkAccent` in the environment, pushed to a readable
value for each appearance, and the hero cards take it in the app accent's
place (a sleeve with no hue keeps the accent). **The accent is the
listener palette's plum** (`Color.accentFill`, `accentText`, the icon's
label), amber until 2026-12-21: amber on near-black, and a play symbol in
black or orange, are Plex's (`notes/launch.md`). `AppIconArt` is a render of
`ctunes.icon` by Icon Composer's `ictool`, made again when the icon changes. **Keep width-dependent rows out of `List`** on any screen that
reaches the Mac (grids, square artwork): a self-sizing row whose height
follows the width recurses in `UICollectionView` during a live resize.
The browse and mix grids are `ScrollView` + `LazyVStack` for that reason.
Album grids widen their tile minimum on a regular width. The Mac runs iPad
points at 77%, so a 1400pt Mac window is ~1818 iPad points.

**The full app is a purchase** (`Purchases.swift`, `Access` in PlexKit,
`UnlockView.swift`, `notes/payments.md`): browsing and streaming at the
original quality are free for good, and so are hearts, Siri, CarPlay and the widgets; mixes,
Autoplay, listeners, sound analysis, downloads and the streaming quality setting (`Access.Feature`, in the order the offer lists them) are free
for a 14-day trial and then one non-consumable. `AppRuntime.purchases` reads StoreKit
(`AppTransaction` for a copy bought while the app had a price,
`Transaction.latest(for:)` for the two products) into `Access.Facts`, kept
in `UserDefaults` so a launch with no App Store has the last answer, and
`Access` is what they add up to: `unlocked`, `trial(ends:)`,
`expired(ended:)` or `notStarted`. **Everything asks `purchases.isFull`**,
which reads a trial against the clock, and `Purchases` settles a running
trial the moment it ends (`settleAtTrialEnd`, a task that waits it out):
what follows `isFull` through `Observations` hears only `access` change,
so without it the locks waited for the next scene activation while music
played on. The trial's clock is the purchase
date of the $0 product `com.colbyr.ctunes.trial14` (Guideline 3.1.1), the
unlock is `com.colbyr.ctunes.unlock`. **A read that fails never locks
anyone**: until `AppTransaction` has answered once the app is open and
nothing is offered, a product with no record leaves the saved fact alone,
an `AppTransaction` that fails verification (a wrong clock does it) is
an answer only when there was none and takes nothing back, and only a
refund takes the unlock away. **A copy was bought when its first
version was one that was sold** (`Access.paidVersions`:
`AppTransaction.originalAppVersion` is 1.0, 1.0.1 or 1.1.0, as the build
numbers 37, 1 and 13 that iOS reports or the marketing versions Apple
documents for macOS), never by a date, so the release keeps an order and
no deadline: the first free version goes on sale, then the price goes to
free. **No later build may be numbered 1, 13 or 37**: the project's
build number starts at 38 and `scripts/testflight.sh` refuses less.
**The screens read `model.locked` and a tap asks
`model.permitted(_:)`**, which has already raised the offer when it
answers false; the runtime sets both from `purchases.isFull`
(`followAccess`), and `locked` passes itself to `Downloads.locked` and
`ListenerRoster.locked`. **Locked, nobody is listening**: `roster.active`
is empty and `isActive` false, so `roster.hidden` hides nothing on any
screen, and the listeners, their vetoes and who was listening are kept
and apply again unlocked. The chips draw off with no menu, and a chip,
the plus, a menu's Listeners item (one button in the submenu's place)
and Settings' Listeners row (a lock where the chevron was) raise the
offer. **Locked, the mix row stays** so what unlocking brings back is in
view: each card of two or more picks wears a lock where its style glyph
was, its art and name greyed and faint (the lock alone was easy to
miss), and has no menu, and such a card, the Mix button, Create Mix
(`LibraryActions.open` turns away `LibraryRoute.opensMixer`), a
`ctunes://mix/` link that lands on the builder and both
`MixDraft.play`s ask `permitted(.mixes)`. Play, Shuffle and Mix Albums
on one album, artist, playlist or the favorites stay free from its page
and menu and are still recorded as recents, so **a card of one pick is
no mix** (`model.locks(mix:)`, `permitted(mix:)`): a recent or a pin, it
draws and plays as ever, its menu's ways into the builder (Create Mix,
Edit Mix, Pin…) still asking `permitted(.mixes)`. A lock on it beside
a page that still played the same album only confused. An old pin with
no picks plays the whole library and locks. **Favorites are free
throughout**, hearts included (a heart is the server's own rating,
which every Plex client sets), and their card is one of those.
**Locked, every stream is the
original** (`AudioPlayer.streamQualityLocked`, set by the runtime;
everything but Settings reads `effectiveStreamQuality`), the choice
kept for the unlock; Settings' Streaming Quality, Download Quality and
Download on Cellular rows show the value in effect with a lock where
the control was and raise the offer (`lockedSetting`). **Siri and the
Shortcuts app are free**: `IntentPlayback.ready()` asks nothing of
`purchases`; only `play(mixID:)`, the widgets' tap and a Shortcuts
action, throws `IntentFailure.locked`, for a pin of anything but one
pick, as its card is locked on the Music screen.
**CarPlay and the widgets are free, a mix in them is not**, by the same
rule of one pick (freed 2026-12-21): the feed carries `locked`
(`WidgetFeedWriter.setLocked`) and `WidgetFeed.locks(_:)` says which
cards draw a lock linking to `ctunes://unlock`; the car leaves a locked
mix's row out, since nothing there can unlock it, read when the car
connects and only ever raised after, so a trial that ends mid-drive
keeps its rows. The other gates:
`Downloads.permit` turns away every new pin and
retry (`permitted()`, also asked by the model's playlist, favorites and
artist pins) and `Downloads.locked` holds the cache's pin queue
(`TrackCache.setPinsAllowed`), so a reconcile fetches nothing either
while files already down keep playing. **The pinned root never grows
under the lock**: a pinned track the window fetches because it is
playing lands in the cache root, a pin over a cached file leaves it
there, and both are taken over when pins are allowed again. **Locked, nothing on the
browsing screens reads as downloaded**: `Downloads.state` answers
`.none`, so no tile or row carries a mark, the cover's button is the
bare arrow and every menu's item is Download, all of which raise the
offer; the Downloaded filter reads off whatever was stored and its chip
raises the offer too. What plays is unchanged (`hasDownloads`,
`canPlay`), and the Storage page alone reads `Downloads.onDisk`, so the
files can still be seen and removed. **The home screen says where
the trial stands** (`TrialBanner`, a pill under the title on the browse
root): a ring that empties clockwise around a lock (`TrialRing`, the accent,
`Color.closing` for the last three days), "N days left · Free trial"
and a filled Unlock while it runs; "14 days free · Full version" and
Start before one; an ink pill, "Trial ended" and "Unlock $9.99" after;
nothing once unlocked or before the App Store has answered. A tap
opens the offer, never a purchase. **Its × closes it and leaves the
ring in the bar** ahead of Settings (`TrialChipItem`), which puts it
back; after the trial that chip is a lock on the accent that opens the offer.
Closed is kept per stretch of the trial (`Purchases.bannerHidden`), so
one closed while the trial ran comes back when it ends. Locked, the Mix
button goes grey with a lock where its stack was and the Downloaded
chip fades. The offer is one view, `UnlockView`, as a sheet
(`Purchases.offer`) and as Settings' Full Version page (one row in
every state once the App Store has answered, its lock open while the
full app is); it states the
trial's length, what stops and the price before the trial starts, which
the guideline requires. **The sheet is presented by the topmost host**
(`hostsUnlockOffer()`: the library, Settings, the Now Playing
presentation), since a sheet can't go up from under another, **in the
window that asked** (`Purchases.presents`): with two windows open that
is the one touched last (`TouchedScene`, a recognizer on each window
that fails at once), since every visible scene is foreground-active and
has a key window of its own. The welcome
and the "trial ended" notice go up once each, over a library that has
loaded (`pendingNotice`). **A tester's override** (`Access.Override`,
Settings' Tester section behind a 1.5s press on the version line) forces
any state and makes the two buttons pretend; it shows and counts only
when the verified `AppTransaction` is not production (TestFlight, App
Review, a development build) or in a debug build.

**The app asks for an App Store rating** (`ReviewRequests.swift`, owned
by `AppRuntime`; `ReviewTiming` in PlexKit, tested): five seconds after a
whole album, playlist or mix starts from a screen (`AppModel.recordMix`
calls `collectionStarted`; Siri doesn't record, and the car's cue is
turned away below), when `ReviewTiming.isDue` says so: whole
collections played on five different days, the car's included, the
first a week or more ago (read from the recent
mixes' play dates, no counter of its own), the full app open (bought or
inside the trial, never an ended trial or one not started), once per
version (`review.askedVersion`). Not in a launch where the unlock offer
has been up (`Purchases.offeredThisLaunch`), not before the App Store
has answered (`hasAnswer`), not with a CarPlay scene connected, and only
in a window in front with nothing presented over it but Now Playing
(`quietForReview()` on `PresentedNowPlaying`, counted against that
window's presented view controllers), since starting an album lands
there. It goes through `AppStore.requestReview(in:)` on the scene, not a
view's `requestReview`, so nothing hangs off `LibraryView`. **The system
decides whether anything shows**: three times a year at most, always in
a development build, **never on TestFlight**, so the simulator is the
only place to see it; a release build on the sandbox store doesn't ask
at all, which keeps a TestFlight run from marking the version asked. Settings' Rate Disc Changer row is a link to the
store's write-review page, since a button may not be tied to the request.

`PlexClient` is an actor that injects the Plex identity headers in one place;
no call site should build them by hand. `PlexAuth`, `PlexServerDirectory` and
`PlexLibrary` are actors layered on it.

`AudioPlayer` (`@MainActor @Observable`, in the app target) wraps a single
`AVPlayer` and advances the queue by hand on `AVPlayerItemDidPlayToEndTime`.
AVQueuePlayer's implicit advancement lets the index, now-playing metadata and
UI drift apart. **The one exception is the gapless handover**
(`notes/gapless.md`): the player is an `AVQueuePlayer` that, in the last 20s
of a track whose successor is a file on disk, queues that file behind it
(`armNextIfDue`) and runs on into it; `handOver` then moves the cursor to
match. Built after the end, the next track came in 90–135ms late even from
disk. The queued item is only ever the entry a natural end moves to
(`disarmIfStale` on every queue or repeat change), `replaceCurrentItem`
leaves a queued item queued so `loadItem` and `emptyPlayer` take it out
first, and **ends, failures and ticks are checked against `playingItem`,
not `player.currentItem`**, which is on the queued item a moment before
the handover is recorded. A successor that would stream still loads by
hand with a pause. **A FLAC that has been seeked never ends**: the clock
runs past the audio and no end is announced, so a file on disk is told
its exact end from its STREAMINFO block (`FLACStreamInfo`,
`forwardPlaybackEndTime`), and a streamed one falls to the periodic time
observer, which treats `currentTime >= duration` as the end, guarded by a
per-item flag. Not `duration - 0.25`, which cut the tail off one track in
four. **A seek is made on `playingItem` and starts the handover over**
(`notes/gapless.md`): the queued file comes out and goes back in on a
tick, a seek that lands in the last five seconds leaves the track to end
by hand, one into the last half second is the end, and a completion that
lands after its track has gone reports no position; callers waiting on
a seek hear from the last one made (`seekWaiters`), and a tick far from
where a seek just landed is one cut before it and is dropped
(`settling`). **While `isPlaying`
holds, the player's clock has to move** (`watchProgress`): every other
watch waits on a sign from the player, and the stops that kept coming
back gave none. Stood still on the playing item, on no item or on
another one, the entry is put back (its end taken, or loaded again where
it was) twice, then marked paused; a buffering stream stays
`watchForStall`'s. **iOS
stops the player silently when Siri, a call or a car's voice assistant takes
the audio**, so `AudioPlayer` observes `AVAudioSession.didBecomeInactiveNotification`
(a `.system` source marks the player paused) and `resumptionRecommendationNotification`
(`.shouldResume` plays again), the iOS 27 replacements for `interruptionNotification`.
Without it `isPlaying` stays true over silence and the head unit needs two
play/pause presses to recover. The same marking covers a pause nobody
announced (`watchForSilentPause`: the player paused for a second while
playback is wanted, checked on the live status because `loadItem` and the
end of an item pause on purpose) and a session activation that failed; an
`.oldDeviceUnavailable` route change drops the pending resume so music
never restarts on the speaker. `mediaServicesWereResetNotification`
replaces the `AVPlayer` itself (`rebuildPlayer`) and reloads the track
where it was. **End-of-item notifications and clock ticks are checked
against `player.currentItem`** after their hop to the actor: one from an
item already replaced could advance the queue twice. An entry with no file and
no stream is skipped in `loadCurrentItem`, never left under the cursor,
and every reload after a failure starts at `currentTime`. **The published now-playing rate follows
`AVPlayer.timeControlStatus`, not `isPlaying`.** `isPlaying` is intent (what
the transport buttons show); `playerIsRunning` is whether the clock is
actually running. Publishing rate 1 the moment `play()` is called made a car
head unit extrapolate a ticking timer over silence while the first track
loaded, then snap to zero when audio began. **Now-playing info is written on
state changes only** (play, pause, seek, stall, track change), never from the
periodic time observer: the system extrapolates elapsed time from the rate,
and writing the dictionary every tick was an XPC round trip twice a second
for the whole session, which Xcode's energy gauge rated High while the app
sat in the background. The observer ticks once a second, 0.5s only while a
scrubber is on screen. `AudioPlayer` logs item status and
`timeControlStatus` transitions under `os.Logger` category `AudioPlayer`; read
them with `log show --info --predicate 'category == "AudioPlayer"'` (info-level
lines are dropped without `--info`). **Streaming quality** (`StreamQuality`,
`notes/always-transcode.md`) is a per-device `UserDefaults` setting owned by
`AudioPlayer`: anything but `original` streams every track through the
universal transcoder as HLS/AAC at that bitrate, logged as `stream(192k)`
next to `local`/`local(128k)`/`stream`. The prefetch window follows the
setting: under a cap the next tracks are fetched as MP3 at that cap through
the server's download queue (`notes/transcoded-downloads.md`), so a second
listen on cellular is local. **Download quality** and **Download on
Cellular** are the two per-device settings `Downloads` owns
(`downloadQuality`, `cellularDownloads`, on by default): pins are fetched at
the download quality, and with cellular off `Downloads` closes the cache's
gate (`setDownloadsAllowed`) whenever `NWPathMonitor` says the path is
expensive, which parks pins and the play cache alike and reads as waiting
on every badge. That monitor answers cost only, never reachability. Every
shuffle in the app (mixes, favorites, album shuffle, the Now Playing toggle)
is a spread shuffle by artist then album (`SpreadShuffle.swift`,
`PlexTrack.shuffleGrouping`), not a uniform `shuffled()`, its gaps drawn
40% either side of even (`spreadSway`) so equal artists don't come round
in one fixed order, **and goes
through the model** (`AppModel.shuffled`, `albumShuffled` and `ordered`
in `SonicShuffle.swift`), which steers it round rough handovers; the
Now Playing toggle through `AudioPlayer.shuffleRefinement`. Never call
`spreadShuffled()` or `PlayStyle.ordered` from a screen again.

**The queue survives a cold launch** (`QueueSnapshot`, `QueueStore` in
PlexKit, `Application Support/ctunes/Queues/<storageKey>.json`, per
account and library, never synced): `AudioPlayer` writes the tracks, the
cursor, the pre-shuffle order, repeat and the position a second after
any queue change, on pause, seek, the trip to the background and exit,
and every 20–30s of play (not every tick: battery). `AppRuntime`
restores it paused the moment a library opens (`restore`, from disk,
before the server answers) without loading an item; `isRestored` holds
until the first `loadCurrentItem`, which wakes the remote commands. A
queue played out removes its file. In the Now Playing column a restored
or empty player shows `NowPlayingIdleView` instead: the resume card
(dated by `restoredSavedAt`), then three albums listed plainly with no
tagline, only "Played …", one per slot: one of the top tenth of On
Rotation's order (`catalog.rotation`), one at random, one of the
bottom tenth of the albums ever played (no play in the year's history,
longest ago first, then the lowest scores; each pool at least 5), the random slot filled last so a tiny library's
albums go to the slots with a rule first; 4
tracks or more (no singles), nothing played in the past week, under the vetoes, downloads only when the
server is unreachable, played whole and recorded as a recent mix.
AirPlay there is the strip's, not the column's. Without the column the
mini player keeps its play and next while `isRestored` (play resumes
where it was; a bright Resume in their place was too loud), and opens
the same idle view (`PresentedNowPlaying`),
which turns into the player in place once it plays; Siri's Resume works after a cold launch.

**Browsing** (`AlbumBrowse.swift`, `AlbumBrowserControls.swift`,
`BrowseItems.swift`): the arrange chip is two menus. The first, its glyph
the current layout, holds what to browse (`BrowseSubject`, on the root
and Quick Mix only) and the layout (`BrowseLayout`, grid or list);
the second holds the sort (`AlbumView`). The Downloaded filter is the
round chip at the head of the listener row (`IconChip` in
`ListenerChips.swift`), filled like an active listener while on. The
sort is per screen (`albumView`, `artistView`, `mixView.<kind>`), and
so is the layout (`browseLayout`, `artistLayout`, `playlistsLayout`,
`mixLayout`), so the root can stay a grid while an artist's page reads
as a list. The four sorts apply to every scope
and only the Artists view's name changes with it (`title(in:)`): "A to
Z" over artists, "Release Date" on an artist's page, where
`AlbumBrowse.groups(scope: .discography)` keeps it flat. `AlbumTile`,
`ArtistTile`, `AlbumRow`, `ArtistRow` and `BrowseRow` are the one
drawing of an item; `BrowseList` is the list layout's stack, a
`LazyVStack` with hairlines, never a `List`.

**Search** (`SearchView.swift`, `LibrarySearch.swift`) is its own page,
`SearchRoute`, that follows the bottom pill: opening the pill pushes it on
top of whatever page is up, closing the pill (the ×, or back past the
page) pops it, and a page opened from a result folds the pill to its icon
and keeps the query, so back lands on the same results. `LibraryView`
tracks where the page sits as `searchDepth`; under Quick Mix the pill
filters the builder's pool instead and no page is pushed. The page shows
what was opened from it before while the field is empty ("Recently
Searched", `RecentSearches`, 20 per account and library in `UserDefaults`, a track
stored whole so it can play again), otherwise up to three names to finish
the query with and one ranked list of artists, albums and songs
(`LibrarySearch.hits`): an item's own name first, prefix before word
prefix before inside, artist before album before track at each; a match
only through a parent's name after; the best 50 tracks. Artists and
albums are matched on the phone from the `LibraryCatalog` the browse root
loads (shared so opening search never refetches); tracks are asked of
the server as the query settles, keyed on the library generation as
well, since a search opened on the snapshot while the server was still
being found must ask again once it answers. Offline, the same word-prefix
match runs over the tracks on disk. Tapping a song plays its album from
that song; its `···` is the track menu with the song as its only sibling.

**Playlists** (`PlaylistView.swift`, `notes/playlists.md`) are the third browse subject beside Albums and
Artists, so the grid, the list layout, the sorts (A to Z, Recently
Updated by `updatedAt`, Most Played by `viewCount`, Back Catalog) and the
Downloaded filter come for free. There is no separate playlists page:
under the root's Playlists subject the Favorites tile leads, then a New
Playlist tile (online only), then the playlists, deleted from the item
menu; the CarPlay tab bar has a Playlists tab, the favorites its first
row. `AppModel.playlists` is the section's list
(`/playlists?playlistType=audio&sectionID=`), fetched with the browse
root's other requests and after every write, so the Add to Playlist
submenu is synchronous; `playlistGeneration` bumps on every write and
the page's `.task(id:)` keys on it, so an add from another screen's menu
lands on the page behind it. The page is the Favorites page's shape (a
`List` under Play and Shuffle cards, the composite as its ground), rows
keyed by `playlistItemID` where the server gives one and by position on
a smart playlist, whose items have none. **A smart playlist's list
counts are stale** (measured off by up to half): the tile says "Smart
playlist" and the page counts what it fetched. **Vetoes apply when a
playlist plays, never when it is built**: every veto (`hides(track)`
with no container), since the playlist is a mixed bag. Edits (Edit
mode reorder, swipe to remove, Rename, Delete, Add to Playlist, New
Playlist…) are regular playlists only, online only, optimistic and
reverted by a reload on failure, never queued; the name and delete
prompts are `LibraryNavigator.composing/renaming/deleting`, hosted by
`LibraryView` since the menus sit on tiles. Offline the snapshot holds
the list and `OfflineStore` the items of every playlist opened
(`<server>/playlists/<rk>.json`); a pinned playlist is a group beside
the favorites, never a node in the pin tree.

**Shortcuts** (`SavedMixes.swift` in PlexKit, `ShortcutsView.swift`,
`MixBar.swift`) are the row of mix cards at the top of the browse root
(`MixesRow`, read from the left): on a full-width band, a small dashed Mix button at its left edge (the only way into the builder from
the root; the builder is "Mix" on screen, Quick Mix in the code), the
pinned mixes in their order, then the recents, newest nearest the
button. The mixer's accent is `Color.mix` (the picks' ring and check
too), and the favorites are drawn as the square
`FavoritesArt` everywhere. A `SavedMix` (a pin) is a set of picks
(`[MixPick]`: the favorites, a playlist, an artist or an album, each
with its title and thumb saved beside the key, identity being the kind
and key) plus a `PlayStyle` and a name. **The builder offers two
styles, chosen by the picks** (`PlayStyle.cases(for:)`): Play and
Shuffle for one album, playlist or the favorites, Mix Albums and
Shuffle for anything else. The builder's pool has a Playlists subject
with the favorites at its head, so the default Shuffle Favorites (under
the fixed `SavedMix.starterID`) is a pin like any other; an emptied
list stays empty. **Quick Mix has no Save**: a tap checks an item in
place, and while the builder is up the mix bar replaces the mini player,
empty or not ("Nothing selected"). The picks live in `MixDraft`, owned by
`LibraryView` and in the environment. The bar's chevron opens a review
sheet, and its buttons play without opening Now Playing, after which the
picks clear. Every mix played (the bar, a card) and every whole
collection played anywhere (Play, Shuffle or Mix Albums on an album,
artist, playlist or the favorites, from its page or menu; not a track
tap) is recorded as a `RecentMix` through `AppModel.recordMix`, which
also notes the queue entry it started so the card reads Playing while
that queue lasts (`RecentMixes.swift`): identity is the *set* of picks,
ranked last played first and then by frecency (30-day half-life), 20
kept. **Recents sync, merged rather than last writer wins**
(`RecentMixHistory` under `recentMixes.<account>.<server>.<section>` in
iCloud, a copy in `UserDefaults`): the union of every device's play
dates (the last 50, whose count is the "played N times", "50+" at the
cap), picks and style from the copy played last, and a removal (Remove,
or an edit moving a pin's picks) kept as a date that drops every play
up to it, for 90 days. Every save merges iCloud's copy in first, and a
pull pushes the merge back when iCloud lacks part of it. The Playing
mark and the row order stay on the device. A card's tap plays
it in place. **The row never re-sorts while the app runs**
(`MixDraft.rowOrder`): a card jumping on play, a pin, or on the way
back to the screen, carried it out of view. A pin's row id is the pin's,
so an edit keeps its slot; a recent pinned or a pin removed changes id
but keeps its slot (`rowKeys` matches it by picks); only a mix never
shown leads. An edit carries the pin's play history to its new picks
(`RecentMixes.moving`), so the old picks don't linger as a recent. Its
long press offers both styles, the pick's page, Create Mix, and:
- for a recent: Pin… (`SaveMixSheet`, name prefilled by
  `suggestedName`), Remove from Recents;
- for a pin: Edit Mix, Remove Pin.

Every artist, album and playlist menu also has Create Mix
(`LibraryRoute.mixer`, off in the builder's own pool), which replaces
the bar's picks. **A push from a context menu waits ~450ms for the menu
to close** (`MixesRow.afterMenu`, the `.mixer` route): pushed at once,
the builder opened and the stack fell straight back.

**Editing a pin is a mode** (`MixRoute(mixID:)`, from Edit Mix on the
card's menu) and its one editor: the page is titled "Edit {name}", Cancel
and Save replace back, and the sheet opens at once as `MixEditSheet`:
the Pin Mix sheet's own form (`MixForm`: name, plays as, the picks),
the picks removable there and added behind it.
`MixDraft.beginEditing` sets the unplayed picks aside, `saveEdit` and
`endEditing` put them back, and the builder pops itself when editing
ends. Nothing picked plays nothing: there is no
whole-library mix, though an old pin with no picks still plays. **The list is
per account and library** (a pick is that library's content): it syncs
whole under the iCloud key `shortcuts.<account>.<server>.<section>`
(`AppModel.storageKey`), last
writer wins, with a `UserDefaults` copy under the same key, and
`AppModel.libraryChanged` swaps it in when the library changes; none
show before a library is open. The builder's unplayed picks are kept the
same way (`mixPicks.<account>.<server>.<section>`, JSON). A card plays through
`LibraryActions.play(_ mix:)`, which fetches every pick concurrently
(`tracks(of picks:)`, pick order kept, each track once), applies every
veto since a mix is a mixed bag, and orders by the style; the builder
plays through the same fetch.
**A card whose every pick is hidden for the active listeners is left
off the screen**: an artist or album by its veto or a wider one, an
artist with every album vetoed, the favorites or a playlist once their
tracks are known and none survive, which is why the root fetches the
items of every playlist a pin names. **Pins are managed from their
cards alone** (Edit Mix, Remove Pin; there is no Settings page and no
reordering): they keep the order they were pinned in, which the
Shortcuts widget follows too. The root's Playlists subject
leads with a Favorites tile so the page is reachable without a pin.

**Item menus** (`ItemMenus.swift`): `ArtistMenu`, `AlbumMenu`,
`PlaylistMenu`, `FavoritesMenu` and `TrackMenu` are the one place an
item's actions live. **Every menu keeps one order, in Title Case**:
playback (Play, Shuffle, Play Next, Add to Queue), then Go to (narrowest
first) and Create Mix, Favorite, Add to Playlist, Rename, Listeners,
and the download items last, so Remove Download ends the menu. Remove
from Queue leads its menu, Remove from Playlist sits just above the
download items, and only Delete Playlist comes after them. Glyphs come from
`MixPickKind.symbol` (an album is `opticaldisc`) and `MenuSymbol`:
Create Mix is `slider.horizontal.3`, taking an item out of a list
(queue, playlist, recents) is `minus.circle`, and the trash is only
for deleting a playlist itself.
Every tile, row, cover and name gets one as a long-press `.contextMenu`,
a track row also opens it from the `···` (`MoreButton`) at its trailing
edge, and the album and artist pages put theirs behind a `···` toolbar
item. The swipes left are Unfavorite on the Favorites list and the
playlist removes and deletes. **A row's long press goes through
`rowContextMenu` (or `BrowseRow`'s own preview)**: the default preview is
a snapshot with a clear ground, which lifts as bare text. **In a
`List`, a `.contextMenu` on any part of a row is the whole row's**: the
album page is a `ScrollView` so a long press on the cover is the cover's
alone. A menu hides what its screen already answers (`showArtist`,
`showAlbum`) and a track's `TrackPlacement` decides the queue items: in a
list, Play and Shuffle play the list from that track (Shuffle keeps it
first); in Up Next, Play Next and Move to End move the entry rather than
copy it; on the playing track there are none. Every menu has a Download
item, or Stop/Retry/Remove Download once pinned; an item under a wider pin
reads as pinned and Remove narrows that pin. Play, queue, hearts and
downloads are hidden offline; the Listeners submenu is the per-artist veto
and works offline. Fetches for a tile (an artist's
or album's tracks) run in the menu action; nothing to play is posted to
`LibraryNavigator.notice`, which `LibraryView` alerts.

`TrackCache` (PlexKit actor, `notes/track-cache.md`) keeps whole track files
under two roots with one sequential pump: `Caches/Tracks/<server>/<partId>-<stamp>.<ext>`
for played and upcoming tracks, LRU-evicted at 2 GB, and
`Application Support/ctunes/Offline/Tracks/…` for pinned tracks, uncapped,
never evicted, excluded from backup. A transcoded copy is
`<partId>-<stamp>-q128.mp3` beside the original's name; **everything is
keyed by the stem** (`PlexPart.cacheKey`, the window, the pins, the
failure memo, the inventory) and a root holds one copy of a part, the
last fetched. `localURL(server:part:quality:)` takes the pinned root at
any quality first (a pin is an ask to play from disk), then the cache
root at the asked quality or better; nil quality is anything, which is
what offline asks. A `TrackSource` under a cap carries a
`DownloadQueueJob`, and `DownloadQueueClient` runs add → poll → `/media`
→ delete on `/downloadQueue`; a queue that refuses (404 on an older
server, 401/403 for a token without the feature, or an item `error`)
gives a **pin the original file** and fails the window's copy, remembered
per server for an hour. `AudioPlayer` plays the local file when one
exists and streams otherwise, and after every queue or cursor change hands
the cache a window of the next three entries plus the current one at the
streaming quality; the pump serves the window before the pin queue, and
`retain` never cancels a pinned fetch. A file pinned while in the cache
root is renamed, never fetched twice, when it is as good as the pin asks.
A local item that fails to load is evicted and re-loaded from the stream
URL, or skipped offline. Keep the stream fallback and the `-1005` retry:
the cache is an optimisation, never the only path. **A track the
server answers for is played from whatever of it can be had, and is
never a reason to ask where the server is** (`unreadable`,
`serverRefused`, `refusedItem`). A library kept at home has files named
for one format and holding another. The one found here, an M4A named
`.mp3` with an ID3v2 tag written in front of it, is opened by neither of
AVFoundation's parsers (-11849, whatever MIME type it is told), **and
the server's own transcoder can't decode it either** (most likely its
chunk offsets, which don't count the tag): every transcode of it dies (the
download queue's `transcoderError`, each HLS segment a 404). Under a
quality cap that is every stream of the track. With the tag gone the
same bytes play, so:
- the cache mends it on the way in (`LeadingID3Tag`, in `fetchOnce`), and
  a file already on disk that fails to load, playing or queued, is
  mended where it lies and loaded again;
- **a window copy the server can't transcode comes in as the original**
  (`DownloadQueueClient.Failure.failed`), the one case an original sits
  behind a cap: there is no other copy to have;
- **a stream that can't be had falls back to the file** (`playFromFile`):
  the original fetched whole and played from disk. That is an original
  stream that fails to decode twice, a transcode still refused after its
  decision (`notes/always-transcode.md`, finding 7), and a transcode that
  stalls with the server answering each segment with a status before
  anything has played. Once an entry; nothing coming of it, the queue
  moves on.
A file that can't be mended and can't be read is evicted and its part
remembered (`transcodeOnly`, by `cachePath`, so a file fixed on the
server is the original again): it streams through the transcoder at 320k
whatever the setting or the lock, and is left out of the prefetch
window. Read as a lost connection instead, that one track was ten
seconds of silence under a playing button, and the second report inside
the probe's throttle took the app offline, every track not on disk
greyed for half a minute. **The simulator had only ever played it at the
original quality; the phone was set to 128k**, where the failure is the
server's and comes as a stall, not an error. Check a playback fix at a
capped quality too (`streamQuality` in the app's preferences,
`CTUNES_DEV_ACCESS=unlocked`).

**Sonic analysis** (`SonicKit`, `SonicLibrary.swift`,
`notes/sonic-analysis.md`) is the phone reading the files it already
holds. `SonicAnalyzer.analyze(url)` decodes to 16 kHz mono and returns a
`TrackFeatures`: tempo, key, tuning, BS.1770 loudness, brightness, and a
`TrackStart` and `TrackEnd` (cold, gradual, ring-out or fade, with the
chord still sounding), about a second a track in a Release build and six
to thirteen in Debug. `SonicLibrary` is `model.sonic`, reached through
the model so no screen needs another environment object, and keeps them
in `Application Support/ctunes/Sonic.sqlite` (`FeatureStore`) under
`PlexTrack.analysisKey`: the `plex://` GUID, else the server and rating
key, **with an alias from the server and rating key**, since a list
saved by a build that read no GUID names a track only that way and was
analysed twice without it. The alias row also carries the track's album
(`FeatureStore.Name.group`, `server/albumKey`), which is how the records
are counted against one library; `note` files a record the first build
wrote without one the next time its track is seen. **Nothing is fetched
for analysis.**
`AppRuntime.followSonic` offers the queue's window (the playing track
and the next three) whenever the queue moves or a file lands
(`downloads.generation`, since the cache's event stream has one
consumer), one track at a time at utility priority; the downloads
(`OfflineStore.pinnedTracks`) follow, on battery too, held only by Low
Power Mode or a warm phone (`activity` is `parked` with which), and one
of them that starts playing jumps the wait. A track with no file has no
features unless another device read it, and every reader takes nil.
**The records cross devices through iCloud's key-value store**
(`SonicLibrary.sync`, `FeaturePack` in SonicKit), not CloudKit, whose
schema has to be deployed by hand before a TestFlight build can save a
record: 45 bytes a track (every number at the precision something reads
it to, and only the ending's chroma) under the server's rating keys for
the track and its album, in 32 packs a server (`sonic.<server>.<album
key mod 32>`) of at most 500 tracks, 700 KB between them all, so about
15,000 tracks a server and never the store's whole 1 MB, which the
listeners and the mixes share. Past that whole albums are left out,
highest keys first, and a device reads those itself. The exchange takes
what this device lacks and writes back any pack it can add to (iCloud's
copy of a track stands), at launch, on a change from outside, when the
analyser runs dry and every two minutes of a long run; a later build's
pack is left alone. **Reset is every device's**: it dates itself in
`sonic.reset` and removes the packs, and a device that hears drops what
it read before that date. **All of it is part of the full app**
(`Access.Feature.soundAnalysis`, `SonicLibrary.locked`, which
`model.locked` sets): locked, nothing is read and nothing goes to or
from iCloud, and no track reads as analysed (`features(for:)` is nil),
so every shuffle is the plain one and the badges are gone; Settings' row wears a lock where the chevron was and raises the
offer, as Play Similar does. What was read is kept, here and in iCloud,
and counts again unlocked. What shows: the
playlist editor's `ClashEar` in the ···'s place, and Settings' Sound
Analysis page (`SoundAnalysisView.swift`, the row under Storage):
`SonicLibrary.overview(server:albums:)` for the open library as the
Storage page's card (read of the library's tracks, a line under the bar
while it works or is held), **the open library's tracks and no
other's**, what is waiting and the Settings row's count included, then
one takeaway over one picture
each for tempo (a histogram, the middle half full), key (the
circle of fifths, a `Canvas` at a fixed size, each wedge lit in
proportion to its tracks, **every gap between wedges one width**) and
how tracks start and end, then Reset. No footers under the findings and
no legend. **A color a section**: the accent for how far along, then
`Color.analysisTempo`, `analysisKey` and `analysisShape`, fainter for
what is fewer or gentler. **The ear marks a track that clashes with the
one before it** (`ClashEar`, `SonicLibrary.clash`, `Seam.reasons`): the
shuffles' own measure, a clash of key (the chord still ringing at the
end scored against the next track's key, a fade falling back to its own
key's tonic chord; a clash under -0.5) or a jump in loudness, and a tap
says which in a popover. A handover that is fine shows nothing: the
green, amber and red badges on every row went. The Tester section's
Debug Sound Analysis (`SonicLibrary.debugsAnalysis`, off by default) puts
the same ear on Now Playing's queue and a track's tempo and key in its
menu ("118 BPM · E minor", a disabled item), which nobody else sees. Opening the editor
asks for every row's file at once. The thresholds describe key distance
and are not tuned to anyone's ear: albums' own running orders score no
better than random pairs. **Shuffles and Mix Albums are steered by
it** (`Seams.swift` in SonicKit, `SonicShuffle.swift`): a seam is rough
when the key clashes or the loudness jumps more than 6 LU
(`Seam.isRough`), and `seamsRepaired` makes one pass over the spread
shuffle swapping a rough seam's incoming track with one of the next
four, when that leaves fewer rough seams, puts no more of one artist's
tracks together and moves nothing more than six places from where the
shuffle put it; the first track never moves. Mix Albums scores an
album's last track into the next one's first, takes the best of 200
album orders and repairs that. A track not analysed is never rough, so
with nothing analysed these are the plain shuffles; filter (vetoes,
what can play) before ordering. Each shuffle logs what it found under
category `Sonic`, and the Tester section's Smooth Shuffles switch
(`SonicLibrary.smoothsShuffles`, on by default) turns it off to hear
the two side by side. `scripts/sonic/shuffle-seams.py` is the
measurement: 35% of a shuffle's seams rough, 10% after. **The server's
own sonic analysis is separate**: `PlexTrack.hasSonicAnalysis` (`musicAnalysisVersion` above
0) gates the menu's Play Similar, which plays the track and then
`/library/metadata/{rk}/nearest` under every veto. **SonicKit's type is
`TrackTransition`** because every view file imports SwiftUI's
`Transition` beside it.

**Autoplay** (`Autoplay.swift`, `AutoplayPicker` and `TagIndex` in
PlexKit, `notes/autoplay.md`) keeps a queue going: two entries from the
end it appends twenty single tracks, one to three an artist
(`AutoplayPicker.share`) and ordered by `AppModel.shuffled` like any
shuffle, whatever was queued (whole albums after an album was built and
dropped the same night; two an artist dealt round in turn read as a
formula and went too).
Who is close comes from the artists' `Style`, `Mood` and `Similar`
tags, which only the full records carry: `LibraryKey.artistTags`,
fetched as `/library/metadata/{a,b,c}` a hundred keys at a time and
**stale after a day, not 60s**. Draws are weighted by the score
squared, and among an artist's tracks lean a little to the hearted
and the often played (it was the least played until 2026-12-19).
`Autoplay` is owned by
`AppRuntime` and follows the player through `Observations`; the player
marks what it appended (`autoplayEntries`, kept in the saved queue) and
**takes it back before Add to Queue and before the shuffle toggle**
(`dropAutoplay`), so the listener's own queue is what those act on.
With no server it picks from the files on disk. On by default, part of
the full app, off under Repeat All. **Up Next reorders by a held drag**
(`AudioPlayer.moveUpcoming`), no ··· on its rows; what the listener
places, and everything ahead of it, stops being Autoplay's. **A change
of listeners made by hand offers to take what it hid out of the queue**
(`QueueCleanup`, `AppModel.hiddenChanged`, `notes/listeners.md` rule 8).

Listeners (`ListenerRoster`, owned by `AppModel`, `notes/listeners.md`)
sync through `NSUbiquitousKeyValueStore` under one `listeners.<account>`
key holding the `[Listener]` JSON, last writer wins: the roster is the
signed-in Plex account's, empty while signed out. Every listener is the same:
renamed, recolored, removed; there is no owner. A first launch starts with
one, "Me", listening (`ListenerRoster.starter`), under the fixed
`Listener.starterID` so two devices set up before iCloud syncs agree on
it; an empty roster stays empty. The active set is per
device and never leaves `UserDefaults`, which also keeps a full copy so
launch never waits on iCloud. The store needs the
`ubiquity-kvstore-identifier` entitlement in `App/ctunes.entitlements` and
iCloud enabled on the App ID; a build signed without it silently stores
locally and nothing syncs. **A veto is a `Veto`: an artist, album or track
target plus the title it was saved with**, since a track can't be named
from any list the app holds. **A veto belongs to the library it was made
in** (`Veto.library`, a `LibraryID`): the roster stores every library's
in `allListeners` (what is saved and synced) and answers for one,
`roster.library`, which `AppModel.libraryChanged` sets; `listeners`,
`hidden` and every count carry only that library's, and a toggle files
the veto under it. A veto from another library is neither listed nor
applied. A decoded veto with no library (from before this) is dropped.
`roster.hidden` (empty while the full app is locked, `roster.locked`)
is a `VetoSet` of the active
listeners' keys per kind, with one rule everywhere: an item is hidden by
its own veto or any wider one (`hides(album)`, `hides(track)`), and
playing a collection skips only what is hidden *inside* it
(`hides(track, within: .album)` counts the track's veto alone, `.artist`
the track's and its album's), because the collection itself was opened on
purpose. Vetoes never absorb each other: un-vetoing an artist leaves
their album vetoes in place. The album and artist pages have no avatar
row of their own (their `···` menu's Listeners submenu sets the veto);
`HiddenRightNowLabel` under the art says when the page is hidden for
who is listening, and when a wider veto is what hides it. Every artist, album and track menu has
the Listeners submenu (`ListenersMenu`, fed a `VetoScope`), which disables
a listener's toggle when a wider veto already covers the item. The
listener's page lists every veto in one list, artists first, a caption
telling the kinds apart; artists are added there from the library, albums
and tracks only from their menus and pages.

`OfflineStore` (PlexKit actor, `notes/offline.md`, `notes/downloads.md`,
`notes/unified-library.md`) owns the saved copy of every library request
(`save(_:for:)`/`load(for:)`/`savedAt` by `LibraryKey`: the section's five
lists under `<server>/<section>/`, the per-album, per-artist and
per-playlist lists under `<server>/albums|artists|playlists/`, each one
file written only from its own successful response and dated by its
mtime), the `server.json` record a launch with no network opens from, the
pins (artists, albums, tracks, and the favorites toggle per library:
`favoriteSections` in the manifest; the favorites file is the one
favorites list whether or not the pin is on, reconciled against the files
when it is), and the covers and portraits, all under
`Application Support/ctunes/Offline/<server>/`. A `library.json` from
before the per-request files is split into them on first read. It hands
`TrackSource`s to the cache and reads the file system for status;
per-track download state is never persisted. **The three pin kinds form a tree and
stay disjoint**: pinning an artist absorbs their album and track pins, and
removing an album or track under a wider pin narrows that pin to what is
left (an artist becomes album pins on the other albums, an album becomes
track pins on the other tracks) rather than dropping it. A file is wanted
while any pin or the favorites group lists it. `inventory(server:)` is the
one read: every pin, every file's size from one walk of the pinned root,
and an `AlbumDownloadStatus` per album that `DownloadState` turns into
`.none`, `.downloading`, `.partial` or `.complete`; an artist's state is
the rollup over the section's album list, so an album never browsed still
counts by `leafCount`. Offline, a file in either root is playable, so an
album half-played before the server went away still lists and plays those
tracks; artwork falls back to the online URL so `ImageLoader`'s disk cache
can answer. `Downloads` (app target) mirrors the inventory onto the main
actor from `cache.events`, coalescing refreshes. `DownloadMark` is the one
drawing of a download's state, on the art badge (`DownloadBadge`), the
cover's button (`DownloadOverlay`) and, as SF Symbols, the menus and
track rows (`TrackDownloadGlyph`): a bare arrow to download, a stop
square inside a ring that fills clockwise while downloading (tap stops),
a dotted ring around the arrow while waiting (the server away or every
fetch in backoff; tap asks then cancels, the menu also offers Retry), the arrow
inside the ring at how far it got for partial (tap downloads the rest),
the arrow inside the whole ring for complete (tap asks, then removes;
never a check mark, which is the mixer's selection). Remove Download is
`xmark.circle` everywhere and, like Cancel, always confirms: a menu posts a
`DownloadRemoval` to `LibraryNavigator.removing`, which `LibraryView`
hosts as the one dialog; the Storage page hosts its own. The manager is the Storage page
of Settings (`StorageView.swift`): a bar of downloads and play cache
against the phone's capacity, then favorites, artist → album → track pins
each removable by swipe, then the play cache with its size, a per-device
`UserDefaults` setting owned by `AudioPlayer` (`cacheLimit`) that the
cache is built with and told about on change.

## Plex API constraints

These were measured against a real server; several contradict what the API
appears to offer.

- **Albums for an artist come from
  `/library/sections/{key}/all?type=9&artist.id={ratingKey}`, never
  `/library/metadata/{artist}/children`.** The children endpoint under-reports
  for ~15% of artists (8 albums where 13 exist; 0 where 1 exists).
- **`local: true` does not mean reachable.** A server advertises one connection
  per network interface, several of which are virtual adapters. Probe every
  connection concurrently and let reachability decide; rank only breaks ties.
  Probing in rank order stalls for the full timeout on each dead address.
- **A server shared with the account 401s the account's plex.tv token.**
  Each `/api/v2/resources` entry carries its own `accessToken`; probes,
  the library and every stream and artwork URL use it (`PlexServer.accessToken`).
  An owned server takes either, which is why this only shows on a shared
  account. The last one is kept in the keychain for offline artwork URLs.
- **`Accept: application/json` is required** or the server answers in XML and
  decoding fails with an unrelated-looking error.
- **`X-Plex-Client-Identifier` must be stable across launches**, or every launch
  registers a new device on the account.
- **`AVPlayer` won't attach custom headers to media requests**, so stream URLs
  carry `?X-Plex-Token=`; everything else uses the header.
- **The universal transcoder
  (`/music/:/transcode/universal/start.m3u8?protocol=hls&…`) is a 400 for an
  iOS client unless `X-Plex-Client-Profile-Extra` adds a music transcode
  target**, and the whole identity has to ride the query. The variant
  playlist and segments need no token. `musicBitrate` is honoured.
  **`fastSeek=1` is required**: without it a segment past the cut point takes
  ~2.2s and AVFoundation gives up after 1s, stalling the item for good.
  **Use a fresh `session` per item**: the next track under the key the last
  one streamed from gave 30s of 404s. **Never send a `stopped` timeline
  report on a track-to-track move**: the server terminates the client's
  current transcode on it, and a fire-and-forget stop for the old track
  lands after the new start. The next `playing` report carries the session
  on. Measurements in `notes/always-transcode.md`. The server's own log is
  at `GET /diagnostics/logs` (a zip) and names the request that killed a
  session.
- **Transcoded downloads are the server's download queue**, `POST /downloadQueue`
  (one per client identifier), `POST /downloadQueue/{q}/add?keys=/library/metadata/{rk}&protocol=http&directPlay=0&directStream=0&musicBitrate=N&X-Plex-Client-Profile-Extra=add-transcode-target(…container=mp3&audioCodec=mp3)`,
  `GET …/items/{id}` until `available`, `GET …/item/{id}/media` (singular),
  `DELETE …/items/{id}`. It never touches the one live music transcode the
  account gets, so a stream plays through it; it is sequential; it is MP3
  whatever container is asked for, VBR under the cap, so the label says
  "up to"; items stay listed until deleted. **The identity needs a client
  profile**: the CLI's (`macOS`/`CLI`) fails every add with a decision
  error, the app's iOS one works. `notes/transcoded-downloads.md`.
- **A new track's first range request intermittently fails with
  `NSURLError -1005`** when CFNetwork reuses a keep-alive connection the server
  has dropped. `AVPlayer` then sits on the failed item with no error surfaced,
  which looks like playback stopping after one track. `AudioPlayer` watches
  each item's `status` and rebuilds the item on failure; don't remove that.
- **`Part.size` is the size at scan time and goes stale.** A file retagged
  after the scan is served at its new length while the metadata keeps the
  old one (every track of one album was off by ~2%). `TrackCache` checks a
  download against the response's `Content-Length` and falls back to
  `Part.size` only when the server sends none; comparing against `size`
  made those albums fail silently and sit in the downloading state forever.
- **`forwardUrl` is ignored for a custom scheme.** Nothing redirects back to the
  app, so auth polls while the browser sheet is open and cancels it on success.
- Response typing is loose: `ratingKey` is a string, `hasThumbnail` is `"1"`.
  Write DTOs against captured fixtures, not assumptions.
- A server can expose several libraries of type `artist` (audiobooks included),
  so the section choice is persisted rather than inferred, per account and
  server (`selected-section-key.<account>.<server>`): section keys are small numbers every
  server reuses.
- **Sonic analysis is a per-library setting and off by default, Plex Pass
  or not** (`/library/sections/{key}/prefs` → `musicAnalysis=false` on all
  three libraries here). Off, tracks carry no `musicAnalysisVersion`,
  `/library/metadata/{rk}/nearest?limit=50&maxDistance=0.25` is a 200 with
  `size: 0`, `/library/sections/{key}/stations` is a 404, and a
  `track.musicAnalysisVersion=1` filter is ignored and returns every
  track. **No analysed track's record and no `/nearest` answer with
  tracks in it has been captured**: `LooseInt` decodes the version as a
  number or a string, and the `nearest` test answers with an album's
  track list by assumption. Every track list carries `guid`: `plex://track/…` for a
  matched track, `local://…` otherwise (165 of 1,262 here).
- **Two part downloads at once from one client are cut short**
  (`IncompleteRead`, or a 503) often enough to matter over a remote
  address; one at a time completes. `TrackCache`'s pump is sequential
  already; the scripts under `scripts/sonic/` fetch one at a time too.
- **Ratings: `PUT /:/rate?identifier=com.plexapp.plugins.library&key={ratingKey}&rating=N`**,
  `N` in 0–10, `-1` clears. The app treats only a full 10 as a favorite. Query
  favorite tracks with `/library/sections/{key}/all?type=10&userRating=10` —
  exact match. `userRating>>=10` returns nothing even though `>>=1` works.
- **Track search is `/library/sections/{key}/all?type=10&title={q}`, and
  `title=` is not a substring match.** Every word of the query has to
  start a word of the track's title, its album or its artist,
  case-insensitive: `velvet` returns every Velvet Underground track,
  `sunday%20mo` returns "Sunday Morning", `unday` returns nothing. It is
  a search, not a filter, so the app re-ranks what comes back.
  `/library/sections/{key}/search?type=10&query=` answers the same.
- **The album list comes from `/library/sections/{key}/albums`, not
  `all?type=9`.** Same albums, same fields, plus `leafCount` (track count),
  which `all?type=9` omits however it is asked. The per-artist query stays on
  `all?type=9&artist.id=`.
- **Play history: `/status/sessions/history/all?librarySectionID={key}&viewedAt>={unix}&sort=viewedAt:desc`**,
  one track play per entry with `parentKey`/`grandparentKey` as
  `/library/metadata/{rk}` paths, not rating keys. A year of plays is ~5 MB
  and under a second on a LAN, so it is fetched whole, not paged. Foundation
  encodes the filter as `viewedAt%3E=`, which the server accepts;
  `%3E%3D` is a 400. A few entries have no `parentKey` at all. The "On
  Rotation" view (`Rotation` in `AlbumBrowse.swift`) scores each album as
  the sum of `0.5^(age/60d)` over its plays divided by `sqrt(leafCount)`
  (dividing by the count itself put every single on top), and falls back to
  `viewCount` when there is no history.
- **Playlists: `/playlists?playlistType=audio&sectionID={key}` filters by
  section** (an audiobook playlist never shows under Music); `smart` is a
  real JSON bool; `composite` is a path the photo transcoder renders as a
  2×2 of covers and its stamp changes with every edit. `/playlists/{rk}/items`
  decodes as tracks plus `playlistItemID`, absent on a smart playlist;
  fetch whole, the 1,221-track one is 1.9 MB. **The list entry's
  `duration` is milliseconds; the items container's is seconds.** The
  list's `leafCount`/`duration` are stale for smart playlists. Writes:
  `POST /playlists?type=audio&smart=0&title=…&uri=server://{machineIdentifier}/com.plexapp.plugins.library/library/metadata/{k1,k2}`
  answers with the new entry (a bare `uri` with no keys makes an empty
  playlist; no `uri` at all is a 400); `PUT /playlists/{rk}/items?uri=…`
  answers with `leafCountAdded` on the container and **silently drops
  tracks already in the playlist**; `PUT …/items/{id}/move[?after={id}]`
  (no `after` is the top); `DELETE …/items/{id}`; `PUT /playlists/{rk}?title=`;
  `DELETE /playlists/{rk}` is a 204. Titles go through the strict encoder.

## Concurrency hazards hit here

Both of these compiled fine and crashed at runtime:

- **`MPMediaItemArtwork`'s request handler runs on MediaPlayer's own queue.**
  Building that closure in a main-actor context traps the isolation check when
  the lock screen asks for artwork. Build it in a detached task.
- **`MainActor.assumeIsolated` traps** in an `AVPlayer` periodic time observer
  even with `queue: .main`. Hop to the actor instead of asserting isolation.
- `@Observable` rewrites stored properties into computed ones, so
  `nonisolated(unsafe)` silently has no effect unless the property is also
  `@ObservationIgnored`.
- SwiftUI observation registers only properties **read while the body runs**. A
  short-circuited read (`scrubbing ?? player.currentTime`) drops the dependency
  and the view stops updating. Read observable state unconditionally.
- **SwiftUI's `Slider` doesn't always report the end of a drag**, and never
  says a finger is still down. The scrubber is a `UISlider` (`ScrubSlider`)
  for its control events: playback moves when the thumb is let go, not
  before. Guessing the lift from a thumb that had sat still seeked under
  a resting finger, and again every second the track played on past it.
  **A thumb can't be taken out from under a finger**, so every track
  change swaps in a new slider (`letGo`, an `.id`): a touch belongs to
  the old view and a finger still down holds nothing until it lifts.
  **A seek another overtook has not landed** (`seekWaiters`): the player
  calls it finished at once, and the scrubber let its thumb go on that
  and showed the old position until the later seek came in.
  **Only a finger lifting is a seek.** `UISlider` goes on sending
  `.valueChanged` for half a second after the lift, with no touch behind
  it, and dropped at the far end of the rail it reports the end of
  whatever `maximumValue` it is given next. Read as a seek, as any
  untouched change once was for VoiceOver's sake, that ended the next
  track and the one after: five tracks to one drop in the simulator, ten
  on a phone. VoiceOver's swipe comes through `Rail`'s
  `accessibilityIncrement`/`Decrement` instead.
  **`CTUNES_DEV_SCRUB` is not a touch**: it calls the coordinator's
  handlers and none of the slider's own tracking runs, so it showed none
  of this. A real one takes a UI test, `press(forDuration:thenDragTo:)`
  on `app.sliders.firstMatch` from a UI-testing bundle that attaches to
  the running app by bundle id.

## Testing

`MockURLProtocol` registers handlers **per session**, not in a global slot —
swift-testing runs tests in parallel and shared handler state makes tests answer
each other's requests, surfacing as spurious `-1011` errors.

`Tests/PlexKitTests/Fixtures/` holds real server responses with tokens redacted.
Prefer extending these over inventing payloads. `LiveServerTests` is disabled
unless `PLEX_LIVE` is set and reads credentials from `PLEX_DEV_TOKEN` /
`PLEX_DEV_CLIENT_ID`.

## Debug-only hooks

Compiled out of release builds; used to drive the app in a simulator, where
there is no way to tap. Pass via `SIMCTL_CHILD_<VAR>` to `simctl launch`.

| Variable | Effect |
|---|---|
| `CTUNES_DEV_TOKEN` | skips sign-in with a token from the environment |
| `CTUNES_DEV_ALBUM` | `ratingKey\|title\|artist\|artistKey`, pushes that album onto the stack |
| `CTUNES_DEV_ARTIST` | `ratingKey\|title`, pushes that artist's page onto the stack |
| `CTUNES_DEV_AUTOPLAY` | `1` starts playback once tracks load; `last` starts on the final track 3s from its end, so the queue finishes at once; `end` starts on the first track 3s from its end, so the next-track transition happens at once; `handover` starts it 25s from its end, far enough out that the next file is queued and the gapless handover shows in the log; `tail` starts on the last track but two, so Autoplay fills with two of the album's own still ahead; `skip` starts on the first track and skips 8s in, while the server is still serving it |
| `CTUNES_DEV_NOWPLAYING` | `1` opens the Now Playing sheet; `queue` also scrolls to Up Next once Autoplay has added to it |
| `CTUNES_DEV_SCRUB` | a fraction of the rail, with the sheet open: five seconds after the scrubber appears a finger takes the thumb there and holds it for good, through any track change; `0.97:8` lifts after 8s, which is the seek |
| `CTUNES_DEV_MUTE` | `1` plays at volume zero, so a simulator run doesn't come out of the Mac |
| `CTUNES_DEV_FAVORITES` | `1` pushes the Favorites page |
| `CTUNES_DEV_ENQUEUE` | `1` appends the album to the queue again, so Up Next has duplicates |
| `CTUNES_DEV_SEARCH` | `1` activates the search pill a few seconds after launch; any other text also seeds it as the query |
| `CTUNES_DEV_LISTENERS` | seeds "Laura" (listening) and "Kids" onto an empty roster; an artist ratingKey instead of `1` also vetoes it for Laura, as does `album:<ratingKey>` or `track:<ratingKey>`, comma-separated for several (seeded with no title, so the listener page reads "Unknown track"; filed under the first library opened); `Name=<artistKey>:<title>,…` instead adds that one listener, listening, with those titled artist vetoes, once per name (the App Store shots' "The Kids"); `-Name` removes one |
| `CTUNES_DEV_LISTENING` | comma-separated listener names: exactly those are listening, every other one off |
| `CTUNES_DEV_RESUME` | `1` plays the queue restored from the last session once the server answers, so every screen shows a track playing (the App Store shots) |
| `CTUNES_DEV_LISTENERS_SHEET` | `1` opens the Listeners sheet once albums load; `detail` opens the page of the first listener with a veto, else the first listener's |
| `CTUNES_DEV_SONIC` | `reset` resets the sound analysis 12s after launch, as the page's button does; `reset-elsewhere` only dates a reset in the key-value store, which is how another device's arrives. Logged under category `Sonic`. A simulator with no iCloud account keeps the store's values between launches, so deleting `Sonic.sqlite` and relaunching shows the records coming back |
| `CTUNES_DEV_SETTINGS` | `1` opens the Settings sheet once albums load; `storage` opens it on the Storage page, `sound` on the Sound Analysis page, `full` on the Full Version page |
| `CTUNES_DEV_ACCESS` | `fresh`, `trial`, `ending` (two minutes left), `expired` or `unlocked`: starts in that state of the trial with its notices not yet shown, so `fresh` puts the welcome sheet up and `expired` the "trial ended" one. The simulator has no App Store account, so without it the app is simply open. With `CTUNES_DEV_PIN` the download is turned away and the offer goes up, for an album already down as well, as a tap on its cover would; `CTUNES_DEV_MIX` and `CTUNES_DEV_LISTENERS_SHEET` are turned away the same way |
| `CTUNES_DEV_TRIAL_BANNER` | `hidden` starts with the home screen's trial banner closed, leaving its chip in the bar; needs `CTUNES_DEV_ACCESS`, which otherwise puts the banner up |
| `CTUNES_DEV_REVIEW` | `1` makes the rating request 15s after launch as if an album had just started, with the listening counted as done and no version as asked; the trial, the offer and what is on screen are still checked, logged under category `Review`. Needs `CTUNES_DEV_ACCESS=trial` or `unlocked`: the simulator's App Store never answers |
| `CTUNES_DEV_SCROLL` | a point offset, scrolls the browse root, album, artist or Favorites page there once it loads, to see the collapsed title over artwork and the toolbar icons; on the Sound Analysis page a section's name instead (`tempo`, `key`, `shape`), since a grouped list in a sheet doesn't follow a `ScrollPosition` |
| `CTUNES_DEV_OFFLINE` | `1` skips discovery and opens the saved library with the connection unreachable; "Try again" and the retry timer connect for real |
| `CTUNES_DEV_PIN` | `1` pins the `CTUNES_DEV_ALBUM` album once its tracks load; `artist` pins its artist; `track` pins its first track; `playlist` pins the `CTUNES_DEV_PLAYLIST` playlist once its items load |
| `CTUNES_DEV_PLAYLIST` | `ratingKey\|title` pushes that playlist's page; `list` switches the browse root to the Playlists subject |
| `CTUNES_DEV_PLAYLIST_EDIT` | `1` puts the `CTUNES_DEV_PLAYLIST` page in edit mode once its items load, where the clash ears show; with `CTUNES_DEV_PIN=playlist` the files come down and are analysed, logged under category `Sonic` |
| `CTUNES_DEV_MIX` | `edit` opens the first pinned mix's editor; `artist`, `album` or `playlist` pushes Quick Mix with that pool showing; `artist:2899,649` also preselects those ratingKeys as artists, and a bare `album:` starts with nothing selected instead of the saved picks. With `CTUNES_DEV_AUTOPLAY` set, the mix plays once the pool loads, as Shuffle unless `CTUNES_DEV_MIX_MODE=albums` |
| `CTUNES_DEV_MIX_REVIEW` | `1` opens the mix bar's picks sheet once `CTUNES_DEV_MIX` has preselected picks |
| `CTUNES_DEV_INTENT` | runs an intent on launch, before any screen loads, and logs the outcome under `os.Logger` category `Siri`: `favorites`, `rotation`, `resume`, `playlist:<name>` or `shuffle:<name>` run the App Shortcuts (the name matched as the entity query matches speech); `search:<query>` logs what `AudioSearchQuery` would hand Siri, `play:<query>` plays its best hit through `PlayAudioIntent`, `playshuffle:<query>` shuffled, `playnext:<query>` as Play Next, and a bare `play:` is "play music"; `mix:<title or id>` plays a shortcut through `PlayMixIntent`, the widgets' tap. Combine with `CTUNES_DEV_OFFLINE=1` for the saved-library path, or leave the token off for the signed-out error |
| `CTUNES_DEV_WIDGET_FEED` | `1` logs the widget feed each time the browse root writes it, under category `Widget` |
| `CTUNES_DEV_URL` | a `ctunes://` URL, opened a few seconds after launch the way a widget's link would; `simctl openurl` from the terminal stops at the "Open in…?" prompt |

**Every secret a script reads is in the 1Password vault "Apple Developer"**
(the dev token "ctunes dev token", the two App Store Connect keys), and
every read goes through `scripts/op-read.sh <item> <field>`, which uses the
vault's read-only **service account** so no make target waits on a
1Password prompt. Its token is in the login keychain (service
`apple-developer-op-service-account`, account `op`); without it the helper
falls back to the signed-in `op` session. Vault and items are referenced by
ID, so renames don't break the scripts; moving an item to another vault
gives it a new ID. **Store a token with `-w "$(pbpaste)"`, never a bare
`-w`**: the interactive prompt truncates at 128 characters and a service
account token is ~800. `make token` writes, which the service account
can't, so it uses your own session. `scripts/plex-token.sh` is the dev
token's fields over the helper. `.plex-dev.json` is a retired path kept in
`.gitignore` as a backstop.

`scripts/plex-probe/` measures the server with that token: `server-info.py` is
read-only (version, endpoints, transcoder prefs); `download-queue.py <command>`
reproduces the `/downloadQueue` findings in `notes/transcoded-downloads.md`,
adding items and deleting them again. Both use an iOS-shaped identity, since
the server has no client profile for the CLI's.

`make feedback` (`scripts/testflight-feedback.py`, `FEEDBACK_ARGS='--days 7'`)
reads the App Store Connect API with the team key in 1Password
("Apple App Store Connect (Developer)": the `.p8` attached, the key id as
`username`, the issuer id as `Issuer`), signing the JWT with `openssl` so
the key never lands on disk. Apple drops an older crash's log while still
listing the submission, and screenshot URLs expire after a few days, so the
script keeps what it fetched under `build/feedback/<submission id>/`.

`make testflight` (`scripts/testflight.sh`) archives and uploads signed in
with an **Admin** team key ("Apple App Store Connect (Admin)"),
never the Apple Account in Xcode's settings, whose session expires and
fails the export with "App Store Connect access for … is required". There
is no distribution certificate on the Mac, so the export cloud-signs,
which only an Admin key may do (the Developer key fails with "Cloud signing
permission error"). `xcodebuild` takes the key only as a file, so the
script writes it to a private temp directory and removes it on exit.
