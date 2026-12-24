# Drive log, 2026-12-05: how CarPlay's Now Playing chose between our two players

Source: `/Users/colbyrabideau/src/ctunes/.claude/worktrees/apple-music-spike/build/car-2026-12-05.logarchive`,
read with `/usr/bin/log show --info --debug`. It covers 17:30:00 to 19:49:37; every time below is the
archive's own, -0500, which matches the local times in `notes/apple-music.md`.

Every line in a code block is copied from the archive by a script
(`/private/tmp/claude-501/s/391604902977/scratchpad/findings/log/build.py`), not retyped. A line that ends in ` …` was
cut for length; nothing else was changed. The prefix is the process and pid. The extracts the script reads are in
`/private/tmp/claude-501/s/391604902977/scratchpad/findings/log/`.

The two players:

- **ours**: `【 LOCL (iPhone) ❯ com.colbyr.ctunes (915) Disc Changer ❯ player 】` (pid 511 until that process died at 17:58:23)
- **MusicKit's**: `【 LOCL (iPhone) ❯ com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ com.colbyr.ctunes 】`

"The host" is `CarPlayTemplateUIHost`, which draws the Now Playing template. "The shell" is the process named
`CarPlay` (pid 853, bundle `com.apple.CarPlayApp`), which draws the dashboard and the status bar's now-playing.

## Short answers

1. **The template is bound to a bundle, not a player, and re-resolves only when its invalidation handler is called.**
   The host asks MediaRemote to resolve `〖 LOCL ❯ com.colbyr.ctunes ❯ any player 〗` and then talks to whichever
   player came back until the handler registered on that unresolved path fires. It fired seven times in the drive
   (section 1.3), each time 1 to 10 ms after a client of the bundle came, went or set its active player, or after
   the host's own connection started or resumed. The active client switched directly between our two players nine
   times while a template was bound and the handler was called at none of them. That is what the reading of the
   binaries predicts (section 1.7); the strings it named are not in the archive.
2. **The forum report holds for a host bound to our player and is wrong as a general statement.** mediaremoted
   posts `contentItemChange` only for the path a client is on. Host 857 (on ours) got 21 for ours and none for
   MusicKit's; host 1176 (on MusicKit's) got 3 for MusicKit's.
3. **At 19:07 the car connected while an Apple Music song was the paused current track.** audiomxd sent Play to the
   top of its now-playing stack, which was MusicKit's player. Two seconds later the host connected and resolved the
   bundle path to MusicKit's player, which was then the active client and playing. Correct at that instant; it
   never moved when the queue went back to a Plex track 14 seconds later.
4. **Our player's state is only ever inferred; MusicKit's is set explicitly 44 times.** Inferred state is
   audiomxd's "now playing app" plus "is playing". A mixable session is `allowedToBeNowPlayingApp NO`, so the
   instant the app makes its session mixable for the handoff, our player reads `<Paused>`.
5. **Every one of the 13 active-client changes on the phone was written by `inferredNowPlayingClient`**, less than
   0.4 ms before, and all but the one at the old process's death came 0.2 to 3.2 ms after mediaremoted's audio
   data source changed its now-playing pid, which follows audiomxd's `Now Playing App changed`. The election
   follows the audio session, not what either player declares.
6. **Yes.** The shell asks for `MPCPlayerPath: local active`, its handler is on `〖 LOCL ❯ any client ❯ any player 〗`,
   and it re-resolved at every flip, including 19:07:31 when the template stayed on MusicKit's.

## 1. The template host: lifetimes, binding, every rebinding

### 1.1 Lifetimes

| pid | first line | last line | car sessions | what it hosted |
|---|---|---|---|---|
| 857 | 17:57:22.609 | 18:02:52.583 | `Car[4-3]` | Google Maps; ctunes scene 17:57:30 to 17:58:23 (app pid 511), again 17:58:27 to 18:02:51 (pid 915) |
| 1176 | 18:44:08.961 | 19:48:39.588 | `Car[4-5]` 18:44, `Car[4-7]` 18:48, `Car[4-9]` 19:07, `Car[4-11]` 19:47 | Google Maps in all four; ctunes scene 19:07:16 to 19:15:34 and from 19:47:54 |

The 19:07 host was **not a new process**. Pid 1176 had been running for 23 minutes for Google Maps. What was new at
19:07:16.800 was its first connection to mediaremoted:

```
19:07:16.800647 mediaremoted[41] Default [MediaRemote] Client with pid 1176 opened connection.
19:07:16.803013 mediaremoted[41] Default [MediaRemote] Adding client <MRDMediaRemoteClient 0xe000075a048ef80, bundleIdentifier = com.apple.CarPlayTemplateUIHost, pid = 1176, entitlements=264241666>
```
### 1.2 How it binds

The host builds an `MPCPlayerRequest` whose path names only the bundle, registers an invalidation handler on the
unresolved path, asks MediaRemote to resolve it, and addresses everything to the answer. The first binding, to our
player in the old app process:

```
17:57:30.541861 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] RRC <MPCPlayerRequest: 0x7b1f222b20 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>: Needs reload [request changed]
17:57:30.541898 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] RRC <MPCPlayerRequest: 0x7b1f222b20 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>: Starting automatic reloading
17:57:30.544988 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] RRC <MPCPlayerRequest: 0x7b1f223d40 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>: Needs reload [request changed]
17:57:30.545021 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] RRC <MPCPlayerRequest: 0x7b1f223d40 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>: Starting automatic reloading
17:57:30.546796 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Added PlayerPathInvalidationHandler 0x7b1f6881b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:57:30.548711 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: resolvePlayerPath<6D3B1C78-885F-4B35-8D96-20622E6A5FCE> for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:57:30.549281 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: playbackState<D78D702B-7670-4824-9C77-AF6725EB901B> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (511) Disc Changer ❯ 􀃪 player 】
17:57:30.551899 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<D78D702B-7670-4824-9C77-AF6725EB901B> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (511) Disc Changer ❯ 􀃪 player 】 in 0.0026 seconds
```
The answer to `resolvePlayerPath` is always `<<private>>`. Which player came back is read off the next request,
which carries a resolved path with a pid.

### 1.3 Every call of the host's handler

This is the complete list. `ppih.txt` holds every `PlayerPathInvalidationHandler` line from every process.

| time | host | what mediaremoted or the system did just before | resolved to |
|---|---|---|---|
| 17:58:23.286 | 857 | app pid 511 died: client invalidated, `Removing nowPlayingClient` (10 ms before) | nothing (`response without any available now playing item`) |
| 17:58:29.290 | 857 | new app pid 915: `Creating nowPlayingClient` (2.0 ms before) | ours (915), `<Paused>` |
| 17:58:29.292 | 857 | `Creating playerClient`, `setting activePlayerClient to`, `ActiveNowPlayingPlayer changed from (null) to player` (2.9 ms before) | ours (915) |
| 17:58:46.262 | 857 | RemotePlayerService's client: `setting activePlayerClient from … to …` and `ParentAppBundleIdentifier changed from (null) to com.colbyr.ctunes`, 50 microseconds apart (6 ms before) | **ours (915) again**, `<Paused>`; active client was Overcast, MusicKit's player `<Paused>` |
| 19:07:16.805 | 1176 | nothing in mediaremoted; 99 microseconds after the handler was added, on the host's first connection | MusicKit's (921), `<Playing>`; active client was MusicKit's |
| 19:47:05.640 | 1176 | host went `running-suspended` to `running-active`; mediaremoted `Resumed connection` | **ours (915)**, `<Playing>`; active client was ours |
| 19:47:05.645 | 1176 | same resume, 5 ms later | ours (915) |

Which of the two 17:58:29 calls goes with which mediaremoted line is by order only.

All handler lines of both hosts:

```
17:57:30.546796 Default 857 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x7b1f6881b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:23.286525 Default 857 CarPlayTemplateUIHost: Calling PlayerPathInvalidationHandler 0x7b1f6881b0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:23.286575 Default 857 CarPlayTemplateUIHost: Removing PlayerPathInvalidationHandler 0x7b1f6881b0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:23.287651 Default 857 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x7b1f358900 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.290050 Default 857 CarPlayTemplateUIHost: Calling PlayerPathInvalidationHandler 0x7b1f358900 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.290110 Default 857 CarPlayTemplateUIHost: Removing PlayerPathInvalidationHandler 0x7b1f358900 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.290699 Default 857 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x7b1f37f780 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.292069 Default 857 CarPlayTemplateUIHost: Calling PlayerPathInvalidationHandler 0x7b1f37f780 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.292105 Default 857 CarPlayTemplateUIHost: Removing PlayerPathInvalidationHandler 0x7b1f37f780 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.853135 Default 857 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x7b1fb227f0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.262135 Default 857 CarPlayTemplateUIHost: Calling PlayerPathInvalidationHandler 0x7b1fb227f0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.262176 Default 857 CarPlayTemplateUIHost: Removing PlayerPathInvalidationHandler 0x7b1fb227f0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.265870 Default 857 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x7b1f150180 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.805652 Default 1176 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x73cb44b7b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.805751 Default 1176 CarPlayTemplateUIHost: Calling PlayerPathInvalidationHandler 0x73cb44b7b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.805955 Default 1176 CarPlayTemplateUIHost: Removing PlayerPathInvalidationHandler 0x73cb44b7b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.806199 Default 1176 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x73cb448690 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.640154 Default 1176 CarPlayTemplateUIHost: Calling PlayerPathInvalidationHandler 0x73cb448690 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.640624 Default 1176 CarPlayTemplateUIHost: Removing PlayerPathInvalidationHandler 0x73cb448690 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.640804 Default 1176 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x73cba6fdb0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.645737 Default 1176 CarPlayTemplateUIHost: Calling PlayerPathInvalidationHandler 0x73cba6fdb0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.645938 Default 1176 CarPlayTemplateUIHost: Removing PlayerPathInvalidationHandler 0x73cba6fdb0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.664349 Default 1176 CarPlayTemplateUIHost: Added PlayerPathInvalidationHandler 0x73cba6e5e0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
```
### 1.4 The seconds around each

**17:58:23, the old app process dies.** mediaremoted, then the host 10 ms later:

```
17:58:23.276084 mediaremoted[41] Default [MediaRemote] Client <MRDMediaRemoteClient 0x8000075a0e52d00, bundleIdentifier = com.colbyr.ctunes, pid = 511, entitlements=0> invalidated.
17:58:23.276168 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Removing nowPlayingClient 􀐥 com.colbyr.ctunes (511) Disc Changer for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
17:58:23.276472 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (511) Disc Changer ❯ 􀃪 player 】 to 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
17:58:23.278703 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.activePlayerPathDidChange because activePlayerPath changed from <【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (511) ❯ 􀃪 player 】> to <(null)>
17:58:23.278825 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] CanBeNowPlaying changed to false for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (511) Disc Changer ❯ 􀃪 player 】
17:58:23.286525 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x7b1f6881b0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:23.286614 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewareControllerOperation [Controller Invalidated] request: <MPCPlayerRequest: 0x7b1f6c5ae0 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
17:58:23.287013 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewareControllerOperation [Controller Invalidated] request: <MPCPlayerRequest: 0x7b1f6c69e0 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
17:58:23.287780 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: resolvePlayerPath<AE9A9BAF-B0EA-40D8-807C-8C2F774039DF> for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:23.289285 CarPlayTemplateUIHost[857] Default (CarPlayUI) [com.apple.carplayui:General] Received MPRequestResponseController response without any available now playing item.
```
The host's car scene for the app was torn down 76 ms later (`sceneDidInvalidate` at 17:58:23.362) and a new one
connected at 17:58:27.634, with new requests that again found nothing until the new process registered.

**17:58:29, the new app process registers its player.** The handler fires twice, 1 to 3 ms after the player and
its `CanBeNowPlaying` appear:

```
17:58:25.031865 mediaremoted[41] Default [MediaRemote] Adding client <MRDMediaRemoteClient 0xa000075a0f26800, bundleIdentifier = com.colbyr.ctunes, pid = 915, entitlements=0>
17:58:29.288056 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Creating nowPlayingClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】
17:58:29.289113 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] Creating playerClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289185 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting activePlayerClient to <<private>>
17:58:29.289203 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ActiveNowPlayingPlayer changed from (null) to player for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289276 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Unknown> to <Paused>
17:58:29.289450 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] CanBeNowPlayingPlayer changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289578 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] CanBeNowPlaying changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.290050 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x7b1f358900 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.291292 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: playbackState<29F8458A-0906-4898-A2DB-EC5B6FECD771> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.292069 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x7b1f37f780 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:29.292825 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<29F8458A-0906-4898-A2DB-EC5B6FECD771> returned <Paused> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 in 0.0016 seconds
```
```
17:58:29.853530 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<967685F4-034C-4860-A4D7-9BE0C0B8899E> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 in 0.0001 seconds
```
**17:58:46, MusicKit's player appears. The notes missed this one.** RemotePlayerService connects and its client
and player are created under its own bundle id, which calls nothing in the host. 43 ms later it sets its active
player and its parent bundle becomes ours, and the host's handler fires 6 ms after that. The host re-resolves and
**gets our player again**:

```
17:58:46.209091 mediaremoted[41] Default [MediaRemote] Adding client <MRDMediaRemoteClient 0x7000075a0f26440, bundleIdentifier = com.apple.MediaPlayer.RemotePlayerService, pid = 921, entitlements=264241684>
17:58:46.213354 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Creating nowPlayingClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.213446 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] Creating playerClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.213479 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】 setting activePlayerClient to <<private>>
17:58:46.213485 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ActiveNowPlayingPlayer changed from (null) to com.colbyr.ctunes for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.256090 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】 setting activePlayerClient from <<private>> to <<private>>
17:58:46.256140 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ParentAppBundleIdentifier changed from (null) to com.colbyr.ctunes for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.262135 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x7b1fb227f0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.262466 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewareControllerOperation [Controller Invalidated] request: <MPCPlayerRequest: 0x7b1fc0cfa0 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
17:58:46.262484 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewareControllerOperation [Controller Invalidated] request: <MPCPlayerRequest: 0x7b1fc0d680 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
17:58:46.265870 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Added PlayerPathInvalidationHandler 0x7b1f150180 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.265889 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: resolvePlayerPath<5D8DF521-3D63-4E0F-A842-83D679AB5256> for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.266317 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: playbackState<17D00FC1-4DCC-4988-9507-D53EF99883C5> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:46.266522 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<17D00FC1-4DCC-4988-9507-D53EF99883C5> returned <Paused> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 in 0.0002 seconds
```
At that instant the active client was Overcast (since 17:58:46.085), our player was inferred `<Paused>` and
MusicKit's player had not played yet. The switch to Overcast is not what called it: the shell's handler, which is
on the any-client path, was called for that switch at 17:58:46.098, 13 ms after it, and the host's call is 177 ms
after. MusicKit's `CanBeNowPlaying changed to true` 53 ms later did not call the handler, and neither did its
becoming the active client at 17:58:47.420:

```
17:58:46.315127 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] CanBeNowPlayingPlayer changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.315171 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] CanBeNowPlaying changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
17:58:47.420113 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) Overcast ❯ 􀽍 default 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
```
**19:07:16, host 1176's first resolve.** Covered in section 3.

**19:47:05, a controller bound to MusicKit's player moves to ours with no process replaced. The notes missed this
one too.** The car reconnected (`Car[4-11]`). The host had logged nothing since 19:15:35 and was suspended.
RunningBoard resumes it, mediaremoted resumes its connection, and 1 ms later the host calls the handler and
resolves the same bundle path to our player:

```
19:47:05.636753 mediaremoted[41] Default [XPC] [ConnectionMonitor] Updated connectionStatus = Running for <private> after 124.709344 seconds
19:47:05.638371 CarPlayTemplateUIHost[1176] Default (RunningBoardServices) [com.apple.runningboard:monitor] Received state update for 1176 (app<com.apple.CarPlayTemplateUIHost(FEEDEEEE-DDDD-CCCC-BBBB-0000000001F5)>, running-suspended-NotVisible
19:47:05.639039 CarPlayTemplateUIHost[1176] Default (RunningBoardServices) [com.apple.runningboard:monitor] Received state update for 1176 (app<com.apple.CarPlayTemplateUIHost(FEEDEEEE-DDDD-CCCC-BBBB-0000000001F5)>, running-active-NotVisible
19:47:05.640154 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x73cb448690 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.640333 CarPlayTemplateUIHost[1176] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewareControllerOperation [Controller Invalidated] request: <MPCPlayerRequest: 0x73cbf5e3a0 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
19:47:05.640337 CarPlayTemplateUIHost[1176] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewareControllerOperation [Controller Invalidated] request: <MPCPlayerRequest: 0x73cbf5e120 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
19:47:05.640804 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Added PlayerPathInvalidationHandler 0x73cba6fdb0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.640817 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: resolvePlayerPath<9C908D70-818A-43AE-8CFA-9424DFF0CE6D> for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.641422 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: playbackState<CF2C8531-5DCD-4EB5-A390-63F62B01C909> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
19:47:05.641673 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<CF2C8531-5DCD-4EB5-A390-63F62B01C909> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 in 0.0003 seconds
19:47:05.645737 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x73cba6fdb0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:47:05.651752 mediaremoted[41] Info [MediaRemote] Releasing assertion <private> task finished: connection successfully resumed
19:47:05.651783 mediaremoted[41] Default [XPC] [ConnectionMonitor] Resumed connection <private> in 0.015027 seconds
```
Two limits on what this shows. The app's car scene was not up at that moment: it was torn down at 19:15:34 and
came back at 19:47:54, so the controllers that moved were ones the host had kept (one of the two requests started at
19:07:16.801 never logged `Ending automatic reloading`). And our player had been the active client since
19:07:45.651 and playing since 19:47:03, so it does not separate "active" from "playing". The requests the new
scene made at 19:47:54 went to ours as well:

```
19:48:12.627137 CarPlayTemplateUIHost[1176] Info (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] FINISH Request: <MPCPlayerRequest: 0x73cb74e800 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>> Response: <MPCPlayerResponse: 0x73cbd117a0 request=0x73cb74e800 playerPath=<MPCPlayerPath: origin[MR]=iPhone-1280262988 bundleID[MR]=com.colbyr.ctunes pid[MR]=915 playerID[MR]=player pid=915 playerID=player>> [0.004759s]
19:48:12.627144 CarPlayTemplateUIHost[1176] Info (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] RRC <MPCPlayerRequest 0x73cba5a120>: Request finished loading
```
The same resume behaviour shows in three other processes, each calling its handlers within 3 ms of a
`ConnectionMonitor … Running` line, so it is MediaRemote's client library, not something the host does:

```
18:02:51.323121 mediaremoted[41] Default [XPC] [ConnectionMonitor] Updated connectionStatus = Running for <private> after 129.293706 seconds
18:02:51.325705 Default 863 Media: Calling PlayerPathInvalidationHandler 0x7d83457e10 for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
18:02:51.325713 Default 863 Media: Calling PlayerPathInvalidationHandler 0x7d83457e10 for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
18:02:51.371122 mediaremoted[41] Default [XPC] [ConnectionMonitor] Resumed connection <private> in 0.047998 seconds
19:47:02.964312 mediaremoted[41] Default [XPC] [ConnectionMonitor] Updated connectionStatus = Running for <private> after 122.053388 seconds
19:47:02.965705 Default 1232 MediaRemoteUI: Calling PlayerPathInvalidationHandler 0x7933021620 for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
19:47:02.982858 mediaremoted[41] Default [XPC] [ConnectionMonitor] Resumed connection <private> in 0.018544 seconds
```
### 1.5 What did not rebind it

Every change of the phone's active now-playing client, with the host that had a template bound at the time and
whether its handler was called within the next second:

| time | active client | host bound | handler called |
|---|---|---|---|
| 17:58:23.276472 | ours (511) | 857 | yes, 10 ms after: the client itself went |
| 17:58:29.468422 | ours (915) | 857 | no; called 176 ms before, when the client came |
| 17:58:46.085650 | ours (915) → fm.overcast.overcast (664) | 857 | no; the call 177 ms later follows RemotePlayerService's client (section 1.4) |
| 17:58:47.420113 | fm.overcast.overcast (664) → MusicKit's (921) | 857 | no |
| 18:01:06.316639 | MusicKit's (921) → ours (915) | 857 | no |
| 18:01:25.752448 | ours (915) → MusicKit's (921) | 857 | no |
| 18:01:32.371609 | MusicKit's (921) → ours (915) | 857 | no |
| 18:01:38.044322 | ours (915) → MusicKit's (921) | 857 | no |
| 18:01:42.268312 | MusicKit's (921) → ours (915) | 857 | no |
| 18:02:06.391243 | ours (915) → MusicKit's (921) | 857 | no |
| 19:07:31.068451 | MusicKit's (921) → ours (915) | 1176 | no |
| 19:07:41.127654 | ours (915) → MusicKit's (921) | 1176 | no |
| 19:07:45.651250 | MusicKit's (921) → ours (915) | 1176 | no |

9 of these are direct switches between our two players (18:01:06.316 to 19:07:45.651). The
host's handler was called at none of them: host 857 has no handler line between 17:58:46.265 and its last line,
host 1176 none between 19:07:16.806 and 19:47:05.640.

Also not triggers, each seen with the handler registered and not called: either player's playback state changing
(explicit or inferred), `CanBeNowPlaying` changing on MusicKit's client (17:58:46.315), a content item or queue
change, the global `com.apple.MediaRemote.activePlayerPathDidChange` post, and the host's own Play and Pause
commands.

### 1.6 The resolution rule, as far as the archive shows it

The result of `resolvePlayerPath` is `<<private>>`, so the rule is inferred from the three resolves made while two
players matched the bundle:

| time | active client | ours | MusicKit's | resolved to |
|---|---|---|---|---|
| 17:58:46.266 | Overcast | inferred `<Paused>` | `<Paused>` (inferred, 50 ms old) | ours |
| 19:07:16.806 | MusicKit's | inferred `<Paused>` | `<Playing>` | MusicKit's |
| 19:47:05.641 | ours | inferred `<Playing>` | `<Paused>` | ours |

That fits "the origin's active client when it is the bundle or has it as parent, else the client whose bundle id is
the bundle itself", and it fits "the one that is playing, else the direct match". The archive cannot tell these
apart: there is no resolve made while the active one was paused and the other playing.

### 1.7 Checked against the reading of the binaries

The reading: the host caches a player path resolved from the bundle id and re-resolves only when MediaRemote
invalidates it, for a matching client registering or unregistering, the active player changing inside a matching
client, or the local origin re-registering; a switch of the active application between the app's client and
RemotePlayerService's is skipped for a path that carries a bundle id.

**The strings are not in the archive.** A search of every process, with `--info --debug`, for `MRCPPC`,
`Received invalidation for player path`, `MRC: Resolved player path` and `resolved = ` returns no MediaRemote line
at all (the only hits are homed's `Daemon received invalidation for <HMDXPCClientConnection …`; the search output is
`mrc-all.txt`). The archive holds no Info or Debug line from either host: 16,373 Default, 220 Error and 2,200
Activity lines. If those two messages are logged below Default, that is why.

**The closest lines the host does log** are the handler lines of section 1.3 and the request to resolve, whose
answer is redacted:

```
17:58:46.265889 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: resolvePlayerPath<5D8DF521-3D63-4E0F-A842-83D679AB5256> for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.266075 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: resolvePlayerPath<5D8DF521-3D63-4E0F-A842-83D679AB5256> returned <<private>> for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗 in 0.0002 seconds
```
So there is no `resolved =` value to read. The player is identified by the next request the host addresses. Every
resolve of the bundle path in either host, all nine:

| host | resolve requested | next request addressed to | first `playbackState` answer after |
|---|---|---|---|
| 857 | 17:57:30.548711 | ours (511), `playbackState` 17:57:30.549281 | `<Playing>` from ours (511) 17:57:30.551899 |
| 857 | 17:58:23.287780 | nothing for six seconds: no client of the bundle existed | none until the new process registered |
| 857 | 17:58:29.290724 | ours (915), `supportedCommands` 17:58:29.291182 | `<Paused>` from ours (915) 17:58:29.292825 |
| 857 | 17:58:29.853156 | ours (915), `supportedCommands` 17:58:29.853322 | `<Playing>` from ours (915) 17:58:29.853530 |
| 857 | 17:58:46.265889 | ours (915), `supportedCommands` 17:58:46.266274 | `<Paused>` from ours (915) 17:58:46.266522 |
| 1176 | 19:07:16.805812 | MusicKit's (921), `supportedCommands` 19:07:16.806103 | `<Playing>` from MusicKit's (921) 19:07:16.809258 |
| 1176 | 19:07:16.806214 | MusicKit's (921), `playbackState` 19:07:16.806249 | `<Playing>` from MusicKit's (921) 19:07:16.809258 |
| 1176 | 19:47:05.640817 | ours (915), `playbackState` 19:47:05.641422 | `<Playing>` from ours (915) 19:47:05.641673 |
| 1176 | 19:47:05.664374 | ours (915), `playbackState` 19:47:05.664704 | `<Playing>` from ours (915) 19:47:05.664986 |

**Host 1176's first resolution, 19:07:16.805, went to RemotePlayerService's player**,
by that measure: the `supportedCommands` request 291 microseconds later is addressed to
`com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921)`.

**mediaremoted's side.** Every register and unregister line for the two clients, with every `setting
activePlayerClient` and `ActiveNowPlayingPlayer changed` line for them. The archive has 42 `setting activePlayerClient`
lines (21 of them `from … to …`) and 25 `ActiveNowPlayingPlayer changed from` lines in all; the rest are CarRadio,
Prologue and the Apple TV and HomePod origins.

```
17:58:23.276084 mediaremoted[41] Default [MediaRemote] Client <MRDMediaRemoteClient 0x8000075a0e52d00, bundleIdentifier = com.colbyr.ctunes, pid = 511, entitlements=0> invalidated.
17:58:23.276168 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Removing nowPlayingClient 􀐥 com.colbyr.ctunes (511) Disc Changer for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
17:58:23.277573 mediaremoted[41] Default [MediaRemote] Removing client <MRDMediaRemoteClient 0x8000075a0e52d00, bundleIdentifier = com.colbyr.ctunes, pid = 511, entitlements=0>
17:58:25.031512 mediaremoted[41] Default [MediaRemote] Client with pid 915 opened connection.
17:58:25.031865 mediaremoted[41] Default [MediaRemote] Adding client <MRDMediaRemoteClient 0xa000075a0f26800, bundleIdentifier = com.colbyr.ctunes, pid = 915, entitlements=0>
17:58:29.288056 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Creating nowPlayingClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】
17:58:29.289113 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] Creating playerClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289185 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting activePlayerClient to <<private>>
17:58:29.289203 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ActiveNowPlayingPlayer changed from (null) to player for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.353711 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting activePlayerClient from <<private>> to <<private>>
17:58:46.205786 mediaremoted[41] Default [MediaRemote] Client with pid 921 opened connection.
17:58:46.209091 mediaremoted[41] Default [MediaRemote] Adding client <MRDMediaRemoteClient 0x7000075a0f26440, bundleIdentifier = com.apple.MediaPlayer.RemotePlayerService, pid = 921, entitlements=264241684>
17:58:46.213354 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Creating nowPlayingClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.213446 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] Creating playerClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.213479 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】 setting activePlayerClient to <<private>>
17:58:46.213485 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ActiveNowPlayingPlayer changed from (null) to com.colbyr.ctunes for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.256090 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】 setting activePlayerClient from <<private>> to <<private>>
17:58:46.256140 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ParentAppBundleIdentifier changed from (null) to com.colbyr.ctunes for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) ❯ 􀃪 com.colbyr.ctunes 】
```
Neither client was ever removed while its process lived, and neither changed its active player after the first
second of its life. So the two kinds of event the reading names happened only at 17:58:23, 17:58:29 and 17:58:46,
which is exactly where the host's handler was called:

| handler call | the reading's cause | mediaremoted line |
|---|---|---|
| 17:58:23.286 | matching client unregistering | `Removing nowPlayingClient … com.colbyr.ctunes (511)` 17:58:23.276168 |
| 17:58:29.290 | matching client registering | `Creating nowPlayingClient … com.colbyr.ctunes (915)` 17:58:29.288056 |
| 17:58:29.292 | active player changing in a matching client | `setting activePlayerClient to`, `ActiveNowPlayingPlayer changed from (null) to player` 17:58:29.289185, .289203 |
| 17:58:46.262 | active player changing in a client that matches by its parent, or that client coming to match | `setting activePlayerClient from … to …` 17:58:46.256090; `ParentAppBundleIdentifier changed` 17:58:46.256140 |
| 19:07:16.805 | none visible; the local origin registering in a host that had just connected is the only one that could fit | (no line) |
| 19:47:05.640, .645 | the local origin re-registering, on the connection's resume | `ConnectionMonitor … Running`, `Resumed connection` 19:47:05.636753, .651783 |

Two details the reading could not have had. RemotePlayerService's client registering and choosing its first player
at 17:58:46.213 called nothing: the client was still `com.apple.MediaPlayer.RemotePlayerService (921)` with no
parent, so it did not match the bundle yet. And our own client's one `setting activePlayerClient from … to …`
line, 17:58:29.353711 (the app's `setNowPlayingPlayer … because Attempting to set now playing player if possible`),
fell in a 561 ms gap when the host had no handler registered at all (`Removing` 17:58:29.292105, `Added`
17:58:29.853135), so the archive cannot show whether an active-player change in **our** client calls it.

**The prediction about switches holds.** No invalidation reached either host at any of the nine direct switches
between our client and RemotePlayerService's (section 1.5), nor at the two that went through Overcast.

## 2. What the host subscribes to and receives

### 2.1 `contentItemChange`

mediaremoted names the recipient of one kind of notification only: `Posting contentItemChange for path … to xpcClient
…`. All 1,091 such lines, by recipient and by whose player the item was on (the few `NOT Posting … NULL` lines
all name MediaRemoteUI and are left out):

| xpcClient | ours | MusicKit's |
|---|---|---|
| `com.apple.CarPlayApp-853` | 32 | 78 |
| `com.apple.CarPlayTemplateUIHost-1176` | 1 | 3 |
| `com.apple.CarPlayTemplateUIHost-857` | 21 | 0 |
| `com.apple.CarRadio-1177` | 2 | 52 |
| `com.apple.CarRadio-863` | 0 | 1 |
| `com.apple.MediaPlayer.RemotePlayerService-921` | 0 | 75 |
| `com.apple.MediaRemoteUI-1232` | 9 | 45 |
| `com.apple.MediaRemoteUI-519` | 11 | 25 |
| `com.apple.accessories.now-playing-feature-847` | 43 | 74 |
| `com.apple.assistant.assistantd-39` | 21 | 71 |
| `com.apple.cloudpaird-89` | 21 | 71 |
| `com.apple.contextstored-72` | 43 | 74 |
| `com.apple.duetexpertd-598` | 11 | 52 |
| `com.apple.mediaremoted-41` | 43 | 76 |
| `com.apple.proximitycontrold-1052` | 1 | 0 |
| `com.apple.springboard-37` | 21 | 71 |
| `com.colbyr.ctunes-511` | 1 | 0 |
| `com.colbyr.ctunes-915` | 42 | 0 |

- Host 857 was bound to ours from 17:58:29 to 18:02:51. It was sent 21 for
  ours (17:58:47.417605 to 18:02:47.014115) and **none** for
  MusicKit's, though MusicKit's player was the active, playing one for most of that time and springboard, the
  shell and MediaRemoteUI were sent its changes. **This is the forum report, confirmed.**
- Host 1176 was bound to MusicKit's from 19:07:16. It was sent 3 for MusicKit's
  (19:07:31.079706 to 19:07:45.696174) and, after it re-resolved to
  ours, 1 for ours (19:48:12.604379). **So the
  report is not a rule about RemotePlayerService**: the posts follow the resolved path a client asked its queue
  from.

```
17:58:47.464276 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.mediaremoted-41 <private>
17:58:47.464412 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.MediaPlayer.RemotePlayerService-921 <private>
17:58:47.464549 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.accessories.now-playing-feature-847 <private>
17:58:47.464704 Default 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] NOT Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.MediaRemoteUI-519 NULL
17:58:47.464754 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.cloudpaird-89 <private>
17:58:47.464865 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.springboard-37 <private>
17:58:47.464949 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.contextstored-72 <private>
17:58:47.465015 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.assistant.assistantd-39 <private>
```
```
19:07:31.079706 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to xpcClient com.apple.CarPlayTemplateUIHost-1176 <private>
19:48:12.604379 Info 41 mediaremoted: [com.apple.amp.mediaremote:NowPlaying] Posting contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 to xpcClient com.apple.CarPlayTemplateUIHost-1176 <private>
```
### 2.2 What the host reacts to

The host's own reasons for reloading its `MPCPlayerRequest`, counted from its `INVALIDATE: Middleware:` lines:

| reason | host 857 | host 1176 |
|---|---|---|
| `[Controller Invalidated]` | 6 | 3 |
| `[Item Changed]` | 44 | 10 |
| `[Playback Queue Changed]` | 31 | 9 |
| `[Playback State Changed]` | 24 | 17 |

All of them are about the player it is bound to. What mediaremoted posts when the active client changes, none of
which the host acts on (the recipient list is not logged, so whether the host is sent them is unknown):

```
18:01:06.319545 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.nowPlayingApplicationIsPlayingDidChange with <Playing>
18:01:06.319866 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.activePlayerPathDidChange because activePlayerPath changed from <【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】> to <【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】>
18:01:06.319877 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.nowPlayingActivePlayersIsPlayingDidChange with <Playing>
18:01:06.335894 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRMediaRemoteNowPlayingApplicationDidChangeNotification for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.336030 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRMediaRemoteNowPlayingApplicationClientStateDidChange for path 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀭉 〗
18:01:06.336085 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRMediaRemoteNowPlayingApplicationDisplayNameDidChangeNotification for path 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀭉 〗
18:01:06.336174 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRMediaRemoteNowPlayingPlayerDidChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.336254 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRMediaRemoteNowPlayingApplicationPlaybackStateDidChangeNotification for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.336524 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.336636 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRNowPlayingPlaybackQueueChangedNotification for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.336670 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification MRNowPlayingPlaybackQueueNowPlayingItemChangedNotification for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.336717 mediaremoted[41] Default (MediaRemote) [MediaRemote] Posted Active Now Playing Notification kMRMediaRemoteNowPlayingInfoDidChangeNotification for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
```
### 2.3 The button is drawn from the command, not from the answer

The host marks the playback state changed 8 microseconds after issuing its own command, 5 ms before the response.
15 ms after the command the button reads pause. It asks MediaRemote for no `playbackState` in between, and our
player's state in mediaremoted was `<Paused>` throughout (no line for it between 17:58:46.086 and 18:01:06.319):

```
18:00:41.444802 CarPlayTemplateUIHost[857] Default (CarPlaySupport) [com.apple.carplaysupport:General] Sending play action.
18:00:41.445682 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: Command = <Play>, SenderDevice = <iPhone>, SenderBundleIdentifier = <com.apple.CarPlayTemplateUIHost>, SenderPID = <857>, commandID = <21986FB1-B28E-4527-8AFE-BB09AE61D1E1>, remote control interface = <(null)>, appOptions = < …
18:00:41.445690 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewarePlaybackStateOperation [Playback State Changed] request: <MPCPlayerRequest: 0x7b1fc0d7c0 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
18:00:41.445729 CarPlayTemplateUIHost[857] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] INVALIDATE: Middleware: MPCMediaRemoteMiddlewarePlaybackStateOperation [Playback State Changed] request: <MPCPlayerRequest: 0x7b1fc0e120 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>
18:00:41.446487 mediaremoted[41] Default [RemoteControl] Received command from client <MRDMediaRemoteClient 0x4000075a0f26080, bundleIdentifier = com.apple.CarPlayTemplateUIHost, pid = 857, entitlements=264241666>: <MRDMutableRemoteControlCommand 0x6000075a104e7c0, command = Play, SenderDevice = <iPhone>, SenderBundleIdentifier  …
18:00:41.446889 mediaremoted[41] Default [rr] Request: sendRemoteControlCommand<21986FB1-B28E-4527-8AFE-BB09AE61D1E1> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:00:41.450423 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: Command = <Play>, SenderDevice = <iPhone>, SenderBundleIdentifier = <com.apple.CarPlayTemplateUIHost>, SenderPID = <857>, commandID = <21986FB1-B28E-4527-8AFE-BB09AE61D1E1>, remote control interface = <(null)>, appOptions =  …
18:00:41.457561 CarPlayTemplateUIHost[857] Default (CarPlaySupport) [com.apple.carplaysupport:General] Showing play button
18:00:41.460517 CarPlayTemplateUIHost[857] Default (CarPlaySupport) [com.apple.carplaysupport:General] Showing pause button
```
That Play went to our player while MusicKit's was the one playing, and the app answered it:

```
18:00:41.448812 ctunes [AppleMusic] session command play (MusicKit active=true, applicationPrimary=true systemPrimary=true)
18:00:41.449082 ctunes [AppleMusic] session claim (resume) asked=[] appState=0 → applicationPrimary=true systemPrimary=true
```
The same holds for the Pause at 18:00:54.561 (play button at .578) and the Play at 18:00:55.827 (pause button at
.845). The button follows the last command the host sent and the app accepted, not the player's state.

## 3. How the 19:07 host ended up on MusicKit's player

Before the car connected: the queue was on an Apple Music song, paused. MusicKit's player had been the phone's
active client since 18:02:06.391 and was never replaced as such, though it had been paused since 18:55:32 and the
elected player had timed out:

```
18:55:32.102770 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Playing> to <Paused>
19:00:32.813944 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <(null)> changeType=<Deferrable>, event=PlaybackTimeout, eventReason=【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 playback timeout event PlaybackChanged after <485.000000> seconds, selectionReason=was not playing sort of recently <300.711062> seconds ago
```
**19:07:14.26, the car connects and audiomxd resumes playback.** The Play comes from audiomxd, is sent as a
`nowPlayingAppStackPopEligible` command, and goes to MusicKit's player, the top of audiomxd's now-playing stack:

```
19:07:14.261901 mediaremoted[41] Default [RemoteControl] Received command from client <MRDMediaRemoteClient 0x7000075a0f25f40, bundleIdentifier = com.apple.lskdd, pid = 137, entitlements=264249858>: <MRDMutableRemoteControlCommand 0xe000075a1170fc0, command = Play, SenderDevice = <iPhone>, SenderBundleIdentifier = <com.apple.audiomxd>, SenderPID = <137>
19:07:14.263653 mediaremoted[41] Default [rr] Update: sendRemoteControlCommand<E186598F-817C-40DC-BB47-14FD504CB10E> Sending nowPlayingAppStackPopEligible command...
19:07:14.263690 mediaremoted[41] Default [rr] Request: sendRemoteControlCommand<E186598F-817C-40DC-BB47-14FD504CB10E> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
19:07:14.264330 mediaremoted[41] Default [RemoteControl] Set AVSystemController_AllowAppToInitiatePlaybackTemporarilyAttribute for command E186598F-817C-40DC-BB47-14FD504CB10E
19:07:14.355982 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Paused> to <Playing>
19:07:14.357215 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <(null)> to <<private>> changeType=<Immediate>, event=PlaybackChanged, eventReason=【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 Playback started, selectionReason=is playing
19:07:14.365679 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.nowPlayingApplicationIsPlayingDidChange with <Playing>
19:07:14.448749 ctunes [AppleMusic] status Optional(MusicKit.MusicPlayer.PlaybackStatus.paused) → playing at 152.34s / 492.4s, 858.215732375 seconds since load, entry=G9CPLsvhv::vzXMk4lIS
19:07:14.449965 ctunes [AppleMusic] resumed by someone else
19:07:14.464248 ctunes [AppleMusic] session claim (MusicKit running) asked=[] appState=2 → applicationPrimary=true systemPrimary=true
19:07:14.467817 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <YES>
19:07:14.494907 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting inferred playback state from <Paused> to <Playing>
```
**19:07:16.80, the host opens its first connection and resolves the bundle path.** The handler is added, called
at once, and added again; the next request is addressed to MusicKit's player, which answers `<Playing>`:

```
19:07:16.801354 CarPlayTemplateUIHost[1176] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] RRC <MPCPlayerRequest: 0x73cb42b660 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>: Starting automatic reloading
19:07:16.804559 CarPlayTemplateUIHost[1176] Default (MediaPlayer) [com.apple.amp.mediaplayer:Middleware] RRC <MPCPlayerRequest: 0x73cb42b8e0 label=(null) playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>>: Starting automatic reloading
19:07:16.805652 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Added PlayerPathInvalidationHandler 0x73cb44b7b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.805751 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x73cb44b7b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.805812 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: resolvePlayerPath<FD4D49DB-5A49-4550-BAEC-3185E2D32B3C> for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.805955 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Removing PlayerPathInvalidationHandler 0x73cb44b7b0 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.806199 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Added PlayerPathInvalidationHandler 0x73cb448690 for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.806214 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: resolvePlayerPath<CED8F386-F845-4AEB-AF9E-222CFF0B86CE> for 〖 􁊸 LOCL ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
19:07:16.806249 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: playbackState<0D54535E-75A2-4A2D-8938-760CE0CE3CC5> for 【 􁊸 LOCL ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
19:07:16.807136 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Request: playbackState<C5651DC5-D4AD-4D06-99F1-BBC8188BAE29> for 【 􁊸 LOCL ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
19:07:16.809105 mediaremoted[41] Default [rr] Request: relayPlaybackQueueRequest<1B8978B4-816C-45FF-83D8-B8EDF6766927 <MPCMediaRemoteController: 0x73cae126c0>  /M/L/AF/R[-1:3]> for com.apple.MediaPlayer.RemotePlayerService-921
19:07:16.809258 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<0D54535E-75A2-4A2D-8938-760CE0CE3CC5> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 in 0.0030 seconds
19:07:16.809264 CarPlayTemplateUIHost[1176] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<C5651DC5-D4AD-4D06-99F1-BBC8188BAE29> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 in 0.0021 seconds
19:07:16.809427 mediaremoted[41] Default [rr] Request: relayPlaybackQueueRequest<57D17ED6-9855-4576-929C-6B9E21139E65 <MPCMediaRemoteController: 0x73cae13340>  /M/L/AF/R[-1:3]> for com.apple.MediaPlayer.RemotePlayerService-921
19:07:16.818085 mediaremoted[41] Default [rr] Response: relayPlaybackQueueRequest<1B8978B4-816C-45FF-83D8-B8EDF6766927 <MPCMediaRemoteController: 0x73cae126c0>  /M/L/AF/R[-1:3]> returned <MRPlaybackQueue> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 in 0.0090 seconds
19:07:16.818792 mediaremoted[41] Default [rr] Response: relayPlaybackQueueRequest<57D17ED6-9855-4576-929C-6B9E21139E65 <MPCMediaRemoteController: 0x73cae13340>  /M/L/AF/R[-1:3]> returned <MRPlaybackQueue> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 in 0.0094 seconds
```
**19:07:30.97, the queue moves to a Plex track.** The active client goes to ours, the shell follows in 15 ms, the
host does not:

```
19:07:30.966376 ctunes [AppleMusic] handoff MusicKit → AVPlayer (background=false, mixable=true, session applicationPrimary=true systemPrimary=true)
19:07:30.966378 ctunes [AppleMusic] stop (handing back to AVPlayer)
19:07:30.970962 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Playing> to <Paused>
19:07:31.068451 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
19:07:31.068653 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
19:07:31.068716 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting inferred playback state from <Playing> to <Paused>
19:07:31.070246 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <<private>> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】, selectionReason=is playing
19:07:31.083674 Default 853 CarPlay: (MediaRemote) [MediaRemote] Calling PlayerPathInvalidationHandler 0x7bcb7d7270 for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
19:07:31.088806 Default 853 CarPlay: (MediaRemote) [rr] Response: playbackState<FBE20DC0-686F-4364-BB7A-428F2C9B2D63> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 in 0.0003 seconds
19:07:31.089155 ctunes [AppleMusic] session claim (queue started) asked=[] appState=0 → applicationPrimary=true systemPrimary=true
19:07:31.090865 ctunes [AppleMusic] session claim (AVPlayer running after MusicKit) asked=[] appState=0 → applicationPrimary=true systemPrimary=true
19:07:32.167411 ctunes [AppleMusic] session exclusive again on attempt 1, asked 0.362977041 seconds after the handoff, AVPlayer still playing
```
**19:07:40.24, the car's Play, Pause, Play.** All three go to MusicKit's player, which starts the Apple Music song
under the Plex track:

```
19:07:40.244281 mediaremoted[41] Default [RemoteControl] Received command from client <MRDMediaRemoteClient 0xe000075a048ef80, bundleIdentifier = com.apple.CarPlayTemplateUIHost, pid = 1176, entitlements=264241666>: <MRDMutableRemoteControlCommand 0xb000075a1170c60, command = Play, SenderDevice = <iPhone>, SenderBundleIdentifier = <com.apple.CarPlayTemplateUIHost>, SenderPID = <1176>
19:07:40.244759 mediaremoted[41] Default [rr] Request: sendRemoteControlCommand<FAEB9146-F356-4247-A43B-8BF8B9FC6FB9> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
19:07:40.926620 mediaremoted[41] Default [RemoteControl] Received command from client <MRDMediaRemoteClient 0xe000075a048ef80, bundleIdentifier = com.apple.CarPlayTemplateUIHost, pid = 1176, entitlements=264241666>: <MRDMutableRemoteControlCommand 0x6000075a11709c0, command = Pause, SenderDevice = <iPhone>, SenderBundleIdentifier = <com.apple.CarPlayTemplateUIHost>, SenderPID = <1176>
19:07:40.927183 mediaremoted[41] Default [rr] Request: sendRemoteControlCommand<53F48797-5579-43AB-ABF7-A6F6B5429BB9> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
19:07:41.054548 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Paused> to <Playing>
19:07:41.089091 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Playing> to <Paused>
19:07:41.127654 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
19:07:41.976502 mediaremoted[41] Default [RemoteControl] Received command from client <MRDMediaRemoteClient 0xe000075a048ef80, bundleIdentifier = com.apple.CarPlayTemplateUIHost, pid = 1176, entitlements=264241666>: <MRDMutableRemoteControlCommand 0x2000075a1171080, command = Play, SenderDevice = <iPhone>, SenderBundleIdentifier = <com.apple.CarPlayTemplateUIHost>, SenderPID = <1176>
19:07:41.977118 mediaremoted[41] Default [rr] Request: sendRemoteControlCommand<57DDD599-17B2-4D33-8472-07CD44E8BDDD> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
19:07:41.992862 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Paused> to <Playing>
```
## 4. Explicit and inferred state

### 4.1 The two messages

mediaremoted writes one of two lines when a player's state changes:

- explicit: `Set: 【 player 】 setting playback state from <A> to <B>`
- inferred: `Set: 【 player 】 setting inferred playback state from <A> to <B>`

Counts over the whole archive, players on this phone:

| player | explicit | inferred |
|---|---|---|
| `com.apple.CarRadio (1177)` | 0 | 1 |
| `com.apple.CarRadio (863)` | 0 | 1 |
| `com.apple.MediaPlayer.RemotePlayerService (921)` | 0 | 1 |
| `com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921)` | 44 | 30 |
| `com.colbyr.ctunes (511)` | 0 | 1 |
| `com.colbyr.ctunes (915)` | 0 | 14 |
| `me.charlick.prismbooks (1278)` | 0 | 1 |

Our player has **no explicit state line at all**. MusicKit's has both kinds: it declares its state and mediaremoted
infers one as well. Explicit state is only ever set here by Apple's own players (and by Apple TV apps on the remote
origins). MusicKit's explicit state includes `<Interrupted>` (19:07:45.591954).

Every inferred line for our player in process 915:

```
17:58:29.289276 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Unknown> to <Paused>
17:58:29.468857 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
17:58:46.086511 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
18:01:06.319038 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
18:01:25.752816 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
18:01:32.373109 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
18:01:38.044586 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
18:01:42.268773 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
18:02:06.391567 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
19:07:31.068653 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
19:07:41.127832 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
19:07:45.651661 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
19:15:34.444954 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
19:47:03.361543 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
```
Examples for MusicKit's player, explicit then inferred:

```
17:58:46.400578 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Unknown> to <Paused>
17:58:47.389701 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Paused> to <Playing>
17:58:47.427546 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting inferred playback state from <Paused> to <Playing>
18:01:05.878619 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Playing> to <Paused>
18:01:06.164891 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting inferred playback state from <Playing> to <Paused>
```
What our process does declare arrives as a rate inside the now-playing info, which mediaremoted logs but does not
turn into a playback state:

```
17:58:29.386750 ctunes[915] Default (MediaRemote) [NowPlaying] [NowPlayingInfo] Setting nowPlayingInfo with mergePolicy Replace: <private>
17:58:29.386994 ctunes[915] Default (MediaRemote) [NowPlaying] [MRNowPlayingPlayerClient] Updated Values: <private>
17:58:29.387018 ctunes[915] Default (MediaRemote) [NowPlaying] Sending contentItemChange for path 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】 <private>
17:58:29.387617 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 1.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:47.416894 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 1.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
```
At 17:58:47.416 our player's declared rate was 1.0 (the app mirrors the Apple Music song onto it) and its state
was still inferred `<Paused>`, which is exactly the "Apple Music song shown as paused" screen (section 7).

The message that carries an explicit state is not named anywhere: neither RemotePlayerService's own log nor
mediaremoted's shows a request for it, only the resulting `Set:` line. The requests that are named, in the sending
processes:

```
17:58:29.287870 ctunes[915] Default (MediaRemote) [NowPlaying] [MRNowPlaying] MRMediaRemoteSetCanBeNowPlayingForPlayer <private> set to YES
17:58:29.351361 ctunes[915] Default (MediaRemote) [NowPlaying] [MRNowPlayingSessionController] Fetched current daemon ID: (null), effective ID: (null)
17:58:29.352082 ctunes[915] Default (MediaRemote) [MediaRemote] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】 setting ActivePlayerPath to <<private>>
17:58:29.352087 ctunes[915] Default (MediaRemote) [rr] Request: setNowPlayingPlayer<296D9EE5-B30D-4083-A669-F73EC9836C21> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】 because Attempting to set now playing player if possible
17:58:46.253230 RemotePlayerService[921] Default (MediaRemote) [MediaRemote] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】 setting ActivePlayerPath to <<private>>
17:58:46.253244 RemotePlayerService[921] Default (MediaRemote) [rr] Request: setNowPlayingPlayer<E1DE7A69-BBAC-49C3-8859-4DAF5DC48C51> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】 because API Usage
17:58:46.253547 RemotePlayerService[921] Default (MediaRemote) [rr] Request: updateClientProperties<75C82ACD-6802-43AB-A591-24DEC929BB1D> for 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921)
17:58:46.314122 RemotePlayerService[921] Default (MediaRemote) [NowPlaying] [MRNowPlaying] MRMediaRemoteSetCanBeNowPlayingForPlayer <private> set to YES
```
`updateClientProperties` is requested once by RemotePlayerService (17:58:46.253547) and never by our process. It
is what sets the parent bundle on MusicKit's client, 2.6 ms later.

### 4.2 Why ours is inferred paused: the audio session

Inferred state follows `MRDMediaServerNowPlayingDataSource`, which is audiomxd's now-playing app and whether it is
playing. The handoff to MusicKit at 17:58:46: the app makes its session mixable, audiomxd rules it out as the
now-playing app in the same 100 microseconds, and 5 ms later our player is `<Paused>`:

```
17:58:46.035926 ctunes [AppleMusic] handoff → MusicKit (from AVPlayer)
17:58:46.080891 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -CMSessionMgr- MXCoreSessionSetProperty: Session 'sid:0x89031, ctunes(915), 'prim'' setting InterruptionStyle to MixWithEveryone
17:58:46.080958 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager updateNowPlayingApp:session:reasonForUpdate:]: PID 915, current nowplaying app PID 915, canBeAndAllowedToBeNowPlayingApp NO, canBeNowPlayingApp YES, allowedToBeNowPlayingApp NO reason NewInterruptionStyle
17:58:46.080975 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager resetNowPlayingApp:]: Now Playing App changed from com.colbyr.ctunes to fm.overcast.overcast because of new interruption style
17:58:46.084755 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationPID to <0>
17:58:46.084757 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <NO>
17:58:46.085341 mediaremoted[41] Default [NowPlaying] Set: 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗 setting inferredNowPlayingClient from <<private>> to <<private>>
17:58:46.085607 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsPlaying:6588 'sid:0x89031, ctunes(915), 'prim'' with [MediaPlayback/Default] [Mixable] [System Music] stopping playing to output VAD: VirtualAudioDevice_Default. Ringer switch state: Device is silenced, Session is unmuted. RoutingContextUUID=<private> NowPlayingApp:NO IsPlayingOutput:NO IsSharedAVAudioSe …
17:58:46.085650 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) Overcast ❯ 􀽍 default 】
17:58:46.086511 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
17:58:46.088690 ctunes [AppleMusic] holding our audio session active and mixable
17:58:46.092888 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 0.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
```
`canBeNowPlayingApp YES, allowedToBeNowPlayingApp NO reason NewInterruptionStyle` is the whole reason. On the way
back at 18:01:05.9 our AVPlayer starts while the session is still mixable, and audiomxd says so
(`[Mixable] … starting playing`, with no change of now-playing app). The active client returns 390 ms later, 6 ms
after the session stops being mixable:

```
18:01:05.873513 ctunes [AppleMusic] handoff MusicKit → AVPlayer (background=false, mixable=true, session applicationPrimary=true systemPrimary=true)
18:01:05.926857 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsPlaying:6588 'sid:0x89031, ctunes(915), 'prim'' with [MediaPlayback/Default] [Mixable] [System Music] starting playing to output VAD: VirtualAudi …
18:01:05.948869 ctunes [AppleMusic] session claim (AVPlayer running after MusicKit) asked=[] appState=0 → applicationPrimary=true systemPrimary=true
18:01:06.310405 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -CMSessionMgr- MXCoreSessionSetProperty: Session 'sid:0x89031, ctunes(915), 'prim'' setting InterruptionStyle to NotSet
18:01:06.310486 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager updateNowPlayingApp:session:reasonForUpdate:]: PID 915, current nowplaying app PID 921, canBeAndAllowedToBeNowPlayingApp YES, canBeNowPlayingApp YES, allowedToBeNowPlayingApp YES reason NewInterruptionStyle
18:01:06.310503 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager setIsNowPlayingApp:]: Now Playing App changed from com.apple.MediaPlayer.RemotePlayerService to com.colbyr.ctunes
18:01:06.310508 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager pushToNowPlayingAppStack:hostProcessAttributionBundleID:]: Pushing displayID='com.colbyr.ctunes' hostProcessAttributionBundleID='com.colbyr.ctunes' to NowPlayingAppStack, existing size = 3, new size = 4
18:01:06.312281 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsInterruptSession:3208 'sid:0x89031, ctunes(915), 'prim''[0x6000077738a0000] with priority [0] and category 'MediaPlayback' INTERRUPTING 'sid:0x89035, RemotePlayerServ(921), 'prim''[0xe000077738a3800] with priority [0] and category 'MediaPlayback'.
18:01:06.314797 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationPID to <915>
18:01:06.316639 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.318273 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsActive:5713 'sid:0x89035, RemotePlayerServ(921), 'prim'' with [MediaPlayback/Default] [NonMixable] [System Music] siriEndpointID: (null) going inactive NowPlayingApp:YES IsSharedAVAudioSessionInstance:YES
18:01:06.319038 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
18:01:07.043580 ctunes [AppleMusic] session exclusive again on attempt 1, asked 0.363570584 seconds after the handoff, AVPlayer still playing
```
So the notes' "active client back to ours ~0.4 s after AVPlayer started" is the app's 0.36 s wait before it asks
for a non-mixable session, not a property of the election.

MusicKit's side of the same mechanism: its audio session inherits from our pid, is non-mixable, and becomes the
now-playing app when it starts playing, attributed to our bundle:

```
17:58:46.314526 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXSystemController- -[MXSystemController applyCanBeNowPlayingApp:]: <MXSystemController: com.apple.MediaPlayer.RemotePlayerService PID=921 InheritingFrom=915 wantsVolumeChanges=NO  …
17:58:46.551777 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsActive:5713 'sid:0x89035, RemotePlayerServ(921), 'prim'' with [MediaPlayback/Default] [NonMixable] [System Music] siriEndpointID: (null) going active NowPlayingApp:YES IsSharedAVAudioSessionInstance:YES
17:58:47.408834 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager setIsNowPlayingApp:]: Now Playing App changed from fm.overcast.overcast to com.apple.MediaPlayer.RemotePlayerService
17:58:47.408838 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager pushToNowPlayingAppStack:hostProcessAttributionBundleID:]: Pushing displayID='com.apple.MediaPlayer.RemotePlayerService' hostProcessAttributionBundleID='com.colbyr.ctunes' to NowPlayingAppStack, existi …
```
### 4.3 Our player at registration

Everything mediaremoted sets on our client and player when process 915 registers. There is no audio-session-type
line and no parent-application line for it; the only `ParentAppBundleIdentifier` line in the archive is
RemotePlayerService's.

```
17:58:29.286784 mediaremoted[41] Info [RemoteSession] [MRDNowPlayingSessionServer] No active session for com.colbyr.ctunes
17:58:29.288056 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Creating nowPlayingClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】
17:58:29.288097 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】 setting effectiveBundleIdentifier to <<private>>
17:58:29.289007 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】 setting displayName to <<private>>
17:58:29.289022 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] DisplayName changed from (null) to Disc Changer for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289113 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] Creating playerClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289185 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting activePlayerClient to <<private>>
17:58:29.289203 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ActiveNowPlayingPlayer changed from (null) to player for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289276 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Unknown> to <Paused>
17:58:29.289289 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] PlaybackState changed from Unknown to Paused for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289450 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] CanBeNowPlayingPlayer changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.289578 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] CanBeNowPlaying changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.352525 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting nowPlayingItem to <<private>>
17:58:29.352535 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting nowPlayingItem from <<private>> to <<private>>
17:58:29.352615 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] Taking hasNowPlayingData transaction for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:29.353569 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting supportedCommands to <<private>>
17:58:29.353711 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting activePlayerClient from <<private>> to <<private>>
```
The audio sessions the data source ties to each pid:

```
17:58:29.467724 mediaremoted[41] Default [MediaRemote] MRDMediaServerNowPlayingDataSource pid: 915 | bundle id: com.colbyr.ctunes | session id: 561201 | consolidated info: (
19:07:14.499653 mediaremoted[41] Default [MediaRemote] MRDMediaServerNowPlayingDataSource pid: 921 | bundle id: com.apple.MediaPlayer.RemotePlayerService | session id: 561205 | consolidated info: (
```
### 4.4 `requestToBecomeSystemPrimary()` and `internalFailure`

The daemon's reason is in the log. These are the only `MRDNowPlayingSessionServer` lines in the archive:

```
17:58:29.286784 mediaremoted[41] Info [RemoteSession] [MRDNowPlayingSessionServer] No active session for com.colbyr.ctunes
17:58:29.288738 ctunes [AppleMusic] session created
17:58:29.352186 ctunes [AppleMusic] session flags: applicationPrimary=false canBecomeApplicationPrimary=true systemPrimary=false appState=0
17:58:29.361506 ctunes [AppleMusic] session flags: applicationPrimary=true canBecomeApplicationPrimary=true systemPrimary=false appState=0
17:58:29.361929 mediaremoted[41] Info [RemoteSession] [MRDNowPlayingSessionServer] Request to set active session (null) from com.colbyr.ctunes
17:58:29.369115 mediaremoted[41] Info [RemoteSession] [MRDNowPlayingSessionServer] Incoming request to set ASE to local
17:58:29.369507 mediaremoted[41] Error [RemoteSession] [MRDNowPlayingSessionServer] Rejecting set ASE to local: client is not the now-playing client (active player: (null), client: com.colbyr.ctunes)
17:58:29.373444 ctunes [AppleMusic] session claim (queue started) asked=[application, system threw internalFailure] appState=0 → applicationPrimary=true systemPrimary=false
17:58:29.476349 ctunes [AppleMusic] session flags: applicationPrimary=true canBecomeApplicationPrimary=true systemPrimary=true appState=0
```
Two things follow. The request was made 99 ms before our client became the active now-playing client
(17:58:29.468), so it was refused for asking too early, and it was never made again: the other 41 `session claim`
lines in the archive read `asked=[]`, because the session reported `systemPrimary=true` on its own 8 ms after we
became active. And "set ASE to local" reads as the active system endpoint, this phone as against an AirPlay
receiver: the flag stayed `systemPrimary=true` through every stretch where MusicKit's client was the active one
(the claim at 18:00:41.449 in section 2.3 is one). It is not a vote between two clients on the phone. That last
sentence is a reading of the names, not something a log line states.

## 5. The election, one full cycle: Plex, Apple Music, Plex

### 5.1 What decides

mediaremoted keeps three candidates per origin: `inferredNowPlayingClient`, `computedNowPlayingClient` and
`explicitNowPlayingClient`. On this phone the explicit one is never set (it is set only on the Apple TV origins).
Every `ActiveNowPlayingClient changed` on the phone, with the candidate written last before it:

| active client changed | audio data source's pid, written just before | candidate written just before | change |
|---|---|---|---|
| 17:58:23.276472 | none (the client was removed) | `inferredNowPlayingClient` 17:58:23.276441 | ours (511) |
| 17:58:29.468422 | `<915>` 17:58:29.465207 | `inferredNowPlayingClient` 17:58:29.468401 | ours (915) |
| 17:58:46.085650 | `<0>` 17:58:46.084755 | `inferredNowPlayingClient` 17:58:46.085341 | ours (915) → fm.overcast.overcast (664) |
| 17:58:47.420113 | `<921>` 17:58:47.419912 | `inferredNowPlayingClient` 17:58:47.420042 | fm.overcast.overcast (664) → MusicKit's (921) |
| 18:01:06.316639 | `<915>` 18:01:06.314797 | `inferredNowPlayingClient` 18:01:06.316359 | MusicKit's (921) → ours (915) |
| 18:01:25.752448 | `<0>` 18:01:25.752137 | `inferredNowPlayingClient` 18:01:25.752358 | ours (915) → MusicKit's (921) |
| 18:01:32.371609 | `<915>` 18:01:32.371236 | `inferredNowPlayingClient` 18:01:32.371511 | MusicKit's (921) → ours (915) |
| 18:01:38.044322 | `<0>` 18:01:38.044091 | `inferredNowPlayingClient` 18:01:38.044239 | ours (915) → MusicKit's (921) |
| 18:01:42.268312 | `<915>` 18:01:42.267689 | `inferredNowPlayingClient` 18:01:42.268202 | MusicKit's (921) → ours (915) |
| 18:02:06.391243 | `<0>` 18:02:06.390998 | `inferredNowPlayingClient` 18:02:06.391122 | ours (915) → MusicKit's (921) |
| 19:07:31.068451 | `<915>` 19:07:31.068118 | `inferredNowPlayingClient` 19:07:31.068428 | MusicKit's (921) → ours (915) |
| 19:07:41.127654 | `<921>` 19:07:41.125810 | `inferredNowPlayingClient` 19:07:41.127627 | ours (915) → MusicKit's (921) |
| 19:07:45.651250 | `<915>` 19:07:45.649876 | `inferredNowPlayingClient` 19:07:45.651126 | MusicKit's (921) → ours (915) |

The pid is audiomxd's now-playing app as mediaremoted hears it (`MRDMediaServerNowPlayingDataSource setting
nowPlayingApplicationPID`). `<0>` is "no now-playing app", which is what our session going mixable produces. With
no now-playing app the inferred client fell to Overcast once, before RemotePlayerService had a client, and to
MusicKit's client the three times after (18:01:25, 18:01:38, 18:02:06), each 130 to 230 ms before MusicKit's audio
session took over as pid 921.

`computedNowPlayingClient` is written a few ms after a player's explicit state changes (17:58:47.390998, 1.3 ms
after MusicKit's `<Playing>`) and never moved the active client by itself: at 17:58:47 the active client changed
29 ms later, on the inferred write that followed audiomxd.

`MRDElectedPlayerController` is a second, slower layer over the active client (it feeds the lock screen and Live
Activity: `handleElectedPlayerDidChange - giving runtime to MediaRemoteUI`). Its reasons, as seen:

```
17:58:29.475753 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <(null)> to <<private>> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】, selectionReason=is playing
17:58:46.090394 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <(null)> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) Overcast ❯ 􀽍 default 】, selectionReason=was not playing recently. Last played <63932281126.092010> seconds ago
17:58:47.428634 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <(null)> to <<private>> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】, selectionReason=is playing
18:01:06.320028 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <<private>> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】, selectionReason=is playing
18:01:25.754805 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <<private>> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】, selectionReason=was playing recently <19.875088> seconds ago
18:07:47.678673 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <(null)> changeType=<Deferrable>, event=PlaybackTimeout, eventReason=【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 playback timeout event PlaybackChanged after <485.000000> seconds, selectionReason=was not playing sort of recently <300.712185> seconds ago
```
`ActiveNowPlayingPlayer changed` appears only once per client, when its player is created (ours at 17:58:29.289,
MusicKit's at 17:58:46.213). It is the client's own choice of player, not part of the election between clients.

### 5.2 Plex to Apple Music, 17:58:46.035 to 17:58:47.465

Merged from the app (`ctunes`), audiomxd, mediaremoted, the host and the shell.

```
17:58:46.035926 ctunes [AppleMusic] handoff → MusicKit (from AVPlayer)
17:58:46.080891 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -CMSessionMgr- MXCoreSessionSetProperty: Session 'sid:0x89031, ctunes(915), 'prim'' setting InterruptionStyle to MixWithEveryone
17:58:46.080958 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager updateNowPlayingApp:session:reasonForUpdate:]: PID 915, current nowplaying app PID 915, canBeAndAllowedToBeNowPlayingApp NO, canBeNowPlayingApp YES, allowedToBeNowPlayingApp NO reason NewInterruptionSt …
17:58:46.080975 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager resetNowPlayingApp:]: Now Playing App changed from com.colbyr.ctunes to fm.overcast.overcast because of new interruption style
17:58:46.084755 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationPID to <0>
17:58:46.084757 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <NO>
17:58:46.085341 mediaremoted[41] Default [NowPlaying] Set: 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗 setting inferredNowPlayingClient from <<private>> to <<private>>
17:58:46.085607 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsPlaying:6588 'sid:0x89031, ctunes(915), 'prim'' with [MediaPlayback/Default] [Mixable] [System Music] stopping playing to output VAD: VirtualAudioDevice_Default. Ringer switch state: Device is silenced, Session is u …
17:58:46.085650 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) Overcast ❯ 􀽍 default 】
17:58:46.086511 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Playing> to <Paused>
17:58:46.088690 ctunes [AppleMusic] holding our audio session active and mixable
17:58:46.089200 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.activePlayerPathDidChange because activePlayerPath changed from <【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】> to <【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) ❯ 􀽍 default 】>
17:58:46.090394 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <(null)> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) Overcast ❯ 􀽍 default 】, selectionReason=was not playing recently. Last played <63932281126.092010> seconds ago
17:58:46.092888 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 0.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:46.098565 Default 853 CarPlay: (MediaRemote) [MediaRemote] Calling PlayerPathInvalidationHandler 0x7bcb78c660 for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
17:58:46.153390 CarPlayTemplateUIHost[857] Default (CarPlaySupport) [com.apple.carplaysupport:General] Showing play button
17:58:46.209091 mediaremoted[41] Default [MediaRemote] Adding client <MRDMediaRemoteClient 0x7000075a0f26440, bundleIdentifier = com.apple.MediaPlayer.RemotePlayerService, pid = 921, entitlements=264241684>
17:58:46.213354 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] Creating nowPlayingClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.213446 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] Creating playerClient for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.213485 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ActiveNowPlayingPlayer changed from (null) to com.colbyr.ctunes for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.216070 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】 setting inferred playback state from <Unknown> to <Paused>
17:58:46.256140 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] ParentAppBundleIdentifier changed from (null) to com.colbyr.ctunes for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.262135 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:MediaRemote] Calling PlayerPathInvalidationHandler 0x7b1fb227f0 for 〖 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes ❯ 􀭉 〗
17:58:46.266522 CarPlayTemplateUIHost[857] Default (MediaRemote) [com.apple.amp.mediaremote:rr] Response: playbackState<17D00FC1-4DCC-4988-9507-D53EF99883C5> returned <Paused> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 in 0.0002 seconds
17:58:46.270129 CarPlayTemplateUIHost[857] Default (CarPlaySupport) [com.apple.carplaysupport:General] Showing play button
17:58:46.314526 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXSystemController- -[MXSystemController applyCanBeNowPlayingApp:]: <MXSystemController: com.apple.MediaPlayer.RemotePlayerService PID=921 InheritingFrom=915 wantsVolumeChanges=NO hasEntitlementToEnableWombat=NO, listOfNotificationSubscriptions={
17:58:46.314548 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager updateNowPlayingApp:session:reasonForUpdate:]: PID 921, current nowplaying app PID 0, canBeAndAllowedToBeNowPlayingApp NO, canBeNowPlayingApp YES, allowedToBeNowPlayingApp NO reason NewCanBeNowPlayingA …
17:58:46.315127 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] CanBeNowPlayingPlayer changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.315171 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingClient] CanBeNowPlaying changed to true for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
17:58:46.334093 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <NO>
17:58:46.366488 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -CMSessionMgr- MXCoreSessionSetProperty: Session 'sid:0x89035, RemotePlayerServ(921), 'prim'' setting InterruptionStyle to NotSet
17:58:46.400568 ctunes [AppleMusic] status Optional(MusicKit.MusicPlayer.PlaybackStatus.stopped) → paused at 0.00s / 290.8s, 0.364244083 seconds since load, entry=714kCODtu::dtkweiCce
17:58:46.400578 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Unknown> to <Paused>
17:58:46.547975 ctunes [AppleMusic] prepared+play returned after 0.511653958 seconds
17:58:46.551777 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsActive:5713 'sid:0x89035, RemotePlayerServ(921), 'prim'' with [MediaPlayback/Default] [NonMixable] [System Music] siriEndpointID: (null) going active NowPlayingApp:YES IsSharedAVAudioSessionInstance:YES
17:58:46.575422 ctunes [AppleMusic] status nil → paused at 0.00s / 290.8s, 0.539086458 seconds since load, entry=714kCODtu::FVuBpSkPd
17:58:46.965722 Default 853 CarPlay: (MediaRemote) [rr] Response: playbackState<FA9DDECB-226B-498D-AB4B-AC9A92080EB8> returned <Paused> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) Overcast ❯ 􀽍 default 】 in 0.0003 seconds
17:58:47.389701 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Paused> to <Playing>
17:58:47.390998 mediaremoted[41] Default [NowPlaying] Set: 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗 setting computedNowPlayingClient from <<private>> to <<private>>
17:58:47.403298 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsPlaying:6588 'sid:0x89035, RemotePlayerServ(921), 'prim'' with [MediaPlayback/Default] [NonMixable] [System Music] starting playing to output VAD: VirtualAudioDevice_Default. Ringer switch state: Device is silenced, …
17:58:47.408834 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager setIsNowPlayingApp:]: Now Playing App changed from fm.overcast.overcast to com.apple.MediaPlayer.RemotePlayerService
17:58:47.408838 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager pushToNowPlayingAppStack:hostProcessAttributionBundleID:]: Pushing displayID='com.apple.MediaPlayer.RemotePlayerService' hostProcessAttributionBundleID='com.colbyr.ctunes' to NowPlayingAppStack, existi …
17:58:47.415807 ctunes [AppleMusic] status Optional(MusicKit.MusicPlayer.PlaybackStatus.paused) → playing at 0.00s / 290.8s, 1.379482208 seconds since load, entry=714kCODtu::FVuBpSkPd
17:58:47.416425 ctunes [AppleMusic] session claim (MusicKit running) asked=[] appState=0 → applicationPrimary=true systemPrimary=true
17:58:47.416894 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 1.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
17:58:47.419912 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationPID to <921>
17:58:47.419913 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <YES>
17:58:47.420042 mediaremoted[41] Default [NowPlaying] Set: 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗 setting inferredNowPlayingClient from <<private>> to <<private>>
17:58:47.420113 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) Overcast ❯ 􀽍 default 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
17:58:47.420156 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <YES>
17:58:47.427546 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting inferred playback state from <Paused> to <Playing>
17:58:47.428634 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <(null)> to <<private>> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】, selectionReason=is playing
17:58:47.428663 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.activePlayerPathDidChange because activePlayerPath changed from <【 􁊸 LOCL (iPhone) ❯ 􀐥 fm.overcast.overcast (664) ❯ 􀽍 default 】> to <【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】>
17:58:47.436043 Default 853 CarPlay: (MediaRemote) [MediaRemote] Calling PlayerPathInvalidationHandler 0x7bcb78da40 for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
17:58:47.438599 Default 853 CarPlay: (MediaRemote) [rr] Response: playbackState<2739DA96-6F24-48E2-AFE6-044D85AD1D6E> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 in 0.0009 seconds
17:58:47.464083 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 1.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
```
### 5.3 Apple Music back to Plex, 18:01:05.873 to 18:01:07.044

```
18:01:05.873513 ctunes [AppleMusic] handoff MusicKit → AVPlayer (background=false, mixable=true, session applicationPrimary=true systemPrimary=true)
18:01:05.873518 ctunes [AppleMusic] stop (handing back to AVPlayer)
18:01:05.878619 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting playback state from <Playing> to <Paused>
18:01:05.912782 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsPlaying:6588 'sid:0x89035, RemotePlayerServ(921), 'prim'' with [MediaPlayback/Default] [NonMixable] [System Music] stopping playing to output VAD: VirtualAudioDevice_Default. Ringer switch state: Device is silenced, …
18:01:05.926857 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsPlaying:6588 'sid:0x89031, ctunes(915), 'prim'' with [MediaPlayback/Default] [Mixable] [System Music] starting playing to output VAD: VirtualAudioDevice_Default. Ringer switch state: Device is silenced, Session is u …
18:01:05.947638 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 0.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:05.948869 ctunes [AppleMusic] session claim (AVPlayer running after MusicKit) asked=[] appState=0 → applicationPrimary=true systemPrimary=true
18:01:05.950174 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 1.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:05.955703 CarPlayTemplateUIHost[857] Default (CarPlaySupport) [com.apple.carplaysupport:General] Showing pause button
18:01:05.987609 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingPlayerClient] playbackRate changed to 0.000000 for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】
18:01:06.164512 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <NO>
18:01:06.164891 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 setting inferred playback state from <Playing> to <Paused>
18:01:06.310405 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -CMSessionMgr- MXCoreSessionSetProperty: Session 'sid:0x89031, ctunes(915), 'prim'' setting InterruptionStyle to NotSet
18:01:06.310486 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager updateNowPlayingApp:session:reasonForUpdate:]: PID 915, current nowplaying app PID 921, canBeAndAllowedToBeNowPlayingApp YES, canBeNowPlayingApp YES, allowedToBeNowPlayingApp YES reason NewInterruption …
18:01:06.310503 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager setIsNowPlayingApp:]: Now Playing App changed from com.apple.MediaPlayer.RemotePlayerService to com.colbyr.ctunes
18:01:06.310508 audiomxd[137] Default (MediaExperience) [com.apple.coremedia:] -MXNowPlayingAppManager- -[MXNowPlayingAppManager pushToNowPlayingAppStack:hostProcessAttributionBundleID:]: Pushing displayID='com.colbyr.ctunes' hostProcessAttributionBundleID='com.colbyr.ctunes' to NowPlayingAppStack, existing size = 3, new size =  …
18:01:06.312281 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsInterruptSession:3208 'sid:0x89031, ctunes(915), 'prim''[0x6000077738a0000] with priority [0] and category 'MediaPlayback' INTERRUPTING 'sid:0x89035, RemotePlayerServ(921), 'prim''[0xe000077738a3800] with priority [0] an …
18:01:06.314797 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationPID to <915>
18:01:06.314799 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <YES>
18:01:06.316359 mediaremoted[41] Default [NowPlaying] Set: 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗 setting inferredNowPlayingClient from <<private>> to <<private>>
18:01:06.316639 mediaremoted[41] Default [NowPlaying] [MRDNowPlayingOriginClient] ActiveNowPlayingClient changed from 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (921) Disc Changer ❯ 􀃪 com.colbyr.ctunes 】 to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】
18:01:06.316687 mediaremoted[41] Default [NowPlaying] Set: MRDMediaServerNowPlayingDataSource setting nowPlayingApplicationIsPlaying to <YES>
18:01:06.318273 audiomxd[137] Default (MediaExperience) [com.apple.mediaexperience:Session] -CMSessionMgr- cmsSetIsActive:5713 'sid:0x89035, RemotePlayerServ(921), 'prim'' with [MediaPlayback/Default] [NonMixable] [System Music] siriEndpointID: (null) going inactive NowPlayingApp:YES IsSharedAVAudioSessionInstance:YES
18:01:06.319038 mediaremoted[41] Default [NowPlaying] Set: 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 setting inferred playback state from <Paused> to <Playing>
18:01:06.319866 mediaremoted[41] Default [NowPlaying] Posting com.apple.MediaRemote.activePlayerPathDidChange because activePlayerPath changed from <【 􁊸 LOCL (iPhone) ❯ 􀐥 com.apple.MediaPlayer.RemotePlayerService (921) ❯ 􀃪 com.colbyr.ctunes 】> to <【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) ❯ 􀃪 player 】>
18:01:06.320028 mediaremoted[41] Default [MediaRemote] [MRDElectedPlayerController] ElectedPlayer changed from <<private>> to <<private>> changeType=<Immediate>, event=NowPlayingAppChanged, eventReason=NowPlayingAppChanged to 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】, selectionReason=is playing
18:01:06.327994 Default 853 CarPlay: (MediaRemote) [MediaRemote] Calling PlayerPathInvalidationHandler 0x7bcb78e910 for 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗
18:01:06.333150 Default 853 CarPlay: (MediaRemote) [rr] Response: playbackState<29C8BE0C-C120-4784-92E4-EC25FC90483C> returned <Playing> for 【 􁊸 LOCL (iPhone) ❯ 􀐥 com.colbyr.ctunes (915) Disc Changer ❯ 􀃪 player 】 in 0.0001 seconds
18:01:06.347131 mediaremoted[41] Default [NowPlaying] Set: 〖 􁊸 LOCL (iPhone) ❯ 􁐜 ❯ 􀭉 〗 setting computedNowPlayingClient from <<private>> to <<private>>
18:01:07.043580 ctunes [AppleMusic] session exclusive again on attempt 1, asked 0.363570584 seconds after the handoff, AVPlayer still playing
```
In both directions the order is the same: audiomxd changes its now-playing app, mediaremoted's data source
follows within 4 ms, `inferredNowPlayingClient` is written, the active client changes, inferred playback states are
rewritten for both players, the elected player follows, the shell's handler is called. The host's handler is not.

## 6. Who follows the active client

The shell (`CarPlay`, pid 853, alive 17:57 to 19:48) asks with `MPCPlayerPath: local active`, and its handler is on
the wholly unresolved path:

```
17:57:22.476452 Default 853 CarPlay: (MediaPlayer) [Middleware] RRC <MPCPlayerRequest: 0x7bca4381e0 label=(null) playerPath=<MPCPlayerPath: local active>>: Needs reload [request changed]
17:57:22.476467 Default 853 CarPlay: (MediaPlayer) [Middleware] RRC <MPCPlayerRequest: 0x7bca4381e0 label=(null) playerPath=<MPCPlayerPath: local active>>: Starting automatic reloading
17:57:22.492468 Default 853 CarPlay: (MediaRemote) [MediaRemote] Added PlayerPathInvalidationHandler 0x7bcb321110 for 〖 􁊸 LOCL ❯ 􁐜 ❯ 􀭉 〗
```
Where its `playbackState` requests were answered from, each change of target:

| time | player the shell asked | answer |
|---|---|---|
| 17:57:22.976672 | ours (511) | `<Paused>` |
| 17:58:29.477149 | ours (915) | `<Playing>` |
| 17:58:46.965722 | fm.overcast.overcast (664) | `<Paused>` |
| 17:58:47.438599 | MusicKit's (921) | `<Playing>` |
| 18:01:06.333150 | ours (915) | `<Playing>` |
| 18:01:25.762755 | MusicKit's (921) | `<Paused>` |
| 18:01:32.381873 | ours (915) | `<Paused>` |
| 18:01:38.835329 | MusicKit's (921) | `<Playing>` |
| 18:01:42.309009 | ours (915) | `<Playing>` |
| 18:02:06.401480 | MusicKit's (921) | `<Paused>` |
| 19:07:31.088806 | ours (915) | `<Playing>` |
| 19:07:41.136303 | MusicKit's (921) | `<Paused>` |
| 19:07:45.657324 | ours (915) | `<Paused>` |

The row at 19:07:31 is the one that matters: the shell moved to our player, `<Playing>`, while the template in
host 1176 stayed on MusicKit's and drew a play button (section 7).

Other processes whose handlers are on the any-client path and are called at the flips: `MediaRemoteUI` (519, 1232),
`MediaRemoteUIService` (1145), `Media` (863, 1177, bundle `com.apple.CarRadio`), `audioaccessoryd` (89) and
mediaremoted's own lock-screen controller. Handler calls per process over the archive:

| process | pid | calls |
|---|---|---|
| mediaremoted | 41 | 52 |
| MediaRemoteUI | 519 | 26 |
| CarPlay | 853 | 14 |
| audioaccessoryd | 89 | 13 |
| MediaRemoteUI | 1232 | 10 |
| Media | 863 | 5 |
| CarPlayTemplateUIHost | 857 | 4 |
| Media | 1177 | 4 |
| CarPlayTemplateUIHost | 1176 | 3 |
| MediaRemoteUIService | 1145 | 2 |

SpringBoard logs no MediaRemote lines of its own in this archive; it appears only as a recipient
(`xpcClient com.apple.springboard-37`), of both players' content items (section 2.1). The accessory process
`com.apple.accessories.now-playing-feature-847`, which feeds the car's own (non-CarPlay) now-playing, is sent both
players' items too.

## 7. What the template drew

The host logs its button and progress bar each time it reloads. Condensed to changes (the button line and the
progress line are the host's own words; consecutive repeats are dropped):

```
17:58:23.289 [857] Received MPRequestResponseController response without any available now playing item.
17:58:29.331 [857] Showing play button | Progress view set duration: 0.000000, with elapsed duration: 0.000000
17:58:29.873 [857] Showing pause button | Progress view set duration: 225.097000, with elapsed duration: 0.000000
17:58:46.153 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 0.000000
17:59:49.703 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 61.859707
18:00:34.222 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 151.413674
18:00:41.444 [857] Sending play action.
18:00:41.457 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 151.413674
18:00:41.460 [857] Showing pause button | Progress view set duration: 290.787000, with elapsed duration: 151.413674
18:00:50.143 [857] Showing pause button | Progress view set duration: 290.787000, with elapsed duration: 166.747818
18:00:54.561 [857] Sending pause action.
18:00:54.572 [857] Showing pause button | Progress view set duration: 290.787000, with elapsed duration: 166.747818
18:00:54.578 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 169.276708
18:00:54.624 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 169.179449
18:00:55.827 [857] Sending play action.
18:00:55.841 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 169.179449
18:00:55.845 [857] Showing pause button | Progress view set duration: 290.787000, with elapsed duration: 169.179449
18:01:05.955 [857] Showing pause button | Progress view set duration: 168.935000, with elapsed duration: 0.000000
18:01:25.773 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 0.000000
18:01:32.019 [857] Showing play button | Progress view set duration: 225.097000, with elapsed duration: 0.000000
18:01:32.406 [857] Showing pause button | Progress view set duration: 225.097000, with elapsed duration: 0.000000
18:01:38.097 [857] Showing pause button | Progress view set duration: 290.787000, with elapsed duration: 0.000000
18:01:38.106 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 0.000000
18:01:41.921 [857] Showing play button | Progress view set duration: 225.097000, with elapsed duration: 0.000000
18:01:42.296 [857] Showing pause button | Progress view set duration: 225.097000, with elapsed duration: 0.000000
18:01:46.822 [857] Showing pause button | Progress view set duration: 225.097000, with elapsed duration: 205.770048
18:01:46.872 [857] Showing pause button | Progress view set duration: 225.097000, with elapsed duration: 205.770000
18:02:06.418 [857] Showing play button | Progress view set duration: 225.097000, with elapsed duration: 205.770000
18:02:06.424 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 0.000000
18:02:11.609 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 46.357348
18:02:13.594 [857] Sending play action.
18:02:13.603 [857] Showing play button | Progress view set duration: 290.787000, with elapsed duration: 46.357348
18:02:13.607 [857] Showing pause button | Progress view set duration: 290.787000, with elapsed duration: 46.357348
18:02:47.029 [857] Showing pause button | Progress view set duration: 290.787000, with elapsed duration: 81.137738
```
Reading it against the cycle: at 17:58:46.153 the template has the Apple Music song's length (290.787 s, mirrored
onto our player by the app) and a **play** button, and it holds that for the whole time MusicKit plays the song,
its elapsed time moving only when the app rewrites it (61.9 s at 17:59:49, 151.4 s at 18:00:34). The pause button
at 18:00:41.460 is the flip of section 2.3. From 18:01:25 on the button follows our player's inferred state at
every switch: play when the active client goes to MusicKit's, pause when it comes back. So a template bound to
ours already carries the Apple Music song; what is wrong on it is the button and the progress bar, whose animation
the host logs as paused while MusicKit plays (`Progress view animation paused` at 17:58:47.460, resumed only for
instants at reloads until the Play at 18:00:41.457). Host 1176, bound to MusicKit's player:

```
19:07:31.014 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 152.340451
19:07:31.088 [1176] Showing pause button | Progress view set duration: 492.440000, with elapsed duration: 152.340451
19:07:31.107 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 152.340451
19:07:31.118 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:40.241 [1176] Sending play action.
19:07:40.254 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:40.258 [1176] Showing pause button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:40.924 [1176] Sending pause action.
19:07:40.938 [1176] Showing pause button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:40.942 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:41.085 [1176] Showing pause button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:41.100 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:41.974 [1176] Sending play action.
19:07:41.987 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:41.991 [1176] Showing pause button | Progress view set duration: 492.440000, with elapsed duration: 168.563368
19:07:42.045 [1176] Showing pause button | Progress view set duration: 492.440000, with elapsed duration: 168.599738
19:07:44.809 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 168.599738
19:07:44.853 [1176] Showing pause button | Progress view set duration: 492.440000, with elapsed duration: 168.599738
19:07:45.639 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 168.599738
19:07:45.708 [1176] Showing play button | Progress view set duration: 492.440000, with elapsed duration: 172.164574
```
From 19:07:31 a Plex track is playing from our player and the template shows the Apple Music song (492.44 s)
with a play button.

## 8. The earlier reading (`notes/apple-music.md`, lines 315 to 384)

Right:

- The template is on one player at a time and does not follow the active client.
- Our player's state is only ever inferred; MusicKit's is explicit.
- The binding moved when app process 511 was replaced by 915.
- The 19:07 template was on MusicKit's player and the car's Play at 19:07:40 went there.
- The inferred `<Paused>` window, 17:58:46.086 to 18:01:06.319.

Wrong or incomplete:

1. **"Bound once" is not how it works.** The binding is a bundle path that is re-resolved whenever the host's
   invalidation handler is called. It was called at 17:58:46.262 (stayed on ours) and at 19:47:05.640 (a controller
   on MusicKit's moved to ours, with no process replaced). Neither is in the notes.
2. **The 19:07 host was not a new process.** Pid 1176 was 23 minutes old; its mediaremoted connection was new.
3. **The active client does not come back "0.4 s after AVPlayer starts".** It comes back 6 ms after the session
   stops being mixable. AVPlayer had been audibly playing for 390 ms as a mixable session that audiomxd would not
   call the now-playing app.
4. **MusicKit's player is inferred as well as explicit** (30 inferred lines against 44 explicit).
5. **`internalFailure` has a stated cause**: `Rejecting set ASE to local: client is not the now-playing client
   (active player: (null), client: com.colbyr.ctunes)`. It was asked once, 99 ms before we were the active client,
   and never again.
6. **The 19:07 resume was audiomxd's**, a Play to the top of its now-playing stack, 2.5 s before the host
   connected. The host bound to the player that was, correctly, playing.

## 9. The facts most useful for a design

1. **The template re-resolves when a client of the bundle comes, goes or sets its active player, and when the
   host's connection resumes; never for a switch of the active client.** Seven calls, all accounted for
   (section 1.7), and they match the three causes read out of the binaries. At a re-resolve the host took the
   player that was active and playing in two cases of two, and ours when neither was. The cause an app might reach
   with public API is the active player changing inside our own client: a second `MPNowPlayingSession` made
   active, which mediaremoted would log as `setting activePlayerClient from … to …` on `com.colbyr.ctunes (915)`.
   RemotePlayerService's line of that kind at 17:58:46.256 was followed by the host's call 6 ms later. Ours at
   17:58:29.353 fell while the host had no handler registered, so the archive neither confirms nor rules it out;
   it is the first thing to test, and `Calling PlayerPathInvalidationHandler` in the host's log is the pass mark.
   The re-resolve would have to be timed for when our client is the active one, which means after the session is
   non-mixable again (fact 2).
2. **Inferred state is the audio session, and "mixable" is the switch.** `InterruptionStyle … MixWithEveryone`
   makes our session `allowedToBeNowPlayingApp NO` at once; `NotSet` makes it the now-playing app at once and
   interrupts MusicKit's. Our player reads `<Playing>` only while our own non-mixable session is playing. No
   declared rate changes that (rate 1.0 at 17:58:47.416, state `<Paused>`).
3. **Nothing is sent to a host about the other player.** `contentItemChange` goes per resolved path, and the host
   acts on no active-client notification. Metadata written to the unbound player cannot reach the template; only a
   re-resolve can.

A fourth, smaller: the host's button follows its own command for free (section 2.3), so a command the app answers
always flips the button, whatever the state.

## 10. What the archive does not contain

- **The strings from the binaries**, `MRCPPC: Received invalidation for player path` and `MRC: Resolved player
  path … resolved = …`. No process logs them here, and the hosts have no Info or Debug lines at all (section 1.7).
- **The result of any `resolvePlayerPath`.** It is `<<private>>`. Which player a resolve returned is read from the
  next request's path; the rule is inferred from three cases (section 1.6) and cannot be pinned further.
- **Which notification calls the host's handler.** The client library logs `Calling PlayerPathInvalidationHandler`
  and nothing about why. The triggers in section 1.3 are by timing, 1 to 10 ms after a mediaremoted line.
- **Recipients of anything but `contentItemChange`.** Whether the host is sent the active-player or
  playback-state notifications and ignores them, or is never sent them, cannot be told.
- **The message that sets an explicit playback state.** Only its effect is logged.
- **Any property on our player that marks it as inferred**, or any audio-session type or parent-application line
  for it.
- **Whose connection each `ConnectionMonitor` line is about.** The subject is `<private>`; the host's is matched
  by RunningBoard's state change for pid 1176 in the same 3 ms.
- **A re-resolve with the template on screen that moved it between our two players.** 17:58:46 re-resolved on
  screen and stayed; 19:47:05 moved with the app's scene down. The mechanism is the same code path
  (`[Controller Invalidated]`, then a new resolve); that it would redraw a visible template is not shown.
- **A second player under our client, an active-player change in our client with the host listening, or our client
  removed without its process dying.** None happened here.
- **audiomxd lines outside 17:58:20 to 18:01:10** were not extracted (they are in the archive); the 19:07 audio
  side is read from mediaremoted's data source lines only.
