# iPhone Duo

Apple's foldable, announced 2026-10-05, shipping 2026-10-23 with iOS
27.1. Two displays: the outer one is 466×678pt (compact width), the
inner one 669×951pt (regular both ways) and rotates to 951×669. Built
with the 27.1 SDK the app runs edge to edge, and the status bar, the
camera and every toolbar item move into a vertical strip down one
edge: on the outer display always, on the inner one in landscape.
Apple's prep page is developer.apple.com/iphone-duo/prepare; `xcrun
agent skills export` writes the `app-resizability` skill the page
refers to, which is the authoritative list of what to stop doing
(`UIScreen.main`, orientation, idiom, symmetric safe areas). The app
had none of those, so this note is about the layout.

## What was built

- **Now Playing is the left page of a wide window.** `LibraryView`
  takes the column when the window is 960pt or wider, as before, or
  when it is wider than tall and at least 800 usable. A Duo open in
  landscape is 951pt less the vertical strip's inset, about 850 to a
  `GeometryProxy`, which the old 960 line missed; an 11" iPad's 834
  portrait is taller than wide and keeps the cover. The column leads:
  held open like a book the fold runs down the middle, so the player is
  the left page and the library the right. **Its edge is the crease**:
  iOS 27.1 reports the fold as a `division` reserved region, placed
  even while flat with `includeInactive`, and the column ends on its
  midpoint. Half the usable width stopped 50pt short, since the vertical
  strip's inset is all on the trailing side. Without a fold the column
  is half the window, capped at 560, which moved it from the trailing
  edge on the iPad and the Mac too (the browser is still the bigger
  side past 1120).
- **Grid tiles follow the pane's width**, not the size class
  (`BrowseTile.columns(forWidth:)`): the browser beside the column is
  about 375pt and still regular, where the 180pt floor gave one tile
  across. Under 560 it is a fixed three across: a floor of 100 put four
  on the flat Duo (about 460pt beside the column) and three bent, and
  the grid reflowed as the device folded.
- **The column is the phone's Now Playing, half the screen wide.** The
  same `List` as the sheet: names over the art, the title, the
  transport, then Up Next, all scrolling together, with no title row
  (a "Now Playing" heading over the art read as redundant; the artist
  line is padded to sit level with the stack's inline title instead,
  38pt under a vertical bar, 12 otherwise). A pinned split header (the art beside the names, the
  transport over the queue) beside the browser read as a different
  screen from the one the phone shows. The art is sized from a
  measurement of the column (`columnArtEdge`: the width less 56 of
  margins, no taller than 40% of the column, centred), since a List row
  whose height follows its width recurses on the Mac during a live
  resize; full-width art of 419pt in a 669pt column also pushed the
  transport off screen, and half the height still crowded it, so it is
  268 there. The laptop fold no longer divides the column.
- **The sheet and the cover follow a lagging size class.** Now Playing
  opened as the sheet on the outer display, then the device opened to
  landscape: the size class flipped to regular, the body was evaluated
  with the flag still set, and the cover binding (live on a regular
  width) presented a cover in the same pass as the host's
  `onChange(of: sizeClass)` dropped the flag. The log showed the flag
  false and the column chosen while the cover measured itself on
  screen: a presentation SwiftUI took as dismissed, so the × (setting
  an already-false flag) and nothing else could close it. The bindings
  now read `presentingIn`, a state the size-class change sets after
  dropping the flag, so the pass that sees the new size class sees no
  flag either. The cover also measures itself against
  `NowPlayingPresentation.wantsColumn` and drops the flag when the
  window is column-wide, since a full-screen presentation takes the
  host's view out of the window and the host can't.
- **The cover keeps the two-pane header**: an `ArrangementView` (iOS
  27.1, `.split`), the art pane as the primary, the scrubber and
  transport over the queue as the secondary. Flat, the split is stacked
  in the portrait cover and side by side in a cover wider than tall;
  half folded like a laptop the fold is the division, so the art sits
  on the top half and the controls by the hands. The art pane asks for
  45% of a stacked split (`splitArrangementLayoutRatio`). **In a
  stacked split the art pane is wider than tall**, so the names and
  title sit beside the art rather than under it (`namesBesideArt`, off
  `splitArrangementAxis` in the environment through `SplitAxisProbe`),
  and the art's edge is measured in a `GeometryReader`: the pane's
  height, or the width left after 180pt for the text. A side-by-side
  split, and iOS 27.0's `VStack`, keep the names over the art.
- **The column has no `NavigationStack`.** Beside the browser's
  stack on a Duo a second stack reserved a trailing inset the width of
  the vertical bar (about 85pt), so the column's content ran 335pt wide
  in a 475pt column. `toolbarVerticalBehavior(.disabled)` on that stack
  turned the bar off for the whole window instead. The cover keeps
  its stack for the close button.
- **Search joins the vertical strip.** `VerticalBarProbe` reads
  `toolbarVerticalEdge` (27.1) into `LibraryNavigator.hasVerticalBar`;
  with it set, every browse screen adds `SearchBarItem`, a Search
  toolbar item that lands in the strip under the screen's own icons,
  and `BottomBar` drops its search pill until a search is open, when the
  pill comes back as the field. The mini player pill stays at the
  bottom; it is a custom view, and the strip takes only bar items.
- **The play cards join the strip too.** The album, artist, playlist,
  Favorites and Quick Mix pages already hand their Play and Shuffle
  (Mix Albums and Shuffle) cards to the toolbar as icons once the cards
  scroll away; under a vertical bar (`iconsInBar`) the icons are there
  from the start and the page shows no cards, so the strip reads back,
  ···, Play, Shuffle, Search down one edge.
- **The mini player sits level with Search.** The strip's bottom item
  is a 47pt glass circle whose foot is 25pt from the window's edge, 12pt
  inside the strip's 82pt inset; the pill was 52pt, 26pt up, with 20pt
  of trailing padding, so its top sat 6pt higher and 30pt of air lay
  between the two. Under a vertical bar the pill is 48pt (`short`),
  25pt up, with no trailing padding: 12pt of air, tops and feet within
  a point. Measured off a 3x screenshot of the closed outer display.

## COL-113 refinements (2026-11-21)

- **Flat landscape is off centre, the book pose on the crease.** The
  vertical fold is listed by `reservedRegions(kind: .division)` only
  while bent; with `includeInactive` it is listed flat too. Flat the
  column is 46% of the usable width (Mail's 42% of the whole screen), bent it ends on the fold's midpoint.
  The hairline is now an 18pt gradient from `Color.columnEdge`.
- **The laptop pose pads headers to the crease.** `readsCrease()` on
  a page's scroll view turns the active horizontal fold into an offset
  from the top of the scroll content (`maxY` less the top safe area,
  so it holds whichever way the proxy sits under the bars), and
  `fillsToCrease(above:below:)` gives the header that minimum height,
  centred. Album, artist, playlist and Favorites; Home tried it and
  read jumpy under the band of mixes, so it was taken off.
- **The upright inner display gets four tiles across**: 136pt floor
  from 560 to 720.
- **The portrait cover puts the transport in the art pane**, so the
  track and its controls take 45% and Up Next the rest.
- **The strip ignores spacers.** `ToolbarSpacer(.flexible)` and
  `.fixed`, in either the top or bottom bar placement, and a clear
  item of fixed height, all left the items where they were: the top
  group under the clock, the bottom group at the foot. A custom view
  (`AVRoutePickerView`) is not stacked at all but gets a horizontal bar
  of its own over the sheet. So Search is drawn by hand
  (`StripSearch`), 47pt wide and 25pt from the edge like the strip's
  glass; the closed Duo's top group (back, then ···, Play, Shuffle)
  ends 386pt down, which is why a pushed page puts Search at 61%.
- **Folded Now Playing**: AirPlay, heart, repeat and shuffle in the
  strip, AirPlay and the heart as buttons of their own (a fixed
  `ToolbarSpacer` splits the glass, though it never moves anything),
  the names over the art again, and the art grown until Up Next and
  half a row are what's left (`fitStripArt`, from the list's visible
  height and the header's; about 230pt on the 678pt outer display).
- **Search sits at 46% on every page**, and a detail page's ···, Play
  and Shuffle are drawn by hand under it (`stripActions`) rather than
  left to the strip, which would put them above it.
- Checked closed in the simulator: Home, an album playing, the Now
  Playing sheet, search open, Quick Mix with a pick. **Not seen**: any
  inner-display pose. `simctl io screenConfig power` does not move the
  hinge (and toggling it crashed SpringBoard); fold in DeviceHub.

## Strip, revised (2026-11-22)

- **Search is the bottom pill again**, beside the mini player, on every
  page; mid-strip at 46% was tried and dropped after living with it. The
  pill is back to 52pt, 26pt up, as everywhere else (`short` is gone).
- **The root's Settings is a toolbar item again**, at the head of the
  strip by the clock. Drawn by hand at 46%, then 40%, it never sat
  high enough; the hand-drawn strip items are gone. AirPlay stacks
  under it as a separate button, and right under back on Mix and
  the detail pages (`StripAirPlayItem`, ahead of ···, Play and Shuffle); in Now Playing's
  strip the heart now leads, AirPlay after it.
- **A detail page's ···, Play and Shuffle are toolbar items again**,
  which the strip stacks at its head right under back (`stripActions`
  is gone).
- **Settings closes with a back chevron**, leading, not Done: in the
  strip it heads the column the way back does on a pushed page.
- **Detail pages centre their title on their side.** Open landscape,
  flat or bent, the strip leaves the top bar only the title, which the
  bar held at the leading edge; a `.principal` item centres it with the
  subtitle (`LibraryNavigator.centersTitles`, `centeredStripTitle`).
  Closed, the system's place stays.
- **The band of mixes stops at the grid's edge** beside the strip,
  rounded at its trailing end, the cards cut off under an inset shadow
  (`Color.columnEdge` turned inward) rather than a bare clip.
- **The grid is a fixed three across under 560pt**, so the flat and
  the bent Duo agree (`BrowseTile.columns`).

- **A hand-drawn rail for the upright, flat and laptop poses was tried
  and dropped** (2026-11-22). The system gives no vertical bar there and
  nothing asks for one (`toolbarVerticalEdge` and UIKit's
  `verticalBarEdge` are read-only; `AxisBehavior.verticalPreferred`
  only chooses between bars that are both present), so the page's
  actions were drawn down the trailing edge to match the strip's glass,
  back and the title left in the top bar. It worked (the page insetting
  itself, since `safeAreaPadding` on the stack never reached the pages,
  and a 128pt tile floor to keep four across) but didn't feel right
  beside the system's own strip; those poses keep the top bar.

## The strip on the left (2026-11-23)

Split with the app on the left, the strip runs down the window's left
edge, where there is no hardware inset, and three things assumed it was
always trailing:

- **The bottom bar ran under it.** The window's safe area carries the
  strip only on the side with the camera; the pages inside the stack
  get it either way. Every page reports its side insets
  (`reportsPageInsets`, into `LibraryNavigator.pageInsets`) and the bar
  pads each side by what the pages have beyond its own.
- **The band of mixes mirrors** on `verticalBarEdge`: rounded and
  shaded at the grid's left edge, running off the right.
- **The root's large title sat flush on the strip**, as it does on the
  Now Playing column, 17pt left of the content. Drawn by hand as a
  `.largeTitle` item there, padded to the content's margin.

Not yet seen on the device. Also unchecked: whether the Duo open in
landscape the other way round puts the strip on the left, beside the
Now Playing column at the crease.

## Measured

- With `.split.axes(.vertical)` a cover wider than tall showed the
  primary alone: the queue was gone. Default axes fix it.
- A primary with `splitArrangementFixedLayoutSize(vertical:)` whose
  ideal height exceeds the pane takes the whole pane. The ratio is the
  reliable lever.
- Without a ratio the split is about 55/45; the old header (art plus
  transport) in the top pane squeezed the art to nothing.
- An `HStack` of a flexible square and a text column gave the square
  140pt of a 419pt strip whatever the `layoutPriority` and `minWidth`;
  measuring the edge is the reliable way.
- The strip's inset is about 95pt in landscape on the inner display.
- Text-only items (Done, Sign out) stay horizontal, as Apple says;
  symbol items (back, ···, Play, Shuffle, Settings, Search) stack.
- The fold region's `midX` in the host's space is 475.5 of 951 in
  landscape, with the hinge reported `fullyOpen 180°`; the simulator's
  screenshot draws no crease, so check the divider against the centre.
- `onHingeChange` streams the angle while the simulator folds; the
  status reads `closed` from about 80° down. A debug build logs it under
  `Layout` (`VerticalBarProbe`), which is how a fold is noticed from the
  terminal.

## The hang on a resize (2026-12-17, open)

iOS killed 1.2.1 on the phone (COL-127, `0x8BADF00D`, "scene-update
watchdog transgression"): the main thread spent ten seconds, a full core,
laying out inside an animated window resize
(`-[UIWindow _sceneBoundsDidChange]` → `layoutBelowIfNeeded` → SwiftUI).
One sample, no app frame in it, so **which view is unknown**. Unfolding,
closing and rotating 1.2.1 by hand in the Duo simulator, from the Home
Screen and on screen, never hung; the same path took a fraction of a
second there. The art with no edge until the column is measured
(`columnArtEdge`) was the first suspect and nothing bore it out.

So the resizes are logged at `notice`, which the phone keeps, under
category `Layout` (`layoutLog`): the scene's phase, each size and fold
held or applied, the column's size and the root's width. After the next
one, take a sysdiagnose the same day and read the lines before the kill:
one repeating is the loop, none at all puts it below these measurements.
The crash log itself comes off the phone with `devicectl device copy from
--domain-type systemCrashLogs`, TestFlight having dropped it.

## Verify

Checked in the Xcode 27.1 Duo simulator: closed, the browse root, the
album page scrolled, the Now Playing sheet and Settings; open in
landscape, flat and in the book pose, the column on the crease beside
the album page, the artist page and Quick Mix with their cards
in the strip, and the browse root at three tiles across. The iPad Pro
13 on iOS 27.0 showed the leading column over the fallback stack. Not
yet seen: the inner display in portrait (the cover's stacked split),
the laptop pose, the pill beside the strip's search item after the
48pt change (the pose is the user's; the numbers are measured), and
the column during a live resize on the Mac. The open-to-landscape move
with the sheet up was replayed by hand after the fix: the sheet went,
the column came.

## Next

- The portrait cover and both folded poses, above.
- App Store screenshots for the Duo (required from April 2027): outer
  1398×2034, inner 2007×2853.
- iPhone orientations are portrait-only in the project; the inner
  display rotates the app anyway, so landscape on a plain iPhone is a
  separate decision.
