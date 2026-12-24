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

**In the car** (2026-12-05, 1.3.0 from TestFlight, on the session path; the
phone's log read after, `build/car-2026-12-05.logarchive`, not in the repo).
**The bet failed on its first question: a declared `.playing` does not stand
while our process is silent.** What was seen: Plex → Apple Music still read
paused (the song's title, album and art, the play glyph and 0:00 of 4:51,
sixteen seconds in), a press of play on the car's screen put it right, and
later a Plex track picked on the car's screen during a song left Now Playing
on the song for good.

- **mediaremoted still infers our player's state from our own audio.** The
  session's `.playing(rate: 1)` arrives as `playbackRate changed to 1.000000`
  and nothing more. The state is only ever `setting inferred playback state`:
  `<Paused>` from the instant AVPlayer stops at a handoff (17:58:46.086) until
  it is audible again (18:01:06.319). MusicKit's player gets explicit `setting
  playback state` lines; ours never does. Problem 6 stands on this path as on
  MediaPlayer's.
- **The flags say nothing useful.** `applicationPrimary=true
  systemPrimary=true` from the first claim to the end of the drive and every
  later claim `asked=[]`, while the system's `ActiveNowPlayingClient` went to
  MusicKit's player for every song (`selectionReason=is playing`) and back to
  ours ~0.4s after AVPlayer started. The lock screen follows the active
  client, so the phone's own controls went to MusicKit during a song
  (`MediaRemoteUI` → `RemotePlayerService/com.colbyr.ctunes`), where the
  padded queue caught them. `requestToBecomeSystemPrimary()` threw
  `internalFailure` at the first claim, as in the simulator, and
  `systemPrimary` turned true 100ms later by itself.
- **The car's Now Playing binds to one of the app's two players and stays on
  it** for the life of its template host (`CarPlayTemplateUIHost`): the one
  active when it binds. This is the forum report's "whichever client it was
  on".
  - *Bound to ours* (17:57 to 18:02; a Plex track was playing when it bound).
    Every content request (`handlePlaybackQueueRequest … for com.colbyr.ctunes
    ❯ player`: ids 669, `am:660592599`, 602) and every press (seek, play,
    pause, each a `session command`) came to ours, through four songs and
    back. Title and art right, the song paused at 0:00.
  - **The press of play that put it right changed nothing.** mediaremoted
    logged the command to our player, its return 3ms later, and no change to
    either player. The template seems to take its own Play as playing: its
    next press was sent as Pause. Nothing of ours did it, so there is nothing
    of ours to repeat.
  - *Bound to MusicKit's* (19:07). The car reconnected, a new template host,
    with the app in the background (`appState=2`) and a song as the current
    entry, which the connect resumed. Its one content request went to
    `RemotePlayerService/com.colbyr.ctunes`. A Plex track picked on its screen
    at 19:07:30 played (exclusive again on attempt 1), ours became the active
    client, the lock screen moved, and the car asked ours for nothing. Three
    more picks, the same.
  - **Then the car's play button restarted the song over the Plex track.**
    Its Play at 19:07:40 went to MusicKit's player (`sendRemoteControlCommand
    … for RemotePlayerService/com.colbyr.ctunes`), MusicKit played, and ours
    was interrupted (rate 0 at 19:07:41.06) until the next pick. Our `stop()`
    had reached MusicKit's player as a Pause and nothing more (19:07:30.969):
    the song stayed loaded at 168s, `queue = []` having replaced only our copy
    of the queue. And we were no longer watching, so nothing of ours logged
    it. Three presses in two seconds (Play, Pause, Play): the template flips
    its own button on each press without waiting for the player.
  - The order inside one press: MusicKit's session was activated on the
    command and interrupted ours at once (19:07:40.253), our audio faded for
    0.7s, and MusicKit's player reported playing 0.8s after the press
    (19:07:41.054), 13ms after our interruption notification. Pausing
    MusicKit doesn't hand the session back: no end of interruption followed
    its Pause at 19:07:41.088.
  - The binding moved once, when its player went away: our process was
    replaced at 17:58:23 (pid 511 → 915) and the template took the new
    process's player. MusicKit's player was never removed in two hours, 42
    minutes of them idle (one `RemotePlayerService` pid throughout).
- A new queue over a song (`play`, which goes exclusive before the handoff)
  worked from the car with the car's scene active (`background=false`): not
  3a's refusal. Truly in the background (Siri, a widget, no car) is untested.

**What this leaves.** The car's display is the two-players problem
(FB24840951) on either path. Nothing in the iOS 27.2 SDK addresses it:
`MediaSession` can't say it renders nothing itself, MusicKit has no
now-playing controls, `CPNowPlayingTemplate` none to pick a player. Not tried,
neither likely:

- `RemoteMediaSession` (a declared state, behind an extension): MusicKit's
  player would still exist and still be the active one.
- Dropping our session for the length of a song, so the template rebinds to
  MusicKit's player. The song would read right; the way back is then the
  19:07 failure unless a new player of ours appearing moves the template.

**The guard (built 2026-12-05, not yet on a phone).** After a handoff back
the engine keeps its two change watchers on MusicKit, with no poll
(`watchIdle`, `idleLook`). MusicKit reading playing once it has been seen
quiet is a press sent to its player: it is paused again at once and
`strayPlay` goes to the player (`strayPlayPressed`). Switch: "Guard against
MusicKit playing over Plex" on the spike page (`amSpike.strayGuard`, on).

- **The press is taken as play/pause, not play.** MusicKit's player reads
  paused on that screen whatever ours is doing, so play is all it sends; taken
  as play, a car on MusicKit's player could never pause a Plex track. "Were we
  playing" is `isPlaying` or the interruption's pending resume, since the
  interruption lands first.
- Playing again goes through a mixable session and `reclaimExclusiveSession`,
  as a handoff does: MusicKit's session still holds the audio, paused, and
  from the background an exclusive one can't take it back.
- `stop()` no longer empties the queue: our copy then follows MusicKit's, so
  the idle lines can show where a next or previous sent to MusicKit's player
  moves it. What those presses do there is unknown and unhandled: if one
  makes MusicKit play it reads as a play press.
- For 1.5s after the handoff MusicKit playing is taken as ours (its
  wind-down, or the `play` of a song that was starting when the queue was
  skipped on) and only paused. A press inside that window is lost.
- Expected cost: MusicKit is audible from when it starts until the pause
  lands, so a blip of the song, after the 0.7s fade of ours.
- Every change MusicKit makes while idle is a line starting `idle`, every
  firing one starting `guard`.
- To try without a car: an Apple Music song, skip on to a Plex track, then
  "Press play on MusicKit's player" on the spike page, which calls MusicKit's
  `play` as the car's button did. Once should pause the Plex track, again
  should play it. That is the app in front; the background case, which is
  what the mixable path is for, needs the car.
- In the simulator MusicKit never plays, so `CTUNES_DEV_STRAY_PLAY=1` makes
  the finding up 6s and 12s after a handoff back. Run with
  `CTUNES_DEV_APPLE_MUSIC=queue`: the first paused the Plex track, the second
  played it and the session went exclusive again on attempt 1. The simulator
  has no interruption, so that half is unproven, and so is the idle watch
  seeing a real press. For the second there is the drive's own evidence that
  our copy of MusicKit's state follows a play we didn't ask for: `resumed by
  someone else` at 18:48:13 and at 19:07:14, the latter after 12 minutes
  paused.

A settle experiment (publish, claim and MusicKit's `play` again, a second
apart after a handoff) was built before the log was read and removed after:
the log answers what it asked. Fixed by reading: at the handoff back the Plex
track was published as playing from 0 until AVPlayer's first status
(`playerIsRunning` was still MusicKit's).

**To test on the phone**, in the order that decides most. The 12-05 drive
answers 1 (yes), 2 (ours still goes inferred `<Paused>` and nothing sets it
back; the car's requests return for `player`) and 3 (the car's presses to
whichever player it bound to, the lock screen's to MusicKit). 4 and 5 are
open. Logs: category `AppleMusic`; and `process == "mediaremoted"` lines
naming `ctunes` with `playback state`, `ActiveNowPlayingClient`,
`sendRemoteControlCommand` or `handlePlaybackQueueRequest`.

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

Not tried: `AVPlayer.setDisconnectedFromSystemAudio` in place of emptying the
player during a song. `RemoteMediaSession` and
`CPNowPlayingTemplate.shared.allowsMiniPlayer = false` were read on 2026-12-23
and neither can help (next section).

## Why the car's template sticks, and the bounce (2026-12-23)

Worked out on the Mac with no phone: the iOS 27.1 simulator's `mediaremoted`,
`CarPlayUI`, `CarPlaySupport`, `MediaPlaybackCore`, `MediaRemote`, `MediaPlayer`
and `NowPlaying` read with `otool`, then checked against the 12-05 drive log.
The five write-ups, the drafts for Apple and the probe are in
`research_notes/CarPlay handoff/`. **Read** below means read in a simulator
binary, **drive** means a line in the 12-05 archive, **probe** means run in a
simulator on 12-23. Nothing here has been seen on a car's screen.

**How the template picks a player.** `CarPlayTemplateUIHost` asks MediaRemote
for the app's bundle id with no player named
(`MPCPlayerPath: bundleID=com.colbyr.ctunes`, drive). The daemon answers with
the system's active player when its client is ours or the one
RemotePlayerService runs for us, since both match the bundle (read), and the
host keeps the answer until its invalidation handler is called
(`Calling PlayerPathInvalidationHandler`). That is called when:

- a client for the bundle registers or goes away,
- **the active player changes inside a client for the bundle**,
- the host's own connection to the daemon starts or resumes.

It is not called when the system's active client moves between our two
clients. The drive has seven calls, each 1 to 10ms after one of those causes,
and nine direct switches between our player and MusicKit's with no call. The
`CarPlay` shell, which draws the dashboard, asks for `local active` and
followed every switch. No feature flag or SDK check was found around any of
this.

**What that corrects above.** The template is not bound once: it re-resolved
seven times in the drive. The 19:07 host was 23 minutes old, not new; what was
new was its first connection to the daemon, two seconds after audiomxd had
resumed the paused Apple Music song. The forum's "no `contentItemChange`
reaches the host" is true only of a host bound to our player: posts follow the
resolved path. The active client comes back to ours 6ms after our session
stops being mixable, not 0.4s after `AVPlayer` starts. The `internalFailure`
from `requestToBecomeSystemPrimary()` was the daemon's `Rejecting set ASE to
local: client is not the now-playing client`, asked once and 99ms early.

**Closed.**

- **Declaring a state.** `MediaSession` and `MPNowPlayingSession` never send
  one (read). `MPNowPlayingInfoCenter.playbackState` does, and a phone drops
  it without `com.apple.mediaremote.set-playback-state`: a public pull request
  quotes the phone's "Ignoring setPlaybackState because application does not
  contain entitlement", and RemotePlayerService carries that entitlement in
  the drive. **The simulator's daemon has no such check**, so a desk test of
  declared state passes where a phone fails.
- **The election.** It follows the one process audiomxd calls now playing
  (all 13 changes in the drive). A mixable session is not allowed to be it.
  Nothing a client sends moves it.
- **`RemoteMediaSession`.** A separate origin, shown as another device. The
  template asks the local origin.
- **MusicKit's side.** One player per app, made on the first connection;
  stop, a new queue and `prepareToPlay` touch no player (read).
- **The template's own switches.** Popping and pushing it again,
  `nowPlayingMode`, `allowsMiniPlayer`, `updateNowPlayingButtons` and a new
  scene connection don't resolve again (read).

**The bounce** (`NowPlayingPublisher.bounce`, switch "Bounce the active player
at handoffs", on by default, needs "Publish through MediaSession"). The one
cause an app can produce is the middle one. So there is a second
`MediaSession` over the same state (`NowPlayingMirror`, id `mirror`), and at
each handoff the mirror is asked to be the app's primary session and then the
real one again. The app's active player changes twice and ends where it was;
the host is told to look twice and resolves to whichever client is the
system's active one by then.

- Into a song: 300ms after MusicKit reports playing (the active client
  followed by 30ms in the drive). The host should land on MusicKit's player,
  which reads playing.
- Out of a song: once our session is exclusive again
  (`reclaimExclusiveSession`), or 500ms after `AVPlayer` is running when the
  mixable hold is off. The host should land back on ours.
- **It has to follow the election, not lead it.** Asked while MusicKit's
  client is still the active one, the host resolves to MusicKit's player
  again and nothing tells it to look afterwards.
- **It ends on the real session** because a change of active player re-runs
  no inference (read): a player keeps the state worked out for it while it
  was active. Left on the mirror, the car would read paused until the audio
  next changed.

Probe (`research_notes/CarPlay handoff/bounce-probe/`, two `MediaSession`s
over looped silence, iOS 27.0 simulator):

| asked | daemon |
|---|---|
| the session that isn't primary | `setting activePlayerClient from <A> to <B>` 1 to 5ms later, 9 of 9 |
| while the app was the active client | `Calling PlayerPathInvalidationHandler` 4ms after each change, 5 of 5 |
| mirror then player, back to back | **one change, left on the mirror**: the player still read primary and the framework sent nothing |
| mirror, wait for `isApplicationPrimary` to drop, player | both changes, 7ms apart; the wait was 5 to 7ms |
| mirror, 50ms, player | both changes |
| a third session made for it, then player | both changes; registering it is itself a change the daemon infers for |

The simulator never infers playing (`Unknown` to `Paused` and no further), has
no car and can't run MusicKit, so the probe proves only that the two asks
reach the daemon and invalidate a follower. **`CTUNES_DEV_BOUNCE=8`** bounces
that many seconds after the session is made; `CTUNES_DEV_MUTE` is on this
branch now too.

**To check on the phone** (USB, DeviceHub's CarPlay screen, then
`log collect`), in this order:

1. Plex track, open Now Playing in the car, Play Next an Apple Music song,
   let it hand over. Pass: `mediaremoted` logs two `setting activePlayerClient`
   lines for our client and `Calling PlayerPathInvalidationHandler … 〖 LOCL ❯
   com.colbyr.ctunes ❯ 〗` for the host, and the template shows the song
   playing with the scrubber moving. Our line is `session bounce (MusicKit
   running)`.
2. Let it hand back. Pass: the same two lines after `session exclusive again`,
   the template on the Plex track, playing, and its pause pausing the track.
3. The 19:07 case: connect the car during a paused song, play, skip to a Plex
   track. Pass: the template leaves the song.
4. If 2 lands on ours reading paused, a data-source line fell between the two
   asks: registering a throwaway session after it is the repair (the probe's
   last row).
5. "Bounce now" on the spike page with the car on the wrong player, to
   separate timing from mechanism.

**On the phone, 2026-12-23** (iOS 27.3.1, USB, DeviceHub's CarPlay screen,
the spike as it was at `5094f40`; the lines are in
`research_notes/CarPlay handoff/phone-run-2026-12-23.txt`). **It works.**
Every bounce reached the host as `Calling PlayerPathInvalidationHandler` 2 to
4ms after the change, and every handoff ended with the host on the right
player reading playing. "Bounce now" was never needed. Checks 1, 2 and 3
pass; 4 never came up.

| handoff | engine ready | host right, reading playing | what the screen did until then |
|---|---|---|---|
| into a song, MusicKit cold (21:51:21.512) | +1.09s | +1.44s | the song's title on our player, paused |
| into a song, MusicKit warm (21:52:36.462) | +0.22s | +0.59s | the same |
| out of a song (21:52:28.133) | ours active at +0.49s | +1.20s | the song still up, paused |
| out of a song (21:53:05.474) | ours active at +0.39s | +1.99s | the song paused, then **the mirror paused for 0.76s** |

What the second of lag is made of:

- **Into a song** the host is on our player while MusicKit starts, and ours
  reads paused because nothing is playing: that part is the real gap between
  the tracks (1.1s the first time, 0.2s once MusicKit had a queue). The other
  0.31s was the bounce's own delay. The election had moved 15ms after
  MusicKit reported running.
- **Out of a song** our client was the active one 35 and 78ms after the
  session was asked to be exclusive, and the bounce then waited out the 700ms
  the reclaim takes to see that the audio held.
- **The host can catch the mirror between the two changes** (21:53:06.700,
  `playbackState returned <Paused>` for the mirror). It is told again by the
  second change, but waits 0.3 to 0.8s before it resolves a second time (all
  six bounces). The mirror never reads playing: its inferred state went
  `Unknown` to `Paused` when it was made and never moved, which is the read
  finding (state is kept per player, worked out for the active one) seen on a
  device.
- Our session reads `isSystemPrimary` true through a whole Apple Music song,
  so it says nothing about which of the two clients the system is on.

**One turn, early** (`NowPlayingPublisher.BounceStyle.turn`, the picker under
the switch, the default from here; "There and back" is the style above,
untouched). One change, onto whichever of the two is not the active player,
so the host is told once and resolves at once. Then a third session
(`spare`) is made and dropped: a player registering is one of the things
that works the state out again, with the new one active, so the player the
host has just landed on goes to playing and the host hears it. The asks move
up: 80ms and again 400ms after MusicKit reports running (the second shows
nothing with the host already on MusicKit's player), and 150ms after the
exclusive ask, with one more at `session exclusive again`. `claim` leaves the
mirror alone when it leads. **Not seen on a phone yet.** What to read:

1. Out of a song, after `session bounce (exclusive asked)`: does
   `mediaremoted` set the turned-to player's inferred state to `Playing`
   within a few ms of the spare registering, and does the host's
   `playbackState` for it follow? If it stays `Paused` until the bounce at
   `exclusive again`, registering does not do it on a device and that later
   bounce is what saved it.
2. Whether the bounce at `exclusive again` shows: the host goes to the other
   player, which reads paused for the few ms until the spare lands.
3. Into a song: the host on MusicKit's player within ~0.1s of it running.

**On the phone again, 2026-12-23 23:38, one turn, early** (seven handoffs
out of a song, seven into one, five from one song to the next; extract in
`research_notes/CarPlay handoff/phone-run-2026-12-23-turn.txt`). Passable
still, and flashing: play then pause glyphs at every change, between two
Apple Music songs too, and out of a song the Plex track was audible before
the song left the screen. **What the screen drew is in the host's own log**:
`Showing play button`, `Showing pause button` and `Loading artwork … for
snapshot: <title>` from `CarPlayTemplateUIHost` (subsystems
`com.apple.carplaysupport` and `com.apple.carplayui`), which is what every
time below is read from.

1. **Registering a player does work the state out again on a device.** Each
   spare set the turned-to player's inferred state to `Playing` and the other
   of ours to `Paused`, 2 to 17ms after the change.
2. **The host reads sooner than that.** Its `playbackState` request went out
   1 to 9ms after `Calling PlayerPathInvalidationHandler` when it lost: it
   read `Paused` first in 8 turns of 14 and drew the play glyph for 8 to 27ms
   before the change reached it. The spare was made only once the ask had
   returned.
3. **Out of a song the song stayed up, paused, for 0.61 to 0.79s**, with the
   Plex track audible within 0.06s (a file on disk). That is the 300ms the
   reclaim waited after `AVPlayer` started, the 150ms the bounce waited after
   the ask, and the starts either side. The election itself is instant:
   audiomxd logs `Now Playing App changed from …RemotePlayerService to
   com.colbyr.ctunes` in the millisecond of the ask (`reason
   NewInterruptionStyle`), and mediaremoted's active player follows 9 to 17ms
   later.
4. **A pause was heard in the Plex track there.** At all seven, audiomxd set
   our player's `IsPlayingOutput` to NO 54 to 179ms after the session went
   exclusive, and never back to YES. Whether that is the pause is not shown;
   it is the only thing in the log at that moment.
5. **Into a song the bounce was late, not the election.** The now-playing
   app is reset in the millisecond our session goes mixable (`resetNowPlayingApp`),
   0.03 to 0.08s after the handoff. MusicKit was playing 0.16 to 0.28s after
   the handoff and the screen read playing at 0.33 to 0.44s: the status
   reaching us, the 80ms, and the host's read. The first time, with no
   MusicKit client yet, its client registering told the host by itself and
   the glyph followed MusicKit by 6ms.
6. **Between two Apple Music songs the bounces did harm.** Each song is its
   own queue, so MusicKit really is paused for 0.2s (0.6s on the car's own
   next, where the step onto the middle entry took two asks), and the host,
   on MusicKit's player already, draws that. The two bounces then made it
   read again: at 23:41:17 its answer took 216ms and at 23:41:29 the pause
   glyph came 0.45s after MusicKit was playing.

**Round three** (built 12-23, compiles for the phone, **not on a phone**):

- **Spares right behind the ask**: 1 and 3ms after it starts and one more
  once it has landed, in place of one after it returned.
- **Out of a song, in front: the session is exclusive before the item
  loads** (`takeSessionFirst`, switch "Take the session back first when in
  front", on by default). No change of category under a playing `AVPlayer`,
  so nothing for finding 4 to be, and ours is the now-playing app as the
  track starts; the car is told 60ms after `AVPlayer` reports playing and
  again at 500ms. That iOS allows it in front is the 12-05 drive's new queue
  over a song. In the background it is still the mixable path, which now
  asks 50ms after `AVPlayer` starts, not 300, and tells the car 100ms after
  the ask. `AVPlayer` left paused 0.8s after a take is read as a refusal and
  falls back to that path.
- **Into a song, the car is told when the session is yielded**
  (`Event.sessionYielded`, 60ms after), so it is on MusicKit's player before
  the song starts and draws its start from MusicKit. Once more 80ms after
  `running`; the ask at 400ms is gone.
- **No bounce from one Apple Music song to the next.** A play after a pause
  still asks.

What to read next time: `session bounce` lines now say `ask returned after`
and `landed after`; whether any `Response: playbackState … returned <Paused>`
follows a turn out of a song; `session exclusive before the item loads` at
each hand-back and no `back to the mixable path`; and the SCREEN lines for
how long the song stays up after `handoff MusicKit → AVPlayer`.

Not tried, and where the rest is. **One MusicKit queue for a run of Apple
Music songs**: the next song in the tail padding's place and a new tail
inserted as it advances, so MusicKit rolls on by itself and neither the
audio nor the car's glyph stops; our cursor then follows MusicKit, and every
change to what comes next has to be put into its queue. And starting
MusicKit's queue during the last seconds of a Plex track, as the gapless
handover does with a file.

**The fallback** (`CarPlayController.drawsNowPlaying`, switch "Draw Now
Playing ourselves", off by default): playing from a list in the car opens a
`CPListTemplate` with a `CPListTemplateDetailsHeader` (iOS 26.4) in the
system template's place: cover, title, "Artist · Album", a
`CPPlaybackConfiguration` that turns the first button into play/pause with the
position, previous and next beside it, and Up Next as the rows. Drawn from
`AudioPlayer`, so right for either engine. The bar's Now Playing button still
opens the system's template. Built against the headers and never seen: whether
the header counts on between writes is unknown, so the clock is written every
5s of play.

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
  --last 15m --output x.logarchive`, then `log show x.logarchive`. Root is
  required for a phone, and the output's folder has to exist ("failed to
  create archive: No such file or directory" otherwise): give an absolute
  path. Two hours of a drive is ~550 MB. Plain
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

In the car everything works but the display (problem 6), and the session path
doesn't change that (2026-12-05): the state is inferred from our audio there
too. A car that connects during a song binds to MusicKit's player, shows the
song through every Plex track after, and its play button restarts the song.
Lock screen previous works. Not yet tested: our now-playing writes off (the car's display rides on
it), Siri or a call during an Apple Music song, AirPods and headset buttons.

## Still to test in the car

**First: the bounce**, the five checks under "To check on the phone" above.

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
Music items, built on this branch behind the existing setting. Downloads
and Plex playlists stay Plex-only; hearts came later ("Favorites" below).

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
  "Favorite Songs" came back as a playlist with no entries because nothing
  was starred; with one song starred it had 1 entry in 1ms.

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
Rotation's play log, Siri's
entities, the hidden-card check for a pin of Apple Music picks, and the
settings page's copy, which still describes gap filling only. Untested on
a device: everything in this section but the probe.

## Favorites (2026-11-29, untested against a real account)

A heart on an Apple Music song is the account's favorite in Music
(`AppleMusicFavorites.swift`), and those songs join the Favorites page,
Shuffle Favorites, the car's tab and Siri through
`MergedLibrary.favoriteTracks`.

- **The read is Music's "Favorite Songs" playlist**, found by that name
  (nothing else marks it, so a phone in another language finds none) and
  left out of the Playlists subject. One library request for the lot.
  MusicKit has no favorite property on a song.
- **The writes are the web API's**, signed by `MusicDataRequest`:
  `POST /v1/me/favorites?ids[songs]=<catalog id>` (`ids[library-songs]`
  for an `i.…` id), documented as adding the song to the favorite songs
  playlist, falling back to `PUT /v1/me/ratings/songs/{id}` with
  `{"type":"rating","attributes":{"value":1}}`. **There is no call to
  remove a favorite**, so an unheart is `DELETE /v1/me/ratings/songs/{id}`,
  on the belief that a star and a rating of 1 are one thing. The Library
  Probe's FAVORITES section prints the ratings of the starred songs, which
  says whether they are, and the status of every call made this session.
- **A write is kept until Music's list agrees** (`AppleMusicFavoriteWrite`,
  in `UserDefaults` with the track): the playlist is the phone's copy of
  the cloud library and trails a write, and a catalog song the library
  doesn't take never shows there, so its write is the only record. A song
  hearted here and unstarred in Music before it ever reached the playlist
  stays hearted here.
- A song the server has too is left out of the merged list, like every
  other duplicate. The favorites pin downloads the server's tracks only.
- `AppModel.isFavorite` reads `AppleMusic.favoriteKeys` for an `am:` track,
  since those are built in many places with no rating; `canFavorite` is
  the one answer to whether a heart can be set.
- Verified in the simulator with the sample library only
  (`CTUNES_DEV_HEART=am-album:550`): the heart lands at the top of the
  Favorites page. No call to Apple has been made from this code yet.

## Downloads (2026-11-29, untested against a real account)

**MusicKit can't download or remove a song**, and the audio is protected,
so there is nothing for the app's own cache to fetch: downloading stays
in the Music app and the app follows it (`AppleMusicDownloads.swift`).

- `AppleMusic.downloaded` is the songs Music has on the phone
  (`MusicLibraryRequest<Song>` with `includeOnlyDownloadedContent`),
  counted per album against the album's track count and summed per
  `am-artist:` key. Read after every library read and each time a scene
  activates, since the downloading happens in another app.
- `Downloads.state(album)`, `state(artist:)`, `state(track)` and
  `isDownloaded` answer from it for an Apple Music item, so the badges,
  the track glyphs and the browse root's Downloaded filter come for free;
  a change bumps `Downloads.generation`.
- `Downloads.canPlay` lets an Apple Music song play with no network only
  when it is downloaded. "No network" is `NWPathMonitor`'s path, not the
  server's reachability: the song streams from Apple, so the server being
  away says nothing. The downloaded songs' library copies are remembered
  for the engine, so a queue restored offline needn't ask the catalog.
- Autoplay under the Downloaded filter takes downloaded Apple Music songs.
- **Music can hold one album twice** (seen on the phone: "The Head And
  The Heart" as a 2011 and a 2010 album after downloading it from the
  catalog, only the 2010 one downloaded). `readLibrary` keeps one per
  artist and exact folded title: the copy with downloads, then the one
  with more tracks. A "Deluxe" beside the plain album stays two. The
  dropped copy's songs are not shown.
- Not done: a playlist's badge, the rollup onto an artist the server has
  too, anything on the Storage page, and a Download item in the menus
  (Open in Music is the way there). **Not yet tried: playing a downloaded
  song in airplane mode.** An album the server has too is hidden as a
  duplicate, so downloading that one in Music shows nothing here.
- Verified in the simulator with the sample library only (its first album
  whole, its second in part): both pass the Downloaded filter with badges.

## Adding to the library (2026-11-29, untested against a real account)

`MusicLibrary.shared.add` takes a catalog song or album
(`AppleMusicLibraryAdds.swift`); **nothing removes one**, in MusicKit or
the web API, so that stays in the Music app. Playlists were left out on
purpose.

- "Add to Library" (`AddToMusicLibraryButton`) sits above Open in Music
  in the album and track menus of an Apple Music item the library doesn't
  hold: `AppleMusic.libraryKeys`, every song and album key of the last
  read (the copies the grid hides included) plus the adds made since.
- After an add the merged lists are read again at once, and 4s and 16s
  later, since Music's database takes it a moment after the call returns.
  How long that really is has not been measured.
- A failure is the model's `errorMessage`; success shows only as the item
  leaving the menu and the album arriving in the grid.

## Suggestions (2026-11-29, the real lookup untested)

The mix builder offers artists like the picks, from Apple Music's similar
artists (`AppleMusicSuggestions.swift`, the strip in `MixBuilderView`):
a "Suggestions" row above the pool, each tile an artist pick at a tap.

- Seeds are the picks' artists (an artist pick, an album pick's artist;
  playlists and the favorites name none), up to five, taking turns as in
  autoplay (`AutoplayPicker`), twelve offered. Picks made from the strip
  don't seed it, or it would re-deal under the finger.
- An artist either library has is that library's artist. **Any other is
  an `am-artist:` pick with nothing behind it in the library**, and
  `MergedLibrary.tracks(forArtist:)` answers for one with the catalog's
  top songs (ten, `artistTopTracks`), so the pick plays, pins and shuffles
  like any other. Its tile says "Apple Music".
- **The strip is in the pool's unit.** Under Albums each suggested
  artist gives one album: their most played in the library, or for an
  artist the library has nothing by the first album the catalog features
  (`featuredAlbum`, else their first full album), an ordinary `am-album:`
  pick. Under Playlists there is no strip. Ghost tiles stand in while the
  first batch loads (`CTUNES_DEV_SUGGEST_SLOW=1` holds them up).
- **Order: the server's first, then the Apple Music library's, then the
  catalog's** (`tier`), each keeping its own order, sixteen at most.
- **Under Albums the strip leads with more by the artist of each album
  picked** (`sameArtistAlbums`): up to three of theirs in the pool, most
  played first, and the newest record of theirs the pool lacks (the artist
  page's shelf). Not for an artist picked whole.
- Vetoed artists are left out; under the builder's Downloaded filter only
  artists with downloads are offered. Hidden while the pool is searched.
- Open: the artist page of an `am-artist:` pick nothing is owned by shows
  only the Apple Music shelf; a pinned mix of such picks needs a network
  every play.
- Verified in the simulator with the sample lookup (the library's own
  artists stand in for similar ones): the strip shows and re-deals.

## Autoplay (2026-11-29, prototype)

When a queue is two entries from running out, `Autoplay` (owned by `AppRuntime`, driven
by `AudioPlayer.queueMoved`) appends a batch of ten: songs by artists Apple Music calls
similar to the ones the listener queued. Off by default (`autoplay.enabled`, per device),
needs the Apple Music setting on, a subscription and a connection. The toggle is the
infinity button beside Up Next and a switch on the Apple Music settings page; Up Next
draws an "Autoplay" divider before the first appended entry.

Measured on the phone with `AppleMusicAutoplayProbe` (Settings → Apple Music → Debug →
Autoplay Probe, or `CTUNES_DEV_AUTOPLAY_PROBE` on the Mac build):

- `Artist.similarArtists` gives ten per seed, closest first, with more pages behind;
  0.3 to 1.5s a seed (one took 4.1s). `topSongs` gives ten in about 0.3s.
- **No candidate was named by two seeds** in any of four seed sets, so ranking by overlap
  does nothing. The seeds take turns instead (`AutoplayPicker`, PlexKit, tested): each
  turn gives that seed's closest unused artist, turns shared by how much of the queue the
  seed has, the last five tracks counted twice.
- The library has few of the candidates (1 of 18, 2 of 10, 7 and 4 of 50), so most of
  what is appended streams from Apple Music.

Decisions: no preference for owned artists when picking; an artist the merged library
has plays from it, anyone else from the catalog's top songs, two songs an artist. With
the browse root's Downloaded filter on (`albumDownloadedOnly`) only tracks with a file
are appended, and with none the queue ends as before. Every veto applies. Repeat All
wins. Switching it off removes the appended entries not yet played. A batch that comes
back after the queue ran out carries playback on.

Not done: the appended marks aren't saved with the queue (a restored queue reads as all
the listener's, and seeds from all of it); skips and hearts don't steer the picks; no
toggle in the closed Duo's strip or on CarPlay; nothing has played on a device yet
(simulator only, with sample similar artists drawn from the library).

The Mac build ("Designed for iPad") runs for MusicKit probes: build with the Admin ASC
key (`-allowProvisioningUpdates -allowProvisioningDeviceRegistration`, the key flags from
`scripts/testflight.sh`), wrap the product as `X.app/Wrapper/ctunes.app` with a
`WrappedBundle` symlink, and `open --env`. The first run waits on the Apple Music access
prompt, which only a person can click. In zsh `log` is a builtin: use `/usr/bin/log`.
