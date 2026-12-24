# mediaremoted: playback state, election, resolution, invalidation

Read from the iOS 27.1 **simulator** `mediaremoted` (arm64, stripped, ObjC metadata kept), the simulator
`MediaRemote.framework`, `MediaPlayer.framework`, `MediaPlaybackCore.framework` and `NowPlaying.framework`
from the same runtime, and checked against the device log of the 2026-12-05 drive.

Every claim is tagged:

- **READ**: seen in the disassembly (binary and address given).
- **DEVICE**: seen in `build/car-2026-12-05.logarchive` (the spike worktree), an iPhone on iOS 27 with the car attached.
- **INFERRED**: reasoned from the two above, not seen directly.

The device daemon binary was not available. Where the simulator and the phone can differ, that is said.

Addresses: `0x1000…` are in the daemon, `0x1e1…` in the simulator dyld cache (MediaRemote, MediaPlayer).

MRPlaybackState: 0 Unknown, 1 Playing, 2 Paused, 3 Stopped, 4 Interrupted, 5 Seeking.

> **Corrections, added after the first report (details in "Follow-up 2" at the end):**
>
> 1. **Explicit playback state is refused on a device for a third-party app.** The simulator daemon has
>    the check compiled out. Lever 1 is dead on a phone; read every "no entitlement on set-playback-state"
>    below as simulator-only.
> 2. **"Flip before AVPlayer starts" is wrong.** Out of a song the active client is still
>    RemotePlayerService's in that gap, so the car would re-resolve to MusicKit's player and stay there.
>    The replacement is a **bounce** (X → Y → X) once the app's client is active.

---

## Short answers

| | Answer | Confidence |
|---|---|---|
| Q1 | An explicit state other than Unknown always beats the inferred one (High, READ + DEVICE). The setter is ungated **in the simulator only**: a device refuses it without `com.apple.mediaremote.set-playback-state`. | See Follow-up 2 |
| Q2 | On iPhone, one system-wide "now playing application PID" from the media server. Only that client's active player infers Playing; every other player infers Paused. How the PID is picked is not in these binaries. | High on the shape, none on the picker |
| Q3 | Audio session id arrives as a player property; on iPhone inference does not read it. | High (READ) |
| Q4 | Active client = the client whose pid is the data source's PID. A bundle-id path resolves to the active client when that client matches the bundle id or its parent, else the first registered match. | High (READ + DEVICE) |
| Q5 | A consumer holding a bundle-id path with no player rebinds on: a matching client registering or unregistering, **a matching client's active player changing**, origin changes, its own connection resuming. Not on a change of active client. | High (READ + DEVICE) |
| Q6 | Simulator daemon: no entitlement on set-playback-state, set-active-player, can-be-now-playing, or the app-override messages. Device: set-playback-state **is** gated; set-active-player is not (DEVICE). The rest are unverified on a device. | High for the simulator; see Follow-up 2 |
| A | Unconditional: posted whenever the client's active player pointer changes, whichever client is the system's active one. | High (READ + DEVICE) |
| B | No effect on client election, inferred state or can-be-now-playing. The player needs only to exist. One trap: the flip does not re-run inference. | High (READ) |
| C | Resolution is in the daemon. RemotePlayerService's player while it is active, the app's own active player when the app is. | High (READ + DEVICE) |

---

## Q1. Explicit against inferred playback state

### The effective state (READ, daemon)

`-[MRDNowPlayingPlayerClient _onQueue_playbackState]` @0x10002dfd0

```
state = _playerPlaybackState            // explicit, ivar 0x38
if (state.playbackState == 0)           // Unknown
    state = _inferredPlayerPlaybackState    // ivar 0x40
if (state.playbackState == 0)
    derive from the content item's playbackRate:
        no rate -> Unknown, rate ~ 0 -> Paused, else Playing
```

An explicit state that is not Unknown wins, always. There is no timestamp comparison between the two and
no check of which client is active.

### The explicit setter (READ, daemon)

`-[MRDNowPlayingPlayerClient updatePlaybackState:date:]` @0x10002d804, block @0x10002d890

```
if ([explicit playbackState] == new) return;      // same value: nothing logged, nothing posted
pushState
log default, MRLogForCategory(1):
    "Set: %{public}@ setting %{public}@ from <%@> to <%@>"      label @"playback state"
    "Set: %{public}@ setting %{public}@ to <%@>"                 (first set)
store; popState   -> "[MRDNowPlayingPlayerClient] PlaybackState changed from … to …"
```

Its only caller is `-[MRDNowPlayingServer _handleSetPlaybackStateMessage:fromClient:]` @0x1000d1e2c:

```
res = [self queryPlayerPathForXPCMessage:msg fromClient:client]
if (![res nowPlayingClient])
    log "Unable to set playback state. No now playing client found for %@"
else
    [[res playerClient] updatePlaybackState: xpc_uint64(msg, "MRXPC_PLAYBACK_STATE_KEY")
                                       date: (MRXPC_TIMESTAMP > 0 ? date : nil)]
```

**No entitlement check** (READ). A nil `playerClient` is a silent no-op. `queryPlayerPath:forClient:`
@0x1000cd100 is `resolvePlayerPath:fromClient:` then `queryExistingPlayerPath:` then
`_validateResult:forClient:`, and `isAllowedAccessToDataFromPlayerPath:` @0x10013d958 lets a caller at its own pid.

### The inferred setter (READ, daemon)

`-[MRDNowPlayingPlayerClient setInferredPlaybackState:]` @0x10002d4ec, label `@"inferred playback state"`,
called only from `-[MRDNowPlayingOriginClient _onQueue_reloadInferredStateFromDataSource:reason:]` @0x1000a159c.

`-[MRDNowPlayingOriginClient _onQueue_calculateInferredPlaybackStateForPlayer:]` @0x1000a2670

```
if (supportMultiplayerHost)                          // audio accessory only
    session = [ds nowPlayingSessions][@(player.audioSessionID)]
    return session.isPlaying ? Playing : Paused
else if (supportNowPlayingPIP && player.mxSessionIDs.count)   // Apple TV only
    …
else                                                 // iPhone
    if ([[self inferredNowPlayingClient] activePlayerClient] != playerClient) return Paused
    return [self _stateFromDataSource:ds]
```

The flags (READ, MediaRemote.framework): `supportMultiplayerHost` is
`MSVDeviceIsAudioAccessory() && os_feature_enabled(MediaRemote, multiplayer)`; `computeNowPlayingApplication`
tail-calls it; `supportNowPlayingPIP` is `MSVDeviceIsAppleTV()`. All false on an iPhone, so the third branch
is the phone's (INFERRED: the device daemon was not read, but the device log below fits it exactly).

This is the line in the bug report: with MusicKit playing, the inferred client is RemotePlayerService's, our
player is not its active player, so ours is set `from <Playing> to <Paused>`.

### Device confirmation of the precedence

- **DEVICE** 17:58:47.389: MusicKit's player gets `setting playback state from <Paused> to <Playing>`, then
  `[MRDNowPlayingPlayerClient] PlaybackState changed from Paused to Playing` and `isPlaying changed to true`,
  **38 ms before** its inferred state turned Playing (17:58:47.427). The explicit value took effect on its own.
- **DEVICE**: our `player` only ever gets `setting inferred playback state` lines. The app never sent an
  explicit state on that drive.

### Why the app never sent one (READ)

- **`NowPlaying.framework` (`MediaSession`) imports no set-playback-state function.** Its MediaRemote imports
  are `MRMediaRemoteSetNowPlayingInfoForPlayer`, `SetCanBeNowPlayingForPlayer`,
  `SetNowPlayingPlayerIfPossible`, `CanBecomeActivePlayer`, `RemovePlayer`, `AddCommandHandlerForPlayer`,
  `SetSupportedCommandsForPlayer` and the `MRNowPlayingSession*` family. `.playing(rate:)` writes the rate
  into the info dictionary and nothing else, which is the device's "playbackRate changed to 1.000000 and
  nothing more".
- **`-[MPNowPlayingInfoCenter setPlaybackState:]` @0x1e1ad089c does send.** On `_accessQueue`:
  `if (_invalidated /*0x128*/) return; if (_playbackState /*0x90*/ == new) return; _playbackState = new;`
  map MP to MR (1→1, 2→2, 3→3, 4→4, 1000→5, else 0), then on the service queue
  `MRMediaRemoteSetPlaybackStateForPlayer(self->_playerPath /*0x140*/, state, NULL, NULL)`. **No platform
  gate in the iOS build.**
- `_MRMediaRemoteSetPlaybackStateForPlayerWithTimestamp` @0x1e1bff0f8 updates the local player client and
  calls `_MRMediaRemoteServiceSetPlaybackState` @0x1e1c43a88 (the XPC message above). No gate. It is also
  re-sent by `-[MRNowPlayingPlayerClient restoreNowPlayingClientState]`.
- RemotePlayerService's own explicit states come through the same public class:
  `-[_MPCMediaRemotePublisher engine:didChangeToState:]` and `engine:didChangeToItem:` call
  `setPlaybackState:` on an info center from `infoCenterForPlayerID:`; MediaPlaybackCore does not import the
  MediaRemote function itself.
- **DEVICE**: daemon entitlement masks. RemotePlayerService 264241684 = 0x0fc00214; the app `entitlements=0`;
  CarPlayTemplateUIHost 0x0fc00202. None of RemotePlayerService's bits is consulted by the set-playback-state
  handler (READ, simulator daemon).

### Unresolved: the 2026-11-22 note

`notes/apple-music.md` says setting `MPNowPlayingInfoCenter.playbackState = .playing` on the phone produced
no daemon line. The binaries say it should send and be honoured. That experiment's code was never committed,
so how it was set is unknown. Things that would give "no line" without contradicting the read (INFERRED):

- the value was the same as the info center's cached one (`_playbackState == new` returns early), e.g. set
  to `.playing` when it was already `.playing`;
- the daemon's own early return for an unchanged value;
- the line was there under `Set: … setting playback state …` and the search was for something else;
- the device daemon differs from the simulator's (cannot be ruled out here).

**This needs one re-test, and it is the highest-value experiment left.** Toggle the value
(`.paused` then `.playing`) on the default center or an `MPNowPlayingSession`'s center and look for
`Set: … setting playback state …` and `[MRDNowPlayingPlayerClient] PlaybackState changed from Paused to Playing`.
The simulator is a Mac-only bench for it: a third party's inferred state there is always Paused, so an
explicit Playing is unambiguous.

It sets the state of the info center's own player (`default`, or an `MPNowPlayingSession`'s), not of a
`MediaSession` player.

---

## Q2. What feeds inference

- The simulator binary has only `MRDiOSSimulatorNowPlayingDataSource`. The device class,
  `MRDMediaServerNowPlayingDataSource`, is not in it. **Missing: the device `mediaremoted` and
  MediaExperience (`audiomxd`)**, where the now-playing PID is chosen.
- **DEVICE**: `MRDMediaServerNowPlayingDataSource` logs `setting nowPlayingApplicationPID to <N>`,
  `…IsPlaying to <YES/NO>`, `…DisplayID`, `nowPlayingApplications`, per-session lines
  `pid: 921 | bundle id: com.apple.MediaPlayer.RemotePlayerService | session id: 561205`, and
  `skipping update with no now playing applications | cached audio format content info: {561201 = … pid: 915 | bundleID: <app>}`.
- **DEVICE**, the handoff: 17:58:46.084 PID→0, IsPlaying→NO. 17:58:47.419 PID→921, IsPlaying→YES. 921 is
  RemotePlayerService's own pid, not the host app's.
- So on an iPhone one system-wide now-playing PID drives inference. Only the active player of the client at
  that pid infers Playing; every other player on the phone infers Paused (READ for the rule, DEVICE for the feed).
- Not settled: whether a second, silent or mixable audio session in the app could move that PID. Nothing
  here says so, and the feed reports one PID.

---

## Q3. Audio session association

- (READ) `MRMediaRemoteSetAVAudioSessionOpaqueSessionIDForPlayer` @0x1e1bfc390: `[player setAudioSessionID:]`
  then `MRMediaRemoteUpdatePlayerProperties`. Called by `-[MPNowPlayingSession updateAudioSession:]`
  @0x1e1ac2afc. `mxSessionIDs` come through `MRMediaRemoteSetMXSessionIDForPlayer`
  (`-[MPNowPlayingSession updateMediaExperienceIDs]`, KVO on each AVPlayer).
- (READ) Daemon handlers `_handleSetPlayerPropertiesMessage:` @0x1000d1a74 and
  `_handleUpdatePlayerPropertiesMessage:` @0x1000d1bb0; the resulting `kMRMediaRemotePlayerStateDidChange`
  reaches `-[MRDNowPlayingOriginClient _handlePlayerPropertiesDidChange:]` @0x1000a1b08, which re-runs the
  inferred reload.
- (READ) On an iPhone the audio session id is **not read by inference** (third branch above). A player with
  no audio session id is treated the same as one with: Paused unless it is the inferred client's active player.
- `NSStringFromMRPlayerAudioSessionType` names values 1 and 2; the strings were not read.

---

## Q4. Election between two clients of one app

### The active client (READ, daemon)

`-[MRDNowPlayingOriginClient _onQueue_calculateActiveNowPlayingClient]` @0x1000a1ff4

```
if (_overrideClient) return existingNowPlayingClientForPid:[_overrideClient pid]
c = _explicitNowPlayingClient
    ?: ((_computedNowPlayingClient && computeNowPlayingApplication) ? computed : _inferredNowPlayingClient)
if (_activity && timeSincePlaying > mediaRecentlyPlayedInterval)
    c = the client of _activity.creatorProcessID
```

`_onQueue_calculateInferredNowPlayingClient` @0x1000a23b0 (non-PIP):
`existingNowPlayingClientForClient: MRClient(pid: [ds nowPlayingApplicationPID], bundle: [ds nowPlayingApplicationDisplayID])`.

The computed client (`_onQueue_calculateComputedNowPlayingClient` @0x1000a212c) is kept up to date but
unused on an iPhone. `_explicitNowPlayingClient` is set only by a message gated on
`com.apple.mediaremote.set-now-playing-app`.

**DEVICE**: `ActiveNowPlayingClient changed` followed the data source PID exactly: app → Overcast at
17:58:46.085 (PID went 0), → `RemotePlayerService/<app>` at 17:58:47.420. It did not follow MusicKit's
explicit Playing at .389.

`-[MRDElectedPlayerController _onSyncSelf_calculateElectedPlayerForOriginClient:event:reason:]` @0x100100740
takes the active client's active player. Reasons: `"is playing"`, `"SiriIntent"`,
`"was playing recently <%lf> seconds ago"`, `"was not playing recently. Last played <%lf> seconds ago"`,
`"%@ is not foregrounded and does not support background audio"`, `"%@ has no activeNowPlayingClient"`,
`"%@ has no activePlayer"`.

### Resolution of a bundle-id path (READ, daemon). This is also follow-up C.

`-[MRDNowPlayingServer _handleResolvePlayerPath:fromClient:]` @0x1000d25f8 →
`resolveExistingPlayerPath:` @0x1000cd9a0 → `onQueue_resolveExistingPlayerPath:` @0x1000cdacc. Debug log:
`"%{public}@ is requesting to resolve playerPath %{public}@ -> %{public}@"`.

```
client = path.client ?: the active client's
npc    = [originClient existingNowPlayingClientForClient: client]
player = path.player ?: [[npc activePlayerClient] player]
```

`-[MRDNowPlayingOriginClient existingNowPlayingClientForClient:]` @0x1000a01f4, block @0x1000a02e8

```
if ([[[self activeNowPlayingClient] client] isEqual: client])
    return the active client
for (npc in _nowPlayingClients)            // registration order
    if ([[npc client] isEqual: client]) return npc
return nil
```

`-[MRClient isEqual:]` (READ, MediaRemote.framework): pid equality when both pids are ≥ 1; otherwise the
bundle id against the other's `bundleIdentifierHierarchy`, which includes `parentApplicationBundleIdentifier`.
The car asks with pid 0, so the bundle id decides, and **RemotePlayerService's client with parent `<app>`
is equal to `<app>`**.

So a path of {local origin, client `<app>` pid 0, no player} resolves to:

| System's active client | Resolves to |
|---|---|
| `RemotePlayerService/<app>` | RemotePlayerService's client, its active player (MusicKit's) |
| `<app>` | the app's client, **its active player** |
| anything else (another app, none) | the first registered client that matches: whichever of the two registered first, its active player |

**DEVICE**, all three rows:

- 19:07:16.805: a new template host (pid 1176) resolved `〖 LOCL ❯ <app> ❯ (no player) 〗` to
  `【 RemotePlayerService/<app> (921) ❯ <app> 】` while that was the active client (the active client moved to
  the app only at 19:07:31.068).
- 19:47:05.640: the same host re-resolved to `【 <app> (915) ❯ player 】` with the app's client active
  (since 19:07:45.651).
- 17:58:46.265: re-resolved while Overcast was active → the app's client, which had registered first.

The third row has an edge: the app's process replaced while a RemotePlayerService process lives on puts
RemotePlayerService's client first in the list (INFERRED from the registration-order loop).

### What `parentApplicationBundleIdentifier` does

It makes RemotePlayerService's client answer to the app's bundle id, for resolution and for invalidation
(Q5). **DEVICE**: the client is created without it
(`Creating nowPlayingClient for … RemotePlayerService (921) ❯ <app>` at 17:58:46.213) and gets
`ParentAppBundleIdentifier changed from (null) to <app>` 43 ms later (.256).

---

## Q5. What makes a consumer rebind

### How the car binds (DEVICE)

CarPlayTemplateUIHost issues `MPCPlayerRequest … playerPath=<MPCPlayerPath: bundleID=<app>>`, logs
`Added PlayerPathInvalidationHandler … for 〖 LOCL ❯ <app> ❯ (no player) 〗`, sends
`Request: resolvePlayerPath<…> for 〖 LOCL ❯ <app> ❯ 〗`, then works on the resolved
`【 … <app> (915) ❯ player 】` until the handler fires.

### The rules (READ, `MRNotificationServiceClient`, MediaRemote.framework, running in the consumer)

| Notification | Handler | Invalidates a handler path when |
|---|---|---|
| ActiveApplicationDidChange | `_processActiveApplicationInvalidationHandlersForNotification:` @0x1e1d2fdbc | unresolved, and no client, or a client with no bundle id and pid 0. **A bundle-id path is skipped.** |
| ActivePlayerDidChange | `_processActivePlayerInvalidationHandlersForNotification:` @0x1e1d2ffec, block @0x1e1d30198 | not resolved, origin matches, `[notificationClient isEqual: hp.client ?: default]`, and `hp.player == nil` |
| ApplicationDidRegister / DidUnregister | @0x1e1d304d8 | origin matches and `[notificationClient isEqual: hp.client]` |
| PlayerDidRegister / DidUnregister | @0x1e1d30774 | origin and client match and `[notificationPlayer isEqual: hp.player]`. **A path with no player is not invalidated.** |
| origin register / unregister / active origin, connection invalidation | | always for that origin |

A notification carrying `_MRMediaRemoteIsImplicitNowPlayingNotificationUserInfoKey = YES` is skipped by the
first two (READ @0x1e1d30048). That key is set by the consumer-side re-posts (`_postDefault…Notifications`),
not by the daemon (READ: the daemon's one reference to it is `-[MRDNowPlayingOriginClient _shouldHandleNotification:]`,
which also ignores such copies), so the daemon's own post is acted on.

### Device record of every invalidation on the drive

| Time | Cause | Re-resolved to |
|---|---|---|
| 17:58:23.286 | the app's process replaced (511 → 915): client unregistered and registered | the app's |
| 17:58:29.290/.292 | (not traced) | the app's |
| **17:58:46.262** | 6 ms after RemotePlayerService's client got its parent bundle id (.256): an ActivePlayerDidChange for a **non-active** client (Overcast was active) | the app's (first registered) |
| 17:58:47.420 | active client became RemotePlayerService/`<app>` | **no invalidation**; the car stayed on the app's paused player through the song |
| 19:07:16.805 | a new template host | MusicKit's player |
| 19:07:31, :41, :45 | active client flipped app ↔ RemotePlayerService three times | **no invalidation**; the car stayed on MusicKit's player for 40 minutes |
| 19:47:05.640/.645 | the host's connection resumed after 124.7 s suspended (`[ConnectionMonitor] Resumed connection`) | the app's |

Both symptoms in the bug report are one mechanism: the car binds once and nothing a handoff does invalidates it.

### What removes a player or client (READ, daemon)

- `_handleRemoveNowPlayingClientMessage:` @0x1000d2ec0; `_handleRemoveNowPlayingPlayerMessage:` @0x1000d3398
  → `removePlayerClientForPlayer:` @0x1000dfeb4.
- XPC disconnect → `clearNowPlayingClientForXPCClient:` @0x1000ce630 → `_onQueue_removeNowPlayingClient:`
  @0x1000a06e0, log `"[MRDNowPlayingOriginClient] Removing nowPlayingClient %{public}@ for %{public}@"`.
- `-[MRDNowPlayingClient _onQueue_removePlayerClientForPlayer:]` @0x1000dff3c posts PlayerDidUnregister and
  drops the player from the list; it does **not** change the active player itself. The app-side framework
  does that next: `removePlayer:` runs `reevaluateActivePlayerWithReason:` and sends a set-active-player.
- Public triggers of `MRMediaRemoteRemovePlayer`: `-[MPNowPlayingSession invalidate]` @0x1e1ac23ac,
  `-[MPNowPlayingInfoCenter dealloc]`, `-[MPRemoteCommandCenter _locked_stopMediaRemoteSync]`, and
  NowPlaying.framework.
- A client goes only with its process or an explicit remove-client message. MusicKit's client lives as long
  as its RemotePlayerService process (DEVICE).

---

## Q6. Entitlements

`-[MRDMediaRemoteClient isEntitledFor:]` @0x10013d3a4; the mask is built in `initWithConnection:queue:` @0x10013b71c (READ):

| Bit | Entitlement |
|---|---|
| 0x2 | `com.apple.mediaremote.send-commands` |
| 0x10 | `com.apple.mediaremote.request-bless` |
| 0x20 | `com.apple.mediaremote.set-now-playing-app`, or `supportMultiplayerHost` |
| 0x80 | `com.apple.mediaremote.waking-now-playing-notifications` |
| 0x100 | `com.apple.mediaremote.set-default-supported-commands` |
| 0x200 | `com.apple.mediaremote.now-playing-read-access` |
| 0x600 | `com.apple.mediaremote.full-now-playing-read-access` |
| 0x40 | never set in this build |

**No entitlement check** in (READ): set-playback-state (@0x1000d1e2c), set-now-playing-player (@0x1000d316c),
set-can-be-now-playing for an app or a player, `_handleSetNowPlayingAppOverrideMessage:` @0x1000d05f4
(log `"Client %{public}@ requesting to %{public}@ itself as now playing app override"`),
`_handleSetOverriddenNowPlayingAppMessage:` @0x1000d086c.

`_handleSetNowPlayingClientMessage:` @0x1000d2b78 requires 0x20.

`com.apple.mediaremote.set-playback-state` appears only in the daemon's own entitlements blob, never in a check.

The publisher-side `resolvePlayerPath:fromClient:useDefaultPlayerIfNoneSpecified:` @0x1000cd4c0 forces a
client back to its own pid and bundle unless it has 0x40, so an app can only ever write to its own client.

The override messages are ungated here but their wrappers (`MRMediaRemoteSetNowPlayingApplicationOverrideEnabled`,
`MRMediaRemoteSetOverriddenNowPlayingApplication`) are private API: not shippable.

---

## A. Is the active-player-changed notification conditional?

**No. It is posted whenever the client's active player actually changes, whichever client is the system's active one.**

Handler (READ): `-[MRDNowPlayingServer _handleSetNowPlayingPlayerMessage:fromClient:]` @0x1000d316c

```
path     = MRCreatePlayerPathFromXPCMessage(msg)
resolved = [self resolvePlayerPath:path fromClient:client useDefaultPlayerIfNoneSpecified:NO]
res      = [self queryExistingPlayerPath:resolved]
[[res nowPlayingClient] setActivePlayerClient:[res playerClient]]
reply an error only if (path.player != nil && playerClient == nil) || nowPlayingClient == nil
```

No entitlement, no "is this the active client" test.

`-[MRDNowPlayingClient _onQueue_setActivePlayerClient:]` @0x1000ded5c: pushState; log
`"Set: %{public}@ setting %{public}@ from <%@> to <%@>"` with label `@"activePlayerClient"` (this is the
`setting activePlayerClient from` line; it is logged with no equality check); `setNowPlayingPlayerClient:`; popState.

`-[MRDNowPlayingClient _onQueue_popState]` @0x1000e0270: **the one condition**

```
if (pushedActivePlayer != [self _onQueue_activePlayerClient]) {        // pointer inequality
    log "[MRDNowPlayingClient] ActiveNowPlayingPlayer changed from %{public}@ to %{public}@ for %{public}@"
    [delegate nowPlayingClient:self activePlayerDidChangeFromPlayerClient:old toPlayerClient:new]
}
```

`-[MRDNowPlayingServer nowPlayingClient:activePlayerDidChangeFromPlayerClient:toPlayerClient:]` @0x1000d66cc →
`postActivePlayerDidChangeForPlayerPath:withPlaybackState:handler:` @0x1000d8c5c (name
`_MRMediaRemoteActivePlayerDidChange`, userInfo = player path + playback state) →
`postClientNowPlayingNotificationNamed:userInfo:predicate:` @0x1000d7e08, whose only filter is per receiving
process: `[receiver isAllowedAccessToDataFromPlayerPath:]` (the template host has
`now-playing-read-access`, DEVICE mask 0x0fc00202).

The same delegate is also called from `_onQueue_broadcastClientStateDidChange:previousClient:significantChange:`
@0x1000e0934 when a client's identity changes significantly (parent bundle id, bundle hierarchy).

**DEVICE**: 17:58:46.256, the daemon logs `setting activePlayerClient from … to …` and
`ParentAppBundleIdentifier changed` for RemotePlayerService's client **while Overcast was the system's active
client**; the car's `PlayerPathInvalidationHandler` fired at .262 and it re-resolved at .265. A non-active
client's notification reached the car and was acted on.

App side (READ, MediaRemote.framework):

- `MRMediaRemoteSetNowPlayingPlayer` @0x1e1bfb950 → `-[MRNowPlayingClient updateActivePlayerPath:completion:]`
  (clears `_useMediaRemoteActivePlayerHeuristic`, ivar 0x48) → `setActivePlayerPath:reason:completion:`
  @0x1e1df3384: **a no-op if the player equals the cached active one**, else the XPC message.
- `MRMediaRemoteSetNowPlayingPlayerIfPossible` @0x1e1bfbaf0 → `requestActiveForPlayerPath:completion:`
  @0x1e1df311c: stamps that player's `activeRequestedDate = now`, then
  `reevaluateActivePlayerWithReason:completion:` @0x1e1df39a0 (only while the heuristic flag is on):
  candidates are the non-default players with a request date, newest first; the first that passes a
  picture-in-picture/foreground predicate, else the first candidate, else the default player; then
  `setActivePlayerPath:`. The same re-evaluation runs when a player is created or removed and on
  foreground/background.
- Public callers: `-[MPNowPlayingSession becomeActiveIfPossibleWithCompletion:]` @0x1e1ac2c88 →
  `-[MPNowPlayingInfoCenter _becomeActiveIfPossibleWithCompletion:]` → `…SetNowPlayingPlayerIfPossible`.
  NowPlaying.framework imports the same function (its public spelling was not read).

So `sessionB.becomeActiveIfPossible()` on a second `MPNowPlayingSession` makes B the newest request, B is
chosen, the daemon gets a set-active-player, and the notification goes out.

---

## B. Side effects of the flip, and what the second player needs

### Side effects (READ, daemon)

`kMRMediaRemoteActivePlayerDidChange` is observed by `-[MRDNowPlayingOriginClient _handleActivePlayerDidChange:]`
@0x1000a1cc0 (mapping read from `_registerCallbacks` @0x1000a37d4). It does one thing:
`_onQueue_reevaluateStateWithReason:@"ActivePlayerDidChange"` @0x1000a2be4, which

1. recomputes the active client with `_onQueue_calculateActiveNowPlayingClient`. None of its inputs
   (override, explicit, inferred = data source PID, activity) reads any client's active player. **A flip
   cannot move the election**, toward the app or away from it. It cannot pull the election back from
   RemotePlayerService while MusicKit plays.
2. recomputes `ActiveNowPlayingPlayersClients` (the active client's active player, plus PIP players). That
   changes only if the app's client is the active one.

It does **not**:

- **reload inferred state.** Callers of `_onQueue_reloadInferredStateFromDataSource:reason:` (complete list,
  READ by cross-reference): `setNowPlayingDataSource:`, the four `nowPlayingDataSource…DidChange:`
  callbacks, `_handlePlayerPropertiesDidChange:`, `_handlePlayerDidRegister:`, `_onQueue_addNowPlayingClient:`.
  ActivePlayerDidChange is not among them.
- touch explicit playback state (per player, set only by its own message).
- touch can-be-now-playing: `_reevaluateCanBeNowPlaying` @0x1000df01c is called only from
  `setPerPlayerCanBeNowPlaying:`, `setCanBeNowPlaying:` and `handleCanBeNowPlayingPlayerDidChange:`.

**The trap that follows from the first bullet**: a flip made while the app's client is the inferred one
(AVPlayer already playing) leaves the new active player with its old inferred Paused, and the old one with
Playing, until the next reload (the data source's next play/pause or app change, a player registering, a
player-properties update).

~~So on the way back from MusicKit, flip before AVPlayer starts, or give the new player an explicit state.~~
**Both halves of that were wrong**: in that gap the active client is still RemotePlayerService's, and an
explicit state is refused on a device. Use the bounce in Follow-up 2, which ends on the player whose stored
state is already Playing.

### What the second player needs

- Daemon (READ): only that its player client exists (`queryExistingPlayerPath:` returns one). No check of
  command handlers, now-playing info, audio session id or `canBeNowPlayingPlayer` in the handler or in
  `_onQueue_setActivePlayerClient:`. A player client is made the first time the app sends anything for that
  player path (`-[MRDNowPlayingClient _onQueue_playerClientForPlayer:]` @0x1000df9ac creates on demand).
- App side (READ): `MRMediaRemoteCanBecomeActivePlayer` @0x1e1bfbec8

  ```
  if (client.playerClients.count < 2) return YES
  if (player is the default player)   return NO
  if (!player.isPictureInPictureEnabled) return YES
  return client.playerClients.count == 2
  ```

  A non-default player with no picture-in-picture can always become active.
- `-[MPNowPlayingSession initWithPlayers:]` @0x1e1ac1d20 asserts a non-empty array of AVPlayers, names the
  player with a fresh UUID, and observes each AVPlayer's MX session id. Whether one AVPlayer may sit in two
  sessions was not read.

What the car shows from a player with no info or commands is a separate matter: both players should carry
the same now-playing info and command handlers.

---

## C. What re-resolution returns

Answered under Q4. In one line: resolution is **daemon-side** (`onQueue_resolveExistingPlayerPath:` +
`existingNowPlayingClientForClient:`), it returns RemotePlayerService's active player while
`RemotePlayerService/<app>` is the system's active client and the app's own active player once the app's
client is active again, and both halves are on the device log (19:07:16.805 and 19:47:05.640).

The publishing process has a local shortcut (`localResolvedPlayerPathFromPlayerPath:`, used by
`MPNowPlayingSession`'s init); a consumer such as the template host asks the daemon.

---

## Levers, ranked (public API only)

**Superseded by Follow-up 2**: lever 1 below works in the simulator only, and lever 2's timing out of a
song is replaced by the bounce. The order on a device is: the bounce, then nothing else here.

### 1. Explicit playback state on the player the car is bound to (simulator only)

`MPNowPlayingInfoCenter.playbackState = .playing / .paused` on a MediaPlayer-published player (the default
center, or an `MPNowPlayingSession`'s `nowPlayingInfoCenter`). The daemon takes an explicit state over the
inferred one with no entitlement (READ), and MusicKit's own player does exactly this on the phone (DEVICE).

- The car stays on the app's player for the whole mixed queue: the app publishes the Apple Music song's
  title and art itself and forwards the remote commands to MusicKit. No rebinding to get right.
- `MediaSession` cannot do it: the app has to publish through MediaPlayer's classes for this player.
- Once set, the explicit value rules that player until it is set to `.unknown` (0 falls through to
  inference), so the app keeps it true on every play, pause and stall.
- The value must change to be sent.
- **Contradicted by the 2026-11-22 note. Re-test first**, in the simulator and then on the phone.
- Only covers the case where the car bound to the app's player. A host that starts during an Apple Music
  song binds to MusicKit's player (19:07:16); that one is correct while the song plays and wrong after, so
  it wants lever 2 as well.

### 2. Make the car re-resolve at each handoff by flipping the app's active player

Two `MPNowPlayingSession`s (or two NowPlaying sessions), same info and commands on both;
`becomeActiveIfPossible()` on the other one after each handoff. The daemon posts ActivePlayerDidChange for
the app's client whatever is active (A), the car's bundle-id handler matches it (Q5), and the daemon then
resolves to MusicKit's player during a song and the app's after (C).

- Timing into a song: the flip must land **after** the active client has moved to RemotePlayerService,
  which was 30 ms after MusicKit's explicit Playing and 1.3 s after AVPlayer stopped (DEVICE). The app
  cannot observe that with public API; wait for MusicKit to report playing, then a few hundred ms. A second
  flip a second later is cheap insurance: every flip is another re-resolve.
- Timing out of a song: flip in the gap before AVPlayer starts (see B's trap), or after, with lever 1 on the
  new player.
- During the song the car is on Apple's own player and screen, which is the "mixed queue, Apple's screen"
  target; commands from the car then go to MusicKit, not the app.
- Untested end to end. The simulator can show the daemon half (the `ActiveNowPlayingPlayer changed` line for
  a non-active client); the car half needs DeviceHub's CarPlay screen or a drive.

### 3. Client or player registration

A matching client registering or unregistering invalidates (it is what the 17:58:46.262 rebind amounted
to), but a client lives and dies with its process. A player registering or unregistering does **not**
invalidate a path with no player; removing the *active* player works only because the framework then
changes the active player, which is lever 2 by a rougher road.

### Not available

- Moving the election itself: the active client on an iPhone is the media server's now-playing PID, and
  nothing a client sends changes it short of the `set-now-playing-app` entitlement.
- The now-playing-app override messages: ungated in this daemon build, private API.

---

## What is missing

- The **device** `mediaremoted` (the class `MRDMediaServerNowPlayingDataSource`, and confirmation that its
  handlers match the simulator's) and MediaExperience/`audiomxd`, for how the now-playing PID is chosen.
- A re-run of the explicit-state experiment (Q1).
- The public spelling of NowPlaying.framework's activation call (only its MediaRemote imports were read).

## Tooling left in the scratchpad

`/private/tmp/claude-501/s/391604902977/scratchpad/mrd/` (daemon: `dis.txt`, `map.txt`, `d.py`, `c.sh`,
`xref.py`, `sel.py`, device extracts `dev_*.txt`), `…/mr/` (MediaRemote.framework: `dis.txt`, `syms.txt`,
`f.sh`, `x.py`), `…/mp/` (MediaPlayer), `…/mpc/` (MediaPlaybackCore).

---

# Follow-up 2: what is simulator-only, the hole out of a song, and the bounce

## 1. Bounding the simulator/device difference

### The explicit-state result is simulator-only, and my own data already said so

- The device refuses with "Ignoring setPlaybackState because application does not contain entitlement
  com.apple.mediaremote.set-playback-state" (reported from two outside projects and consistent with the
  11-22 test). That string is in none of: the simulator daemon, the simulator MediaRemote, MediaPlayer and
  NowPlaying frameworks, the macOS daemon, the macOS shared cache (READ: searched all six).
- **The entitlement mask shows the same difference (READ + DEVICE).** The simulator daemon's
  `initWithConnection:queue:` @0x10013b71c assigns these bits and no others: 0x2, 0x8, 0x10, 0x20, 0x80,
  0x100, 0x200, 0x400, 0x800, 0x1000, 0x2000, 0x4000, 0x8000, 0x20000, 0x40000, 0x80000, 0x100000,
  0x200000, 0x400000, 0x800000, 0x1000000, 0x2000000, 0x4000000, 0x8000000. It never assigns 0x1, 0x4,
  0x40 or 0x10000.
- Every client mask on the drive, against that set:

  | Mask | Bits the simulator never assigns | Process |
  |---|---|---|
  | 0x00000000 | none | the app, Prologue (third parties) |
  | 0x0fc00200 / 0x0fc00202 / 0x0fc02202 | none | now-playing-feature, MomentsUIService, CarPlayApp, CarPlayTemplateUIHost, CarRadio, lskdd |
  | **0x0fc00214** | **0x4** | RemotePlayerService |
  | 0x0fc1a200 / 0x0fc1b202 | 0x10000 | MusicWidgets, proximitycontrold |
  | 0x0fc1b206 | 0x4, 0x10000 | MediaRemoteUI, MediaRemoteUIService |

- RemotePlayerService is signed with exactly two MediaRemote entitlements (READ, its simulator binary):
  `com.apple.mediaremote.request-bless` (0x10) and `com.apple.mediaremote.set-playback-state`. Its device
  mask is the `com.apple.` bits, 0x200, 0x10 and 0x4. **So 0x4 is the set-playback-state bit on a device**
  (INFERRED, one step), a bit the simulator build does not have.
- So the builds differ at compile time, and the difference in the entitlement layer is two bits wide:
  0x4 (set-playback-state) and 0x10000 (unidentified, held only by Apple UI processes).

A compile-time difference cannot be seen in the simulator binary, so "the handler has no check" is never
proof for a device on its own. What stands is what the drive log shows.

### Run-time platform branches in the code the conclusions rest on (READ)

Counted in each function: calls to `MRUserSettings` flags, `MSVDevice…`, `os_feature…`, MobileGestalt,
`isEntitledFor:`.

| Function | Predicates |
|---|---|
| `_handleSetNowPlayingPlayerMessage:`, `setActivePlayerClient:`, `_onQueue_setActivePlayerClient:`, `-[MRDNowPlayingClient _onQueue_popState]`, the server's `…activePlayerDidChange…`, `postActivePlayerDidChange…`, `postClientNowPlayingNotificationNamed:userInfo:predicate:` | **0** |
| `_handleResolvePlayerPath:`, `resolveExistingPlayerPath:`, `onQueue_resolveExistingPlayerPath:`, `existingNowPlayingClientForClient:` | **0** |
| `_handleActivePlayerDidChange:`, `_onQueue_reevaluateStateWithReason:`, `_onQueue_reloadInferredStateFromDataSource:reason:`, `_onQueue_playbackState`, `_onQueue_addPlayer:` | **0** |
| `_handleSetPlaybackStateMessage:`, `updatePlaybackState:date:` | 0 (and wrong for a device, which is the point above) |
| `_onQueue_calculateActiveNowPlayingClient` | 3 (the `MRUserSettings` device-type flags) |
| `_onQueue_calculateInferredNowPlayingClient` | 2 (same) |
| `_onQueue_calculateInferredPlaybackStateForPlayer:` | 4 (same) |
| `resolvePlayerPath:fromClient:useDefaultPlayerIfNoneSpecified:` | 2 (the 0x40 check) |

The only class that exists for the simulator alone is the data source,
`MRDiOSSimulatorNowPlayingDataSource`. Everything else is in classes whose names and log strings appear
in the device log.

### What the device log corroborates

| Conclusion | Device evidence | Standing |
|---|---|---|
| Set-active-player from an unentitled app is accepted | 17:58:29.353 `Set: 【 <app> (915) ❯ player 】 setting activePlayerClient from <…> to <…>`, mask 0. The from/to form comes only through the message handler: `_onQueue_addPlayer:` @0x1000dfa98 sets the active player only for a client's first player (`playerClients.count == 1`), which logs the "to" form. | **Device** |
| The post is unconditional | 17:58:29.289: the app's client, mask 0, **not yet the active client** (it became active at .468), `ActiveNowPlayingPlayer changed from (null) to player`; the car's handler fired at .290 and again at .292. 17:58:46.262: RemotePlayerService's client while Overcast was active. | **Device**, twice |
| Bundle-id resolution, all three rows | 19:07:16.805, 19:47:05.640, 17:58:46.265 | **Device** |
| A change of active client does not invalidate a bundle-id path | 17:58:47.420; 19:07:31, :41, :45 | **Device** |
| What re-runs inference | All 49 inferred-state changes on the local origin that day sit within 60 ms after a data source line (44 of them) or within 3 ms after a player registering (5). None stands alone. | **Device**, for the trigger list |
| **A flip does not re-run inference** | **Nothing.** No client changed its active player from one player to another on the phone that day. The two set-active-player messages seen (17:58:29.353, 17:58:46.256) changed nothing, so the silence after them proves nothing. | **Simulator code only** |
| The four entitlement-free handlers other than set-active-player (can-be-now-playing, the two overrides) | none | Simulator only; not needed |

The bounce below is built so that it does not depend on the uncorroborated row.

## 2. The hole: yes

Confirmed, and the device log shows it. Out of a song the data source keeps RemotePlayerService's pid and
only drops IsPlaying; the active client stays RemotePlayerService's until the app's own pid takes over:

```
18:01:06.164  DS IsPlaying -> NO            (pid still 921)      RPS player inferred Playing -> Paused
18:01:06.314  DS PID -> 915, IsPlaying -> YES
18:01:06.316  ActiveNowPlayingClient: RPS -> app
18:01:06.319  app player inferred Paused -> Playing
```

The same at 18:01:32.232 → .371. At 19:07:31.068 and 19:07:45.649 the pid went 921 → 915 with no NO in
between. In none of the five returns was there a moment with neither client active. A flip before AVPlayer
starts therefore re-resolves to MusicKit's player (answer C, first row), and nothing afterwards invalidates
the path. My recipe generalised from the first handoff of the drive, where the active client fell to
Overcast only because RemotePlayerService had no client yet.

Into a song the order is kinder (DEVICE): the active client moves to RemotePlayerService's the moment
AVPlayer stops (`PID -> 0` with a new display id, 18:01:25.752, 18:01:38.044), about 200 ms before its pid
reads as playing.

## 3. The bounce

Once the app's client is the active one and its active player X has been inferred Playing, set the active
player to Y and straight back to X.

### (a) Does the flip touch `_inferredPlayerPlaybackState`? No. (READ)

- `-[MRDNowPlayingClient setNowPlayingPlayerClient:]` @0x1000e0c14 is three instructions: `objc_storeStrong`
  into ivar 0x38.
- `_onQueue_setActivePlayerClient:` is pushState, a log line, that setter, popState. `_onQueue_pushState`
  @0x1000e01f0 copies the client and the active player pointer; `_onQueue_popState` compares and posts.
  Neither sends anything to a player client.
- `setInferredPlaybackState:` has **one** call site in the daemon (0x1000a16d0, inside the reload). The
  reload has eight callers, none on this path.
- The daemon's observers of the notification: `MRDNowPlayingOriginClient` (re-evaluates the active client
  only), `MRDOriginForwarder`, `MRDNowPlayingStateObserver`, a group-session data source.

The stored value of both players is left exactly as it was.

### (b) Stored, not computed on read. (READ)

`_onQueue_playbackState` @0x10002dfd0 reads ivar 0x40. The "is this the inferred client's active player"
test runs only inside `_onQueue_reloadInferredStateFromDataSource:reason:` @0x1000a159c, which loops every
client and every player and calls `setInferredPlaybackState:` (which stores and logs only on a change).

So the trap is real in this code: after a single flip X → Y, Y reads Paused until the next reload. No
device observation either way.

**The bounce does not care which is true on a device.** If a flip does not reload, X's stored Playing
stands. If a device build did reload on a flip, the last reload runs with X active and sets X Playing.

### (c) Two messages back to back are not coalesced. (READ)

- App side: `-[MRNowPlayingClient setActivePlayerPath:reason:completion:]` @0x1e1df3384 compares against its
  cached active player (ivar 0x8) and **writes the cache before sending** (0x1e1df3570), all under
  `@synchronized`. X → Y → X is two messages on one connection, in order. `requestActiveForPlayerPath:` and
  `reevaluateActivePlayerWithReason:` run synchronously under the same lock, and
  `-[MPNowPlayingInfoCenter _becomeActiveIfPossibleWithCompletion:]` @0x1e1ad2790 calls
  `MRMediaRemoteSetNowPlayingPlayerIfPossible` on the caller's thread. Two calls from one thread keep their order.
- Daemon: one push/pop pair per message; the snapshot is a single slot with no depth counter. Two changes,
  two posts.
- Delivery: `-[MRDMediaRemoteClient postNotification:]` @0x10013dc3c sends one XPC message per notification,
  or appends it to a pending list while the receiver is suspended and sends each on resume. Nothing merges
  by name.
- The car's side: the handler is one-shot and is added again with the re-resolve, 0–3 ms later (DEVICE).
  Whichever way the second post lands, the last resolve runs after the daemon holds the final state.
  **DEVICE precedent**: two invalidations 2 ms apart at 17:58:29.290 and .292 ended on the right player.

### (d) What re-runs inference with no audible change (READ)

None of the four asked about:

| Action | What it reaches | Reload |
|---|---|---|
| now-playing-info write | info/queue notifications | no |
| supported-commands change | `_handleSupportedCommandsDidChange:` | no |
| can-be-now-playing toggle | `_handleNowPlayingAppMaybeDidChange:` → re-evaluate the active client | no |
| set-playback-state to Unknown (or anything) | `_handlePlayerIsPlayingDidChange:`, `_handleNowPlayingAppMaybeDidChange:` | no |

What does:

- **A new player registering** (`_handlePlayerDidRegister:`). Public: create another session and publish to
  it. DEVICE: a reload 0–3 ms after each registration.
- **A player-properties change**: display name, audio session type, audio session id, MX session ids
  (`-[MRDNowPlayingPlayerClient _onQueue_popState]` → `playerStateDidChange:` @0x100031030 →
  `_handlePlayerPropertiesDidChange:`). Public route (INFERRED): `MPNowPlayingSession.addPlayer`/`removePlayer`
  or a change of its audio session.
- A new client; any data source line, including the repeated `IsPlaying to <YES>` that follows a pid change
  by 200–250 ms (DEVICE).

### The one race, and the timing

A reload that lands **between** the two flips, with Y active, sets Y Playing and X Paused, and X then stays
Paused until the next data source line. The window is the gap between the two calls.

- Send the two calls back to back from one thread.
- Out of a song: after AVPlayer is running **and** the data source has settled. On the drive the pid moved
  140–150 ms after MusicKit stopped and a second IsPlaying line followed 200–250 ms later, so about half a
  second after `timeControlStatus == .playing`.
- Into a song: any time after the active client is RemotePlayerService's, which is at the latest 30 ms
  after MusicKit reports playing. A few hundred ms after that is safe, and inferred state does not matter
  there: the car lands on MusicKit's player.
- Repair if X is ever left stale: register a throwaway player, which reloads with X active.
- Y needs nothing but to exist as a second non-default player. It must be created before the bounce;
  creating it does not move the active player (the daemon makes only a client's first player active, and
  the framework's choice goes to the newest *request*).

### What can be checked on the Mac

The simulator's data source never infers Playing for a third party, so "X still reads Playing" cannot be
seen there. What can: two `ActiveNowPlayingPlayer changed` lines for one bounce, the host's
`Calling PlayerPathInvalidationHandler` and its `resolvePlayerPath` ending on X (DeviceHub's CarPlay screen),
and the same ending on MusicKit's player while RemotePlayerService's client is active.

## What is missing (revised)

- The device `mediaremoted`: the set-playback-state check itself, the 0x10000 bit, the data source.
- One real flip inside a client on a phone, for the uncorroborated row.
