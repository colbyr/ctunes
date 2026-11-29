# Apple Music: a spike playing Apple Music songs inside the Plex queue

COL-117. Status: **prototype, on branch `worktree-apple-music-spike`, not on main.**
Findings from one evening of device testing (iPhone Duo, iOS 27, 2026-11-21).

## Context

The goal is mixing, not either/or: Apple Music songs sitting in the same queue,
mixes and playlists as Plex tracks. The question the spike answers first is
whether playback can be shared at all, since everything else (library reads,
matching, ids) is ordinary work once it can.

**Apple Music audio never reaches `AVPlayer`.** It is DRM'd; MusicKit hands out
no URL and no file. It plays only through `ApplicationMusicPlayer` (or
`SystemMusicPlayer`, which is the Music app's own queue). So a mixed queue is
one queue with two engines: `AudioPlayer` keeps the queue, cursor, shuffle and
repeat, and hands an Apple Music entry to `ApplicationMusicPlayer` as a queue of
one, watches it end, and advances by hand, the same way it already advances
`AVPlayer` by hand rather than with `AVQueuePlayer`. None of the cache, pins,
transcoder or `-1005`/stall recovery applies to those entries.

## What the spike does

- `App/ctunes/AppleMusicEngine.swift`: the MusicKit side. An entry is a
  `PlexTrack` with `ratingKey` `am:<catalog id>`, decoded from a hand-built
  payload (so the queue, Up Next and shuffle need no change); the `Song` is kept
  by that key. `load` sets the queue to the one song, `prepareToPlay`, `play`.
  A 250ms poll of `state.playbackStatus`, `playbackTime` and
  `queue.currentEntry` drives the clock and the end.
- `AudioPlayer`: `loadCurrentItem` routes `am:` entries to `loadAppleMusic`,
  which pauses and empties `AVPlayer` first so its stall, silent-pause and
  end-of-item watchers stand down. Transport (`resume`, `pause`, `seek`,
  repeat-one, `finish`) branches on `appleMusic.isActive`; timeline reports
  skip `am:` entries; the time-control observer ignores `AVPlayer` while
  MusicKit plays.
- Settings → Spikes → Apple Music (Debug only, `AppleMusicSpikeView`):
  authorization, `canPlayCatalogContent`, catalog search with Play Now / Play
  Next / Add to Queue, a raw MusicKit play that bypasses the queue, a prewarm,
  and two toggles (we write lock screen info; release our audio session first).
- Every handoff, status transition, remote command and now-playing snapshot is
  logged at `notice` under category `AppleMusic`. `info` lines are not kept on
  the device: they are gone by the time the log is collected.

## The prototype (2026-11-23)

The playback above, behind a real switch and real screens. Settings → Apple
Music → "Fill Gaps from Apple Music", off by default, per device.

**The rule: the library is home and Apple Music only fills gaps.**

- **Where it shows.** Search gets an "Apple Music · Not in your library" group
  under the library's results (3 albums, 5 songs at most). An artist's page
  gets a "More on Apple Music" shelf under their own albums, in the page's
  layout, singles left out. Nowhere else: no browse subject, no mixes.
- **What is hidden.** Anything the library has, matched by folded names
  (`MusicMatch` in PlexKit: case, accents, "The", "&", and edition brackets
  and suffixes such as "(Deluxe Edition)" or "- 2011 Remaster"). It errs
  toward showing a duplicate, never toward hiding something not owned.
- **The mark.** Only Apple Music is marked, with one glyph (`AppleMusicMark`)
  leading the line under the title: search rows, shelf tiles, Up Next, the
  mini player. An Apple Music album's page says it once in its header
  (" Music · 1969 · 10 songs") and its rows are bare.
- **Now Playing.** The heart's slot holds the mark for an Apple Music song
  (a menu: "Playing from Apple Music", Open in Music). No third line under
  the names: the block reserves a fixed height so the transport never moves
  between tracks, and the heart can't apply anyway.
- **What it can do.** Play, Shuffle, Play Next, Add to Queue, Go to Album, Go
  to Artist (only an artist the library has), Open in Music. No heart, no
  Add to Playlist, no Download, no Listeners, no Create Mix, no recent mix:
  each is kept by the server or keyed to its tracks.
- **Shapes.** A song is a `PlexTrack` keyed `am:<id>`, an album a `PlexAlbum`
  keyed `am-album:<id>` (`AppleMusicSource.swift`), so the queue, its
  snapshot, search's recents and the album route carry them unchanged, and
  **the album page is `TracksView` itself**. The artist key is the library's
  own when it has the artist, so the artist link, the spread shuffle and an
  artist veto treat the song as theirs. `thumb` is an absolute URL that
  `artworkURL` hands back at the size asked.
- **The service** is `AppleMusic.shared` (`AppleMusic.swift`): access, the
  subscription, the three catalog reads, and the `Song` behind a key, asked
  by id when no screen loaded it, which is what lets a restored queue play
  its Apple Music entries. Upcoming entries are looked up ahead.
- A song's album id is read out of its share link; one with no link has no
  Go to Album and plays alone.
- Screen capture: Now Playing says "Apple Music is silent while the screen
  is being recorded or mirrored" off `isSceneCaptured`. Whether DeviceHub's
  pairing sets that flag is untested.
- `CTUNES_DEV_APPLE_MUSIC=sample` answers from made-up records so the
  screens draw in a simulator; `queue` also puts two after the playing
  track. Nothing plays there.

Untested on a device: every real catalog request (search, the shelf's artist
lookup and paging, an album's tracks, a song by id), the authorization
prompt, and Open in Music's built links.

## Findings

### Works

- **Handoff in both directions.** Plex → Apple Music is ~0.8s from the handoff
  to the clock running (0.6–0.9s of it is `prepareToPlay` + `play`; 0.17s when
  the song was already prepared). Apple Music → Plex sounds immediate. A small
  audible pause, no overlap.
- **End of an Apple Music song is detectable**, with care: MusicKit resets
  `playbackTime` to 0 and only then reports `.paused` (≈0.2s later). Judging
  the end on the furthest time seen while running (≥ duration − 3s) works;
  judging it on the clock at the pause never does.
- **Our now-playing info survives.** With us writing it, the lock screen kept
  our title, rate and artwork through MusicKit's playback; MusicKit didn't
  overwrite it (8 keys, ours, 1s and 4s after it started).
- **The lock screen reaches us until MusicKit plays.** A "next" pressed during
  a Plex track arrives at our handler, which hands off to MusicKit fine.

### Problems

**1. Our audio session and MusicKit's fight.** MusicKit plays out of process,
in `RemotePlayerService`, under a session of its own (`MediaPlayback`,
non-mixable). Ours is the same, so whichever activates last interrupts the
other. Our `resume()` activating the session before handing play to MusicKit
interrupted it (fixed: the MusicKit branch now comes first). Releasing our
session (`setActive(false, .notifyOthersOnDeactivation)`) before MusicKit
starts was the first answer; it is what made 3a, and holding the session
mixable replaces it (the release toggle only applies with that one off). Our
`didBecomeInactiveNotification` fires on every handoff to MusicKit and must be
ignored while MusicKit plays, or the player marks itself paused.

**2. Screen capture mutes Apple Music, silently.** Every "playing, no audio"
run was `RemotePlayerService` logging
`screenRecordingChanged(isRecording:true)` → `muted player:true`, "Enforcing
policy due to screen recording". The cause was DeviceHub paired with the phone,
which counts as capture. Status and clock carry on as if playing; nothing in
MusicKit's API says it is muted. The Music app behaves the same, so this is
policy, not a bug, but in the product a silent song looks broken: check
`UIScreen`/scene capture state and say why. (Deleting and reinstalling the
Music app seemed to fix it once; it was coincidence.)

**3. While MusicKit plays, the lock screen talks to MusicKit, not to us.**
Once `RemotePlayerService` starts, mediaremoted routes remote commands to it
(`Sending command … NextTrack … to com.apple.MediaPlayer.RemotePlayerService`),
and our `MPRemoteCommandCenter` handlers never see them. Apple documents this
for the application player: the framework handles the commands itself. With a
queue of one, MusicKit's "next" reset the song to 0 and paused.

Worked around by padding MusicKit's queue (2026-11-21, toggle "Pad MusicKit's
queue", on by default): the song is loaded three times and played from the
middle copy, so a remote next or previous moves `queue.currentEntry`, which the
poll reads within 30–100ms of mediaremoted sending the command.

- A move onto the copy after the song before its last 3s is a next; within the
  last 3s it is the song ending (173.1s of 173.3s both times), which replaces
  the "clock reset, then paused" end detection. A move onto the copy before it
  is a previous pressed early; later in the song MusicKit restarts it itself
  and only the clock going back is logged. Previous is untested on the device.
- `Queue(entries, startingAt:)` is not honoured for three entries of one song:
  the first was current. The engine steps on with `skipToNextEntry()`, and
  **the queue's current entry lags that call returning** (~20ms): read at
  once it still named the first entry, and the poll took our own step for a
  remote next and skipped the song.
- Repeat-one reloads the entry, since MusicKit has moved onto the padding.
- **`skipToNextEntry()` can return without moving.** Asked right after the
  queue replaced one still playing (an Apple Music entry straight after
  another), it left the song on the first copy with nothing before it, and
  every remote previous restarted the song. From a Plex track it took within
  20ms every time. The engine pauses the old queue and waits for it before
  the swap, then checks the position and asks again (five times, 400ms
  apart). Why MusicKit drops it is unknown.
- Nothing is read from MusicKit until the load has settled (`settled`): the
  entry is briefly nil while the queue is swapped, which read as the song
  ending and skipped it, and the status and clock are the last queue's.
- **The end is taken 0.15s early** (`preemptEnd`, a timer set in the last
  1.5s): left to roll into the padding, the opening of the copy was heard
  before the pause landed. A song longer than its catalog duration loses the
  difference; a shorter one still ends through the entry moving.
- The engine also looks on `queue.objectWillChange` and
  `state.objectWillChange` (a hop later, and again after 40ms, since the
  publisher fires before the value lands), so the padding copy is paused as
  the move lands rather than up to a poll (250ms) later. Not yet measured.
- MusicKit's own shuffle would reorder the padding and its repeat would loop
  it, so both are set off at every load, and one leaving off is read as one
  press: passed to `toggleShuffle` / `cycleRepeat` and put back. Untested, and
  the car's buttons will then show MusicKit's state (off), not ours. CarPlay
  is untested altogether.

**3a. In the background, AVPlayer can't take the audio back from MusicKit.**
Found once the padding made a locked-phone handoff possible; a song playing
out into a Plex track with the phone locked hits it too. audiomxd refuses our
session: `CMSUtility_IsAllowedToStopOthers: Client ctunes can't stop others
because it is in the background and not the NowPlaying app`, then `Operation
denied. Cannot interrupt others` (-12985). The now-playing app is
`RemotePlayerService`, a different pid. The Plex item loads and never plays,
nothing throws, and every later press goes to a stopped MusicKit.

- Waiting for MusicKit to stop doesn't help: refused 200ms after its status
  left `.playing`. Its session stays active on a deactivate timer.
- What works (toggle "Hold our session mixable", on by default): rather than
  releasing our session when MusicKit starts, keep it active with
  `.mixWithOthers`. A mixable session interrupts nobody, so AVPlayer starts
  under it at the handoff. **Then, and only once AVPlayer is playing**, set
  the category back to exclusive: asked 16ms after the player had started,
  the same request interrupted MusicKit and made us the now-playing app
  again; asked 35ms after the handoff with the stream still loading, it was
  refused, without throwing, and the track never played.
  `reclaimExclusiveSession` waits for `timeControlStatus == .playing` plus
  300ms, checks the player is still playing 700ms later, and falls back to
  mixable and retries otherwise.
- That iOS allows the takeover from a client already playing is inferred from
  those runs, not documented. Untested: a slow stream (the lock screen stays
  MusicKit's until the player starts), a handoff while paused.

**4. MusicKit's status walk at load.** It goes stopped → paused → playing while
it prepares; read naively that is "paused by someone else, resumed by someone
else", which flickered the play button. Fixed: transitions are ignored until
the first `.playing` after a load.

**5. Catalog search 401.** The first searches after enabling the MusicKit App
Service failed with `developerTokenInvalid`, then a parse error on the error
body ("invalid JSON"). Fine minutes later. Propagation, presumably.

**6. The car shows an Apple Music song as paused** (2026-11-22, in a car).
Audio, transitions and every control worked. But the system keeps two players
for the app, ours (`com.colbyr.ctunes … default`) and the one MusicKit runs
for us (`RemotePlayerService/com.colbyr.ctunes`), and **CarPlay's Now Playing
reads ours**: its commands came to our handlers through an Apple Music song
(both seeks did), unlike the lock screen's. Ours has no stated playback state,
so mediaremoted infers one from our own audio (`setting inferred playback
state from <Playing> to <Paused>` at every handoff to MusicKit). The car drew
the play glyph and a still scrubber at rate 1; a seek moved it to the new
position and it sat there.

- `MPNowPlayingInfoCenter.playbackState = .playing` changes nothing on iOS:
  no line from mediaremoted, the inferred state stood.
- A loop of silence in our process under the mixable session doesn't count as
  playing either. Only our own non-mixable session playing does, and that is
  what cuts MusicKit off. Both were removed.
- The "We write lock screen info" toggle off (our info cleared for the song,
  so only MusicKit's player has any) was tried on 2026-11-25: mixed, better
  on some runs and worse on others. That fits the iOS 27 report below, where
  the template "stays on whichever client it was on when the change
  happened", so it is not something to build on.
- **This is a reported iOS 27 regression**, FB24840951
  (developer.apple.com/forums/thread/847151, September 2026): the same build
  on iOS 26.6.1 had the car follow `RemotePlayerService/<app>` during the
  song and the app's own player after. Still reported on 27.2.1, no reply
  from Apple. The poster ships the once-a-second republish, which moves the
  clock and leaves the glyph wrong.
- The same gap is the play/pause flicker on the lock screen at a handoff: ours
  goes paused 0.1 to 1s before MusicKit's goes playing.
- Also fixed: a status MusicKit already held when the load settled was never
  reported as running, which would leave our rate at 0 for the song. Not seen
  on the drive.

## One Now Playing session for both engines (2026-11-25)

The research behind this is `reports/Apple Music Plex playback alternatives.md`
(untracked). In short: no app was found doing a mixed queue cleanly without a
partner deal, two engines is the only public route, and three of the problems
above are documented rules. What is new is the layer on top.

**iOS 27 has a NowPlaying framework** (`MediaSession`, Swift only) where the
app declares its play state (`playing(rate:)`, `paused`, `buffering`,
`interrupted`, `stopped`), the position with a timestamp, the content and the
commands, with no tie to `AVPlayer`, and can ask to be the app's primary
session and the system's (`requestToBecomeSystemPrimary()`, which only takes
effect with the app in front). `MPNowPlayingInfoCenter.playbackState` is
macOS-only by its own header, which is why setting it did nothing in problem
6. And `AVAudioSessionErrorCodeCannotInterruptOthers` is documented as allowed
"only when the app is the NowPlaying app", which is problem 3a word for word.
So the bet: one session of ours over both engines keeps the car on a player
that says it is playing, keeps presses coming to us, and may make the
background takeover legal.

**The spike** is `NowPlayingPublisher.swift`, behind Settings → Apple Music →
Playback Spike → "Publish through MediaSession". Read once at launch, since
Apple calls mixing the framework with `MPNowPlayingInfoCenter` and
`MPRemoteCommandCenter` undefined: quit and reopen after changing it. With it
on, `AudioPlayer` writes to the publisher at exactly the points it wrote the
lock screen info, and nothing touches the two MediaPlayer centers.

- The session's id is `player`, and mediaremoted shows it as a player of that
  name under the app (`com.colbyr.ctunes ❯ player`, where the old path is
  `❯ default`).
- State: running is `.playing`, wanted and not yet running is `.buffering`
  (a load, a stall, MusicKit preparing), otherwise `.paused`. A snapshot the
  system would already extrapolate to is not sent again.
- The nine commands are the remote command center's, handler for handler.
  Each one that arrives logs `session command <name>`.
- `claim` asks for the app's primary session when it isn't, and the system's
  when "Ask for system primary" is on: at the start of a queue, on resume,
  when MusicKit reports running, when AVPlayer runs again after MusicKit, and
  when a scene activates while playing. Each logs `session claim (<why>)` with
  the app's state and both flags after; every change of the flags logs
  `session flags`.
- "We write lock screen info" does nothing under it.
- **In a TestFlight build the spike page is hidden until unlocked**: open
  `ctunes://spikes` (Safari's address bar will do; `ctunes://spikes/off`
  hides it again), or hold "How it works" on the Apple Music settings page
  for two seconds. A release build only reads the session switch once
  unlocked. The unlock has to go before any of this reaches the App Store.

**Seen in the simulator** (a Plex queue; Apple Music can't play there):

- The session comes up, becomes the app's primary, and publishes title,
  artwork and rate. Nothing trapped.
- **`requestToBecomeSystemPrimary()` throws `internalFailure` there**, with the
  app in front and audio playing, and the app never becomes the system's
  Now Playing client, where the old path does within two seconds of play. A
  developer reported the same throw in the iOS 27 simulator, so this may be
  the simulator alone. It is the first thing to look at on the phone.
- The simulator never infers a play state from audio on either path (both
  sit at `Paused` at rate 1), so it says nothing about the car's glyph.

**First look on the phone** (the TestFlight build, 2026-11-25): promising,
by eye. Not yet in the car and no log collected, so none of the five below
is answered.

**To test on the phone**, in the order that decides most. Logs: category
`AppleMusic`; and `process == "mediaremoted"` lines naming `ctunes` with
`playback state`, `ActiveNowPlayingClient`, `inferredNowPlayingClient` or
`Sending command`.

1. A Plex album alone. The spike page should read App primary yes; is System
   primary yes, and does the lock screen show the track and take presses? If
   the session never reaches the lock screen on a real phone, stop here.
2. Play Next an Apple Music song, phone unlocked. During it: whose entry is on
   the lock screen and in the car, and does it read playing with the scrubber
   moving? In the log, does our player still go `inferred playback state …
   to <Paused>` at the handoff, and does anything set it back? And which
   path does `handlePlaybackQueueRequest from CarPlayTemplateUIHost` return
   for: ours (`player`), or RemotePlayerService's? The forum report has it
   on `default` throughout a song, the old path's player.
3. Presses during the song, from the lock screen and the car: `session
   command` lines mean they came to us; `Sending command … to
   …RemotePlayerService` means the padded queue is still what catches them.
4. The same handoff with the phone locked before it. Do the flags hold, and
   does `session claim (MusicKit running)` do anything from the background?
   With a car connected the app's state may read active with the phone
   locked; the claim logs it.
5. Apple Music back to Plex with the phone locked, with "Hold our session
   mixable" on and then off. Off is the test of 3a: if the Plex track plays
   and audiomxd doesn't log `can't stop others`, holding primacy carries the
   exemption.

Not tried: `RemoteMediaSession`, the same framework's session for playback the
app doesn't render (it needs an extension, and Apple documents it for other
devices); `CPNowPlayingTemplate.shared.allowsMiniPlayer = false`, which the
forum thread names and didn't test; `AVPlayer.setDisconnectedFromSystemAudio`
in place of emptying the player during a song.

## Setup it needed

- MusicKit enabled under App Services for `com.colbyr.ctunes` in the developer
  portal. It is not an entitlement, so `-allowProvisioningUpdates` doesn't set
  it.
- `NSAppleMusicUsageDescription` in `App/Info.plist`, `MusicAuthorization.request()`,
  and an Apple Music subscription for catalog playback
  (`MusicSubscription.current.canPlayCatalogContent`).
- A new phone needs `-allowProvisioningDeviceRegistration` beside
  `-allowProvisioningUpdates` for `xcodebuild` to register it (added to
  `make device` on the branch).
- Reading the phone's log: `sudo /usr/bin/log collect --device-udid <udid>
  --last 15m --output x.logarchive`, then `log show x.logarchive`. Plain
  `log show` on the Mac reads the Mac's log; zsh's builtin `log` shadows the
  binary in some shells. Useful predicates: our category `AppleMusic`;
  `process == "audiomxd"` with `INTERRUPTING` / `setIsPlayerMuted` / `is
  starting playback` for who holds the audio; `process == "mediaremoted"` with
  `Sending command` for where a lock screen press went;
  `process == "RemotePlayerService"` for MusicKit's own reasons.

## Verdict so far

Two engines in one queue is possible: playback, handoff and end detection all
work, and with the padded queue and the mixable session the lock screen's next
works through an Apple Music song, in both directions, with the phone locked.
Both rest on behaviour measured here rather than documented (a remote next
moving the queue, iOS letting a playing client take the audio back), so each
needs watching across iOS releases.

In the car everything works but the display (problem 6). Lock screen previous
works. Not yet tested: our now-playing writes off (the car's display rides on
it), Siri or a call during an Apple Music song, AirPods and headset buttons.

## Still to test in the car

All during an Apple Music song unless said otherwise. Collect a log after
(`--start` around the drive works hours later). DeviceHub's CarPlay screen
will do for anything about the display, since a muted song still reports
playing.

With "We write lock screen info" **off** (the open question from problem 6):

- **Does Now Playing show the song playing, the scrubber moving?** If it
  still reads paused, the fallback is the elapsed time written once a second.
- Whose title, artist, album and artwork show, in the car and on the lock
  screen, and whether they blink or show the last Plex track's at a handoff
  in either direction.
- Where next and previous go. With our info up they came to our handlers;
  with it cleared they may go to MusicKit, and the padded queue has never
  caught a press from the car. Into and out of a Plex track, and between two
  Apple Music songs.
- Scrubbing from the car: whether the seek lands, and the end is still taken
  cleanly after one near the end.
- Play/pause from the screen and from the car's own button or steering
  wheel: one press each way, and the glyph agreeing with the audio.
- Shuffle and repeat: whether a press arrives (`mirrored` in the log) and
  what the buttons show, since MusicKit's own state is always off.

With the toggle either way:

- Starting playback from the car with the phone locked and the app not
  running, on an Apple Music entry and on a Plex one. A queue restored from
  the last launch can't play its Apple Music entries (the songs are only in
  memory); what the queue does next is untested.
- A song playing out into a Plex track, and a Plex track into a song, with
  the phone locked the whole time (3a held on the desk, never in the car).
- A weak signal at the handoff back to Plex: the player has to be playing
  before the session is taken back, and until then presses go to a stopped
  MusicKit.
- The car's voice assistant, Siri or a call taking the audio during a song,
  and whether the song resumes after.
- Unplugging or the car switching off during a song: music must not carry on
  from the phone's speaker.
- The play/pause flicker at each handoff, and whether the car shows it.

## The library (2026-11-29, in progress)

The listener's own Apple Music library, merged into the Plex one. Decided
with Colby: merged and marked in the same grids, Plex wins a duplicate,
mixes, vetoes, On Rotation and the sorts, and playlists all work on Apple
Music items, built on this branch behind the existing setting. Hearts,
downloads and Plex playlists stay Plex-only; mirroring Apple's favorites
was looked at and skipped (MusicKit has no favorite property, only the web
API's ratings).

**Measured on the phone** (`AppleMusicLibraryProbe`, Settings → Apple Music
→ Debug → Library Probe; 139 albums, 92 artists, 1,625 songs, 20 playlists):

- **The lists are free.** Albums in 180ms, songs in 9ms, artists and
  playlists under 2ms, an album's tracks in 7ms, one batch each. Nothing is
  saved; a read is kept for 30s.
- **Ids.** A song's id is the cloud library's (`i.…`), a playlist's too
  (`p.…`); an album's and an artist's are numeric and look like the
  device's own. The play parameters carry a `catalogId` for 137 of 139
  albums and 1,616 of 1,625 songs. So a library item is keyed by its
  catalog id when it has one (the existing `am:` and `am-album:` keys), by
  its library id otherwise, an artist by folded name (`am-artist:big star`)
  and a playlist by `am-playlist:p.…`. Whether the same album has the same
  numeric id on a second device is not yet compared.
- **Artwork is `musicKit://artwork/library/<id>/300x300?aat=…`** and
  `URLSession.shared` loads it (HTTP 200, a 206 KB PNG at 300px).
  `ImageLoader` sends that scheme to the shared session, since its own
  session's configuration may not carry MusicKit's protocol.
  `AppleMusicID.artwork` rewrites the size. Untested: whether the URL means
  anything on another device (a mix pick's thumb syncs) or in the widget's
  process.
- **Plays.** `playCount` on 367 songs and `lastPlayedDate` on 364; an album
  carries neither, so an album's are summed from its songs by album title.
  Whether a play through our engine moves them is not yet checked.
- **No `isrc` and no `upc`** on any library item: matching is by name.
- **46 of 139 albums are in Plex too** (`MusicMatch`), and 65 of 92 artists
  are Apple Music only.
- Nothing was downloaded in Music, so the downloaded filter is unmeasured.
  "Favorite Songs" comes back as a playlist with no entries.

**The shape.** `MergedLibrary` (PlexKit) is the screens' `LibrarySource`:
`CachedLibrary` plus a `SecondaryLibrary`, which the app implements as
`AppleMusicLibrary` over `AppleMusic.shared` (`AppleMusicLibrary.swift`).
`AppModel.library` is always the merged one; with the setting off the
second collection is empty and it adds nothing. `AppModel.cached` stays the
server's alone, and pins read that.

- An Apple Music album Plex has is left out; an artist Plex has keeps the
  Plex key and takes the Apple Music albums onto their page; an artist
  only Apple Music has is listed from the albums that survive.
- `tracks(inAlbum:)` on an `am-album:` key is the library's songs when the
  library has the album (only the songs added), else the catalog's page, so
  a catalog album from search works as a mix pick or a veto too.
- Playlists come in as `smart`, which is what every screen already treats
  as read-only, and say "Apple Music playlist".
- Writes on an `am` key throw `MergedLibrary.ReadOnly`; adding to a Plex
  playlist drops the Apple Music tracks.
- The item menus are the standard ones: `AlbumMenu`, `ArtistMenu`,
  `PlaylistMenu` and `TrackMenu` leave out Add to Playlist and Download for
  an Apple Music item and keep Create Mix and Listeners.
  `AppleMusicAlbumMenu` is gone.
- `CTUNES_DEV_APPLE_MUSIC=sample` now also makes up a library: two artists
  the server can't have, one album by its first artist, one playlist.

**Not done yet:** vetoes filed under an Apple Music `LibraryID` (they are
filed under the open Plex library for now), the source filter chip, On
Rotation's play log, offline availability from Music's downloads, Siri's
entities, the hidden-card check for a pin of Apple Music picks, and the
settings page's copy, which still describes gap filling only. Untested on
a device: everything in this section but the probe.
