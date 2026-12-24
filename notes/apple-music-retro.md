# Apple Music spike: retro

COL-117, 2026-11-21 to 2026-12-05, and the car's display again on 12-23.
Written 2026-12-16, updated 2026-12-24. **Nothing from it is on main.** The
code, the running note (`notes/apple-music.md`, 1,058 lines) and the research
(`reports/Apple Music Plex playback alternatives.md`, with its sources under
`research_notes/`, the display's under `research_notes/CarPlay handoff/`) are
on branch `worktree-apple-music-spike`. This is what is worth keeping from it
whether or not it ever ships.

## The question and the answer

The goal was mixing: Apple Music songs in the same queue, mixes and playlists
as Plex tracks. **It works everywhere but the car's display**, and every part
that works rests on behaviour measured on one phone rather than documented.
In the car, a Now Playing screen that binds to the wrong player shows a song
as paused, and its play button can restart a song over a Plex track. The
iOS 27 `MediaSession` path, the one public lever that looked like it could
fix that, did not (2026-12-05 drive).

**Since then (12-23): the display can be made to follow, with public API.**
Two sessions of ours and a change of which one is the app's primary tells the
car to pick its player again. On a phone at the desk every handoff ended on
the right player reading playing, with a flash of the wrong glyph at each
change. It rests on one more behaviour nobody documents. See "The car's
display" below.

The research found **no shipping app doing this cleanly**. The apps that feel
seamless (Marvis, Soor, Albums, Longplay) are MusicKit alone. The apps that
merge a catalogue into a personal library (Roon, Plexamp with TIDAL until
2024, the DJ apps) do it under a partner agreement that lets the audio into
their own engine, and no independent app can get one. Developers running two
engines have reported our exact failures on the forums since 2019, and Apple
hasn't fixed them.

## Platform facts (these hold beyond this feature)

- **Apple Music audio never reaches the app's process.** It is DRM'd, and
  MusicKit hands out no URL, file, buffer or tap. It plays only through
  `ApplicationMusicPlayer`, out of process in `RemotePlayerService`, under a
  non-mixable `MediaPlayback` session of its own. Any app mixing it with its
  own audio is running two engines, whatever it looks like.
- **The app ends up with two Now Playing clients**: ours
  (`com.colbyr.ctunes ❯ default`, or `❯ player` on the session path) and
  `RemotePlayerService/com.colbyr.ctunes`. The lock screen follows whichever
  is active (`selectionReason=is playing`). The car's template asks for the
  app's bundle id with no player named and keeps the answer until it is told
  to look again, which the system's active client moving between our two
  does not do (below). That is the iOS 27 regression FB24840951 (forums
  thread 847151), with no reply from Apple as of 2026-12-23. The template
  does the same on 27.3.1.
- **On iOS an app's play state is inferred from its own audio.**
  `MPNowPlayingInfoCenter.playbackState` is macOS-only, as its header says:
  a phone drops it without the private entitlement
  `com.apple.mediaremote.set-playback-state` ("Ignoring setPlaybackState
  because application does not contain entitlement"), which
  RemotePlayerService has. **The simulator's daemon has no such check, so a
  desk test of a declared state passes where a phone fails.**
  A declared `MediaSession` snapshot of `.playing(rate: 1)` arrives at
  mediaremoted as a rate and nothing more. Neither a loop of silence under a
  mixable session nor the session flags change it. Only our own non-mixable
  audio playing counts, and that cuts MusicKit off.
- **The inferred state is kept per player, and worked out only for the app's
  active player**, when the audio daemon reports a play, a pause or a change
  of app, when a player registers, or when a player's properties change. A
  change of active player re-runs nothing, so the player turned to keeps what
  was last worked out for it, paused for one that wasn't active when the
  audio started, until one of those happens. A player registering is the one
  an app can cause, and it does re-run it for whichever is active then (seen
  on a phone, 12-23).
- **Which process is "now playing" is audiomxd's call, and it is instant.**
  `Now Playing App changed from …RemotePlayerService to com.colbyr.ctunes`
  is logged in the millisecond our playing session stops being mixable
  (`reason NewInterruptionStyle`), and the reverse in the millisecond it
  becomes mixable (`resetNowPlayingApp`). mediaremoted's active player
  follows 9 to 17ms later. A mixable session is never it, and nothing sent
  to mediaremoted moves it: only the audio session does.
- **While MusicKit plays, remote commands go to it**, not to our
  `MPRemoteCommandCenter` handlers (documented for the application player).
  The car was the exception: bound to our player, its presses reached us.
- **The background takeover is a documented rule.**
  `AVAudioSessionErrorCodeCannotInterruptOthers`: a non-mixable session may
  go active in the background "only when the app is the NowPlaying app". In
  the log it reads `Client ctunes can't stop others because it is in the
  background and not the NowPlaying app`. Nothing throws, and the item
  loads and never plays.
- **`requestToBecomeSystemPrimary()` throws `internalFailure`**, on the phone
  as well as in the simulator, and the flag turns true by itself 100ms
  later. The daemon's line is `Rejecting set ASE to local: client is not the
  now-playing client`: it was asked before the election had moved.
  The flags (`applicationPrimary`, `systemPrimary`) stayed true all
  drive while the active client went back and forth, so they say nothing
  about what the lock screen or the car shows.
- **Screen capture mutes Apple Music silently.** Its status and clock carry
  on as if it were playing. A DeviceHub pairing counts as capture. Every
  "playing, no audio" run on the desk was this. The Music app behaves the
  same.
- **MusicKit quirks, measured:** at load the status walks stopped → paused
  → playing; at the end of a song the clock resets to 0 about 0.2s before
  `.paused`; `Queue(entries, startingAt:)` is ignored for copies of one
  song; `queue.currentEntry` lags `skipToNextEntry()` by ~20ms, and the call
  can return without moving; `objectWillChange` fires before the value
  lands. The first catalog requests after enabling the App Service 401
  with `developerTokenInvalid` for a few minutes.
- **MusicKit can't download, remove from the library, or unfavorite.**
  `MusicLibrary.add` exists, removal doesn't, and an unheart has to go
  through `DELETE /v1/me/ratings/songs/{id}` on the belief that a star is a
  rating of 1. A song has no favorite property: the read is Music's
  "Favorite Songs" playlist, found by its English name.
- **The user's library reads are cheap**: 139 albums in 180ms, 1,625 songs
  in 9ms. There's no ISRC or UPC on a library item, so matching is by name.
  `catalogId` is in the play parameters for ~99%. Library artwork is a
  `musicKit://` URL that `URLSession.shared` loads.
- **`Artist.similarArtists` never overlapped across seeds** in four sets, so
  ranking candidates by overlap does nothing. Taking turns between seeds does
  (`AutoplayPicker`).

## What worked, and how

- **One queue, two engines, advanced by hand**, the same way `AudioPlayer`
  already drives `AVPlayer`. An Apple Music entry is a `PlexTrack` keyed
  `am:<id>` (an album `am-album:`, an artist `am-artist:<folded name>`), so
  the queue, Up Next, shuffle, the snapshot, recents and `TracksView` carried
  them unchanged. **Fitting the new source into the existing shapes was the
  cheapest decision of the spike.**
- Handoff costs ~0.8s from Plex to Apple Music (0.17s if prepared) and sounds
  immediate the other way.
- **End detection on the furthest time seen** (≥ duration − 3s), never on
  the clock at the pause.
- **The padded queue**: the song loaded three times and played from the
  middle copy, so a remote next or previous moves `currentEntry`, which the
  poll sees in 30–100ms. The end is taken 0.15s early so the padding copy's
  opening isn't heard.
- **The mixable hold**: keep our session active with `.mixWithOthers` while
  MusicKit plays, start `AVPlayer` under it at the handoff, and go exclusive
  again only once it is actually playing (+300ms, checked 700ms later,
  retried). Asked too early, it was refused without an error. **The 300ms
  was all lag on the car's screen** (12-23), and audiomxd set our player's
  `IsPlayingOutput` to NO 54 to 179ms after each switch, where a pause was
  heard in the Plex track. The documented refusal is for the background, so
  in front the session is now asked to be exclusive before the item loads,
  with a check 0.8s later that falls back to the hold (built, not yet on a
  phone).
- `MergedLibrary` over `CachedLibrary` plus a `SecondaryLibrary` slotted in
  as the screens' `LibrarySource` with no screen changes. The one-library
  design (`notes/unified-library.md`) paid off here.

## The car's display (12-23)

One day, no car. The mechanism came from reading the iOS 27.1 simulator's
binaries with `otool` (`mediaremoted`, `CarPlayUI`, `CarPlaySupport`,
`MediaPlaybackCore`, `MediaRemote`, `MediaPlayer`, `NowPlaying`) and checking
each claim against the 12-05 drive's log. Then two runs with the phone on USB
and Device Hub's CarPlay screen (iOS 27.3.1, 24C101), read from the phone's
log afterwards.

**Why it sticks.** `CarPlayTemplateUIHost` asks MediaRemote for the app's
bundle id with no player named. Both of our clients match the bundle, so the
daemon answers with whichever holds the system's active player, and the host
keeps that answer until its invalidation handler is called
(`Calling PlayerPathInvalidationHandler`). That happens when:

- a client for the bundle registers or goes away,
- **the active player changes inside a client for the bundle**,
- the host's own connection to the daemon starts or resumes.

It does not happen when the system's active client moves between our two
clients, which is every handoff. The drive has seven calls, each 1 to 10ms
after one of those causes, and nine switches between our player and
MusicKit's with no call. So the template was never bound for good, as this
note said before: nothing told it to look.

**The bounce.** The middle cause is the one an app can produce. A second
`MediaSession` over the same state (a mirror), and at each handoff the app's
primary session is changed (`requestToBecomeApplicationPrimary()`): the
app's active player changes, the host is told 2 to 4ms later and resolves
to whichever client is the system's active one by then. **It has to follow
the election, not lead it**: asked while the other client is still the
active one, the host lands on the wrong player again and nothing tells it
to look afterwards.

**On the phone it works.** In the first run (onto the mirror and back to the
real session, so the host is told twice) every handoff ended with the host
on the right player reading playing, 0.6 to 2s after it, and at the screen
it was passable where every earlier version was not. The host can catch the
mirror between the two changes, which reads paused, and then waits 0.3 to
0.8s before it resolves a second time.

**What the second run measured** (one change onto whichever of the two is
not active, then a spare third session registered so the state is worked
out again; 19 changes of track):

- The spare does its job, but **the host reads 1 to 9ms after it is told**
  and the spare landed 2 to 17ms after the change: out of a song it read
  paused first in 8 turns of 14 and drew the play glyph for 8 to 27ms.
- Out of a song, the song stayed on screen, paused, for 0.61 to 0.79s with
  the Plex track audible within 0.06s. All of it was our own waiting: 300ms
  before the session went exclusive, 150ms before the bounce.
- Into a song the screen read playing 0.33 to 0.44s after the handoff, and
  MusicKit was playing at 0.16 to 0.28s. The bounce waited for MusicKit to
  report running; the election had moved when our session went mixable,
  0.03 to 0.08s in.
- **Between two Apple Music songs the pause is real**: each song is loaded
  as its own queue, so MusicKit stops for 0.2s (0.6s on the car's own next).
  The host was on the right player already and the bounces only made it
  read again, once holding the paused glyph 0.45s past the song's start.

**Built on that, not yet on a phone** (`79679a7`): spares sent right behind
the ask; the session exclusive before the Plex item loads when the app is in
front; the car told as our session is yielded, before the song starts; no
bounce from one Apple Music song to the next. The earlier style is still
there behind a picker on the spike page.

**Closed, so nobody tries them again.**

- Declaring a play state: needs the private entitlement on a phone (above).
- Moving the election: it follows audiomxd, and nothing sent to mediaremoted
  moves it.
- `RemoteMediaSession`: a separate origin, shown as another device. The
  template asks the local one.
- MusicKit's side: one player per app, made on the first connection. Stop, a
  new queue and `prepareToPlay` touch no player.
- The template's own switches: popping and pushing it again,
  `nowPlayingMode`, `allowsMiniPlayer`, `updateNowPlayingButtons` and a new
  scene connection don't make it resolve again.

**What it still rests on.** That a change of the app's primary session makes
the template look again is read from a binary and seen on one phone, not
documented. The Feedback and a code-level support request asking whether it
can be relied on are drafted in `research_notes/CarPlay handoff/apple-drafts.md`
and not sent. None of this has been on a real car's screen. A Now Playing
page drawn by us (`CarPlayController.drawsNowPlaying`, a `CPListTemplate`
with a details header) is built as the fallback and has never been on a car
either.

## What it cost

Most of the effort went on **timing workarounds for rules that turned out to
be documented** (the session fight, the remote commands, the background
refusal). Through MediaPlayer there was nothing else to move. The research
done on 11-25 would have named all three on day one and pointed straight at
the real question, which client the system treats as Now Playing.

The product layer was built over playback that wasn't settled: the merged
library, favorites, downloads that follow Music, Add to Library, mix
suggestions and autoplay. Almost all of it is "untested against a real
account" in the note. In my read, that was the wrong order for a spike
whose open question was whether the car could work at all, though the
library probe's measurements are solid and reusable.

**Testing needs a car, and the car is slow.** Each question about the display
took a drive and a log afterwards, and DeviceHub's CarPlay screen mutes the
very audio it shows (screen capture). Two drives answered more than two
weeks of desk runs.

**That turned out to be half true.** What the car draws can be read at the
desk: the phone on USB, Device Hub's CarPlay screen, and the host's own log
lines for every glyph and title it shows (below). Each of the 12-23 runs
took minutes. And the mechanism was found on the Mac with no phone at all,
by reading the binaries, after two drives had only described the symptom.
Device Hub's screen is still a capture, which muted the song in the earlier
desk runs; a muted song reports playing, so the display reads true either
way, and how a handoff sounds needs a run without it.

## How to work on this next time

- **Read the SDK headers and the forums first** for any cross-process audio
  question. The answers were in `AudioSessionTypes.h`,
  `MPNowPlayingInfoCenter.h` and `MPMusicPlayerController.h` the whole time.
- **When the headers run out, read the binaries.** The simulator runtime
  has `mediaremoted` and the frameworks as files `otool` reads, and their
  strings are the log lines, so a line in a device log can be traced to what
  causes it. Then check every claim against a device log, because the
  simulator differs where it matters: its daemon never infers playing and
  has no entitlement check on a declared state, and it has no car and no
  MusicKit playback.
- **The car's host logs what it draws.** `CarPlayTemplateUIHost`: `Showing
  play button` (it reads paused), `Showing pause button` (playing), `Loading
  artwork … for snapshot: <title>`, `Calling PlayerPathInvalidationHandler`
  (told to look again) and `Response: playbackState<…> returned <Paused>
  for <player path>` (what it read, and from which player). With
  mediaremoted's `activePlayerPath changed from … to …` and audiomxd's `Now
  Playing App changed from … to …`, a handoff can be timed to the
  millisecond without looking at the screen.
- **Phone logs:** `sudo /usr/bin/log collect --device-udid <udid> --last 15m
  --output /abs/path/x.logarchive` (root, an existing folder, an absolute
  path; two hours of driving is ~550 MB; `--start` works hours later). In zsh,
  `log` is a builtin: use `/usr/bin/log`. Log at `notice`, since `info` is gone
  from the device by the time it is collected. Useful processes:
  `mediaremoted` (`Sending command`, `ActiveNowPlayingClient`, `inferred
  playback state`, `handlePlaybackQueueRequest`), `audiomxd`
  (`INTERRUPTING`, `setIsPlayerMuted`, `can't stop others`),
  `RemotePlayerService`.
- **MusicKit needs a real account**, so probes run on the Mac build
  ("Designed for iPad"), wrapped as `X.app/Wrapper/ctunes.app` and launched
  with `open --env`. The simulator gets `CTUNES_DEV_APPLE_MUSIC=sample`
  for screens only.
- **Setup:** MusicKit under App Services for the App ID (not an entitlement,
  so `-allowProvisioningUpdates` won't set it), `NSAppleMusicUsageDescription`,
  and `-allowProvisioningDeviceRegistration` for a new phone.
- **A hidden spike page in a TestFlight build** (`ctunes://spikes`) let
  toggles be flipped in the car without a new build. Worth repeating, and
  the unlock has to go before anything reaches the App Store.

## If it is picked up again

As of 12-24, cheapest decisive step first:

1. **Run the third round on the phone** (`79679a7`, installed with `make
   run` from the spike worktree). What to read in the log is at the end of
   the bounce section of the running note.
2. **A drive.** Nothing since 12-05 has been on a real car's screen, and
   Device Hub's is the only one the bounce has been seen on.
3. **Native multi-song runs**: hand MusicKit a run of Apple Music songs as
   one real queue, crossing engines only at its edges. It is the only thing
   that removes the pause between two songs, in the audio and on the car,
   and it is a rewrite of how the engine loads a song: the next song in the
   tail padding's place, a new tail inserted as it advances, our cursor
   following MusicKit's, and every change to what plays next put into its
   queue.
4. **Send Apple the Feedback and the support request** (drafted). The answer
   decides whether the bounce can ship.
5. **Merge main into the branch.** Tried 12-23 and backed out: eight files
   conflict, `AudioPlayer` took 842 lines on main since the fork (the
   gapless handover, `watchProgress`, `playFromFile`) that know nothing of a
   second engine, and both branches have an `Autoplay` under the same names.
6. **The stray-play guard** (built 12-05, never exercised on a phone) for a
   car left on MusicKit's player, which the bounce should make rare.
7. **Fallbacks**: the Now Playing page we draw, which keeps the mixed queue
   and gives up Apple's screen; or give up the mixed queue (source-exclusive
   queues, or close gaps outside it: Open in Music, a wishlist, links to
   buy). The last of these removes every failure by removing the second
   engine.

Still open and cheap: MusicKit's client alone during a song ("We write lock
screen info" off). Its companion, `CPNowPlayingTemplate.shared.allowsMiniPlayer
= false`, was read on 12-23 and doesn't make the template resolve again.

Whatever ships needs a regression check on every iOS release: the padded
next, the background reclaim, which client the car reads, and whether a
change of the app's primary session still makes the template look again.

**Parts that could come to main without Apple Music playback:** autoplay's
seed-turns picker (`AutoplayPicker`, tested; `notes/autoplay.md` on main is
still the plan-only version), `MusicMatch`'s name folding, the
`SecondaryLibrary` seam, and the mix builder's suggestions strip with ghost
tiles, if the suggestions can come from somewhere else.
