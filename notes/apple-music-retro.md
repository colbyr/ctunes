# Apple Music spike: retro

COL-117, 2026-11-21 to 2026-12-05. Written 2026-12-16. **Nothing from it is on
main.** The code, the running note (`notes/apple-music.md`, 790 lines) and
the research (`reports/Apple Music Plex playback alternatives.md`, with its
sources under `research_notes/`) are on branch `worktree-apple-music-spike`.
This is what is worth keeping from it whether or not it ever ships.

## The question and the answer

The goal was mixing: Apple Music songs in the same queue, mixes and playlists
as Plex tracks. **It works everywhere but the car's display**, and every part
that works rests on behaviour measured on one phone rather than documented.
In the car, a Now Playing screen that binds to the wrong player shows a song
as paused, and its play button can restart a song over a Plex track. The
iOS 27 `MediaSession` path, the one public lever that looked like it could
fix that, did not (2026-12-05 drive).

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
  is active (`selectionReason=is playing`). The car's template binds to one
  and stays on it for the life of its host. That is the iOS 27 regression
  FB24840951 (forums thread 847151), still unanswered on 27.2.1.
- **On iOS an app's play state is inferred from its own audio.**
  `MPNowPlayingInfoCenter.playbackState` is macOS-only, as its header says.
  A declared `MediaSession` snapshot of `.playing(rate: 1)` arrives at
  mediaremoted as a rate and nothing more. Neither a loop of silence under a
  mixable session nor the session flags change it. Only our own non-mixable
  audio playing counts, and that cuts MusicKit off.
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
  later. The flags (`applicationPrimary`, `systemPrimary`) stayed true all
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
  retried). Asked too early, it was refused without an error.
- `MergedLibrary` over `CachedLibrary` plus a `SecondaryLibrary` slotted in
  as the screens' `LibrarySource` with no screen changes. The one-library
  design (`notes/unified-library.md`) paid off here.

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

## How to work on this next time

- **Read the SDK headers and the forums first** for any cross-process audio
  question. The answers were in `AudioSessionTypes.h`,
  `MPNowPlayingInfoCenter.h` and `MPMusicPlayerController.h` the whole time.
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

In the report's order, cheapest decisive test first:

1. **MusicKit's client alone during a song** ("We write lock screen info"
   off), plus `CPNowPlayingTemplate.shared.allowsMiniPlayer = false`. Mixed on
   11-25, and the forum report predicts it won't hold, but it costs nothing.
2. **The stray-play guard** (built 12-05, not yet on a phone) for the car
   bound to MusicKit's player.
3. **Native multi-song runs**: hand MusicKit a whole Apple Music album or
   run as one real queue, crossing engines only at its edges.
4. **Fallbacks that give up the mixed queue**: source-exclusive queues, or
   close gaps outside the queue (Open in Music, a wishlist, links to buy).
   The last of these removes all four failures by removing the second engine.

Whatever ships needs a regression check on every iOS release: the padded
next, the background reclaim, and which client the car reads. And file a
Feedback citing FB24840951.

**Parts that could come to main without Apple Music playback:** autoplay's
seed-turns picker (`AutoplayPicker`, tested; `notes/autoplay.md` on main is
still the plan-only version), `MusicMatch`'s name folding, the
`SecondaryLibrary` seam, and the mix builder's suggestions strip with ghost
tiles, if the suggestions can come from somewhere else.
