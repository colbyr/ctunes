# CarPlay Now Playing template: how it picks its player (iOS 27.1 simulator build)

Read-only reverse reading, `otool -tV` + `nm`. Nothing modified or installed.
Every claim is marked **READ** (seen in the disassembly at the address given) or
**INFERRED** (follows from what was read, not itself seen).

Binaries (all under `/private/tmp/claude-501/s/391604902977/scratchpad/dsc/bin/`):
`CarPlayUI`, `CarPlaySupport`, `CarPlayTemplateUIHost`, `NowPlaying`,
`cache/MediaPlaybackCore`, `cache/MediaPlayer`, `cache/MediaRemote`, `cache/CarPlay`.
Daemon peeks use the other agent's `/private/tmp/claude-501/s/391604902977/scratchpad/mrd/`.
My disassemblies and helpers: `/private/tmp/claude-501/s/391604902977/scratchpad/work/`
(`<name>.dis`, `<name>.nm`, `dis.sh <name> <hexaddr> [lines]`, `cond.sh <name> <from> <to>`, `cfstr.py`).

Addresses: `CarPlayUI`/`CarPlaySupport` are file vm addresses (0x1722c style);
cache libraries are shared-cache addresses (0x1ffe…, 0x1e1…); daemon 0x1000…

---

## 0. The answer in one paragraph

The template host builds, once per app connection, a `CPUINowPlayingManager` whose
request asks MediaPlaybackCore for the **unresolved path {local origin, client{pid 0,
bundle id = the app}, player nil}**. MediaRemote's client library resolves that by
handing back the **system's active player path if its client "equals" the app's bundle
id**, and `-[MRClient isEqual:]` with an unknown pid matches on the bundle-identifier
*hierarchy*, so both the app's own client and `RemotePlayerService/<bundle id>` qualify.
The answer is cached process-wide in the host, keyed by the unresolved path, and is
thrown away only when MediaRemote runs the path's *invalidation handler*. For a path
with a bundle id and no player, that handler fires on: (a) a matching client
registering or unregistering, (b) an **explicit active-player change inside a
matching client**, (c) the local origin registering/unregistering. It does **not**
fire when the system's active *application* moves from the app's client to
RemotePlayerService or back, which is exactly the handoff. The app controls (b)
with public API: give its own client two players and switch which is active.

---

## 1. How the path is built (Q1)

### 1.1 `-[CPUINowPlayingManager _setupRequestController]` — CarPlayUI 0x1722c (READ)

```
_requestController (+0x38) = [MPRequestResponseController new]
MRMediaRemoteSetWantsNowPlayingNotifications(true)
request = [MPCPlayerRequest new]
  setTracklistRange:{1,1}; playing/queue item properties (title, explicit, artwork,
  duration, composer, album, artist); queue section properties (radio station)
if (self.bundleIdentifier != nil)                                         // 0x17648
    request.playerPath = [MPCPlayerPath pathWithRoute:nil
                                             bundleID:self.bundleIdentifier
                                             playerID:nil]                // 0x1766c
else
    request.playerPath = [MPCPlayerPath deviceActivePlayerPath]           // 0x17690
requestController.request = request; requestController.delegate = self
log "Beginning automatic mediaplayer response loading."
[requestController beginAutomaticResponseLoading]
```

- `+sharedManager` (0x17024) is `initWithBundleIdentifier:nil` (device-active path). READ
- `initWithBundleIdentifier:` (0x170c4): observers table +0x40, bundleIdentifier +0x10,
  artwork cache; then `_setupRequestController`. READ
- `dealloc` (0x17794): "Ending automatic mediaplayer response loading.",
  `MRMediaRemoteSetWantsNowPlayingNotifications(false)`. READ

### 1.2 Who creates it — `-[CPSTemplateEnvironment initWithConnection:templateProvider:sessionStatus:]`, CarPlaySupport 0x27410–0x27864 (READ)

```
_canBecomeNowPlayingApp (+0x8)          = hasAudio || hasCommunication || hasPublicSafety || hasVideo
_supportsAlwaysVisibleMiniPlayer (+0x9) = hasAudio || hasVideo
if (self.canBecomeNowPlayingApp) {
    _nowPlayingManager (+0x38) = [[CPUINowPlayingManager alloc] initWithBundleIdentifier:
            (self.supportsAlwaysVisibleMiniPlayer ? self.bundleIdentifier : nil)];   // 0x276c8-0x27748
    preferredArtworkSize 200, scale 2, throttleBehavior = isUserApplication ? 1 : 0
    [manager addNowPlayingObserver:self]
    _nowPlayingBarButtonManager (+0x48) =
        [[CPSNowPlayingBarButtonManager alloc] initWithBundleIdentifier:self.bundleIdentifier] // 0x277f0
}
```

- **An audio (or video) app's manager is scoped to the app's bundle id. A
  communication or public-safety app gets `nil`, i.e. `deviceActivePlayerPath`,
  which follows the system's active player.** READ
- `CPSNowPlayingBarButtonManager.init(bundleIdentifier:)` (Swift, 0x13decc) makes a
  second `CPUINowPlayingManager(bundleIdentifier:)`, always the app's id, observer
  with 36pt artwork. READ. Two managers, one unresolved path, one cache entry.
- The only `CPUINowPlayingManager` allocations in CarPlaySupport are those two
  (0x276cc, 0x13df28). `CarPlayTemplateUIHost` itself has none and no MediaRemote
  calls. READ (grep of the disassembly)

### 1.3 `MPCPlayerPath` (MediaPlaybackCore) (READ)

- Layout: +0x8 pid, +0xc isResolved, +0x10 bundleID, +0x18 playerID,
  +0x20 mediaRemotePlayerPath, +0x28 route, +0x30 deviceUID.
- `isEqual:` (0x1ffed637c) compares route, bundleID, pid, playerID, MR origin, deviceUID;
  `hash` uses route/bundleID/pid; `copyWithZone:` returns self.
- `-resolveWithRouteResolvedHandler:completion:` (0x1ffed6c14, block 0x1ffed707c):
  ```
  origin = MRMediaRemoteGetLocalOrigin()          // route nil
  client = bundleID ? MRNowPlayingClientCreate(pid, bundleID) : NULL
           // pid stays 0 unless bundleID == the host's own main bundle id
  player = playerID ? MRNowPlayingPlayerCreate(...) : NULL
  path   = MRNowPlayingPlayerPathCreate(origin, client, player)
  routeResolved([MPCPlayerPath pathWithRoute:mediaRemotePlayerPath:path isResolved:NO])
  MRMediaRemoteNowPlayingResolvePlayerPath(path, globalQueue, ^(resolved){ completion(... isResolved:YES) })
  ```
  So the template's MediaRemote path is **{local, client{pid 0, app bundle id}, player nil}**.

### 1.4 The resolution rule — MediaRemote client library (READ)

`MRMediaRemoteNowPlayingResolvePlayerPath` (0x1e1d99b48) →
`MRMediaRemoteNowPlayingResolvePlayerPathWithID(path, nil, true, queue, block)` (0x1e1d9a1a8),
decisive block `…_block_invoke_2` at 0x1e1d9a8a8:

```
path = [arg copy]
if (path.isResolved) return completion(path, nil)
active = [[MRMediaRemoteServiceClient sharedServiceClient] activePlayerPath]   // cached in THIS process
if (active
    && (path.origin == nil || [path.origin isEqual:active.origin])
    && (path.client == nil || [path.client isEqual:active.client])
    && (path.player == nil || [path.player isEqual:active.player]))
    return completion(active, nil)                    // no daemon round trip
MRMediaRemoteServiceResolvePlayerPath(MRGetSharedService(), path, workerQueue, ...)  // XPC, 0x1e1d9aaa0
```

- `activePlayerPath` (ivar +0x18) is filled at connection time and again from
  `userInfo[kMRActiveNowPlayingPlayerPathUserInfoKey]` on **every** daemon
  notification (`_MRNotificationServiceClientPostNotificationCallback`, 0x1e1d2fb44). READ
- `-[MRClient isEqual:]` (0x1e1d6d438): same object → YES; both pids ≥ 1 → pids equal;
  otherwise (a pid unknown) → bundle ids equal **or either one's
  `bundleIdentifierHierarchy` (own id + parent application id + extended hierarchy)
  contains the other's bundle id**. READ.
  So `client{pid 0, <app>}` equals the app's own client **and** RemotePlayerService
  whose parent is the app. (`-[MRClient description]` joins the hierarchy, which is
  the `RemotePlayerService/<bundle id>` in the logs.)
- Daemon fallback when the shortcut misses,
  `-[MRDNowPlayingServer resolvePlayerPath:fromClient:useDefaultPlayerIfNoneSpecified:]`
  (0x1000cd4c0, block 0x1000cd5f0) (READ, condensed):
  origin defaults to local; client looked up with
  `-[MRDNowPlayingOriginClient existingNowPlayingClientForClient:]` (0x1000a01f4):
  **the origin's `activeNowPlayingClient` if its client `isEqual:` the asked one,
  else the first registered client that `isEqual:`**; none → a client is created
  (`_onQueue_addNowPlayingClient:`). Player: the asked one, else `[MRPlayer defaultPlayer]`
  when the flag is set, else none. Whether the `true` passed by
  `…ResolvePlayerPathWithID` is that flag was **not** traced (NOT SETTLED).

**Net rule (READ):** at resolve time the template gets the system-active player if it
belongs to the app or to its RemotePlayerService; otherwise the first registered
client matching the bundle id.

---

## 2. When it is chosen, and when again (Q2)

### 2.1 Lifetimes (READ)

| Object | Created | Destroyed |
|---|---|---|
| `CPSTemplateEnvironment` (owns both managers) | `-[CPSTemplateInstance listener:shouldAcceptNewConnection:]` (≈0x3b7xx) only `if (self.templateEnvironment == nil)` | `___60-[CPSTemplateInstance _appViewConnectionInvalidationHandler]_block_invoke`: `setTemplateEnvironment:nil` (0x3ce2c) |
| `CPUINowPlayingManager` ×2 | environment init | with the environment |
| `CPSNowPlayingViewController` + `CPSAudioPlaybackManager` | every push of the Now Playing template (`pushNowPlayingTemplate:…` block, 0x358bc–0x35b20) | pop (`_cleanup` → `templateViewControllerDidPop:`) |
| `MPCPlayerPathCache.playerPathResolutions[unresolved]` (future) | first resolve in the host process | **only** MediaRemote invalidation |
| `+[MPCMediaRemoteController controllerForPlayerPath:]` static dict entry | first use | `onInvalid:` of the cache's future |

- `-[CPSAudioPlaybackManager initWithNowPlayingTemplate:templateDelegate:environment:]`
  (0x8d1xx) takes `environment.nowPlayingManager`, reads its current `snapshot`, and
  `addNowPlayingObserver:self`. It never creates a manager. READ
- `-[MPCPlayerPathCache resolvedPlayerPathForPlayerPath:]` (0x1ffec1e44): dict keyed by
  the **unresolved** `MPCPlayerPath`; a future is reused unless `isInvalid`. READ
- `+[MPCMediaRemoteController controllerForPlayerPath:]` (0x1ffeb6db0): static dict keyed
  the same way; reuses a valid controller future, else logs
  `"MRC: Resolving player path %@"`, on success `"MRC: Resolved player path %@ (resolved = %@)"`. READ
- `-[MPCMediaRemoteMiddlewareControllerOperation execute]` (0x1ffec3770):
  `controllerForPlayerPath:[self playerPath]`, `onInvalid:` → the operation's
  invalidation handler; `-[MPRequestResponseController _responseDidInvalidate:]`
  (0x1e1952a28) logs `"RRC %@: Needs reload [response invalid]"` then
  `"RRC %@: Reloading [automatic, response invalid]"`. READ

**So a new manager, a new environment, or a re-pushed template in the same host
process all land on the same cached resolved path.** READ for the cache reuse.

### 2.2 The only thing that re-resolves: MediaRemote path invalidation (READ)

`-[MPCPlayerPathCache _onQueue_registerForInvalidationWithUnresolvedPlayerPath:invalidationPlayerPath:]`
(0x1ffec22f8) → `MRMediaRemoteAddPlayerPathInvalidationHandler(unresolvedMRPath, queue, block)`
(log `"MRCPPC: Registering for invalidation with player path %@ (unresolved %@)"`).
The block (0x1ffec2464) logs
`"MRCPPC: Received invalidation for player path %@ (future player path: %@)"`,
invalidates the future, drops the dict entry.

Which daemon notifications run that block, in `MRNotificationServiceClient`
(MediaRemote), for a registered path P = {local, client{0, app}, player nil}:

| Notification handler | Predicate (READ) | Fires for P? |
|---|---|---|
| `_handleActiveOriginDidChangeNotification:` | `P.origin == nil` | no |
| `_handleOriginDidRegister/UnregisterNotification:` | origin matches | only if the local origin itself re-registers |
| `_handleActiveApplicationDidChangeNotification:` (0x1e1d316f4 → 0x1e1d2fdbc) | skipped when `userInfo[_MRMediaRemoteIsImplicitNowPlayingNotificationUserInfoKey]`; needs `!P.isResolved`, origin match, and **`P.client == nil` → YES; `P.client` with a bundle id → NO**; client without bundle id → YES iff pid 0 | **NO** |
| `_handleApplicationDidRegisterNotification:` (0x1e1d31770) / `…DidUnregister…` (0x1e1d3181c) → 0x1e1d303ac | origin match and `[notifClient isEqual:P.client]` | **YES**, for the app's client and for RemotePlayerService |
| `_handleActivePlayerDidChangeNotification:` (0x1e1d31d5c → 0x1e1d2ffec) | skipped when implicit flag set; `!P.isResolved && origin match && [notifClient isEqual:(P.client ?: originActive.client)] && P.player == nil` | **YES**, for an active-player change inside the app's client or inside RemotePlayerService |
| `_handlePlayerDidRegister/UnregisterNotification:` → 0x1e1d305c8 | needs `[notifPlayer isEqual:P.player]` | **NO** (P.player is nil) |

Daemon side of the two YES rows (READ, condensed):
- Client unregister is posted from `-[MRDNowPlayingServer nowPlayingOriginClient:clientDidUnregister:]`
  (0x1000d7080); a client is removed by `_removeNowPlayingClient:forOrigin:`,
  `_removeOrigin:`, `reregisterOrigin:deviceInfo:` or
  `_handleRemoveNowPlayingClientMessage:fromClient:`. The client-side call for the
  last, `MRMediaRemoteRemoveClientForOrigin`, has **no caller** in MediaPlayer,
  MediaPlaybackCore, CarPlay, NowPlaying, MusicKit or `_MusicKitInternal_MediaPlaybackCore`.
  So with public API a client unregisters only when its process goes. This matches
  the drive log: the one rebind was at the new pid.
- Active-player change: `-[MRDNowPlayingServer _handleSetNowPlayingPlayerMessage:fromClient:]`
  (0x1000d316c) → `-[MRDNowPlayingClient setActivePlayerClient:]` →
  `_onQueue_setActivePlayerClient:` (0x1000ded5c; log
  `"Set: %{public}@ setting activePlayerClient from <%@> to <%@>"`) → `_onQueue_popState`
  / `_onQueue_broadcastClientStateDidChange:…` →
  `-[MRDNowPlayingServer nowPlayingClient:activePlayerDidChangeFromPlayerClient:toPlayerClient:]`
  (0x1000d66cc) → `postActivePlayerDidChangeForPlayerPath:withPlaybackState:handler:`
  (0x1000d8c5c), **no implicit flag**. No condition on the client being the system's
  active one was seen in the handler.
  `-[MRDNowPlayingClient _onQueue_addPlayer:]` (0x1000dfa98) sets the active player
  only when the new player is the client's first (`count == 1`).

---

## 3. Why it does not move between the two clients (Q3)

- The resolved path is keyed on the unresolved `MPCPlayerPath` (route nil, bundle id,
  pid 0, player id nil). READ
- Own client ↔ RemotePlayerService is a change of the system's active
  **application** (two MediaRemote clients), which `_processActiveApplicationInvalidationHandlers…`
  refuses for any path carrying a bundle id. READ
- Playback-state and now-playing-info changes are not invalidations at all; and
  `-[MPCMediaRemoteController _playbackStateDidChangeNotification:]` (0x1ffebd65c)
  ignores a state change whose player path is not `MRNowPlayingPlayerPathEqualToPlayerPath`
  to its resolved path. READ. So the other client's "playing" never reaches the template.
- Which of the two it lands on is decided by which was system-active (or registered
  first) at the moment of the last resolve. READ (rule), INFERRED (that this explains
  "stuck on MusicKit's player" vs "stuck paused on ours").
- **Why iOS 26 followed the active client (INFERRED, no iOS 26 binary here):** with
  `deviceActivePlayerPath` the path's client is nil, and a nil client *is*
  invalidated on every active-application change (READ rule), so it re-resolved to
  whatever the system elected.

---

## 4. Levers the app controls (Q4)

| Lever | What the host does (READ unless noted) | Rebinds? |
|---|---|---|
| Pop and re-push `CPNowPlayingTemplate.shared` | New `CPSNowPlayingViewController` + `CPSAudioPlaybackManager`, both on `environment.nowPlayingManager`; init copies the manager's existing snapshot | **No** |
| `nowPlayingMode` default ↔ sports | `-[CPSNowPlayingViewController updateNowPlayingTemplate:withProxyDelegate:canThrottle:]` (0x4d6xx) → `-[CPSAudioPlaybackManager updateNowPlayingTemplate:templateDelegate:]` (0x8d5xx): compares `sportsMode`, `setLastSportsData:`, `reloadData`, `_updateArtworkSizing` | **No** |
| `updateNowPlayingButtons:` | same update path, `reloadData` | **No** |
| `allowsMiniPlayer` toggle | `-[CPSTemplateEnvironment setAllowsMiniPlayer:]` stores +0xb, observers get `applicationDidUpdateAllowsMiniPlayer:` | **No** |
| Set the root template again | Managers belong to the environment, built once per connection; no other construction site exists | **No** (INFERRED from the two allocation sites; `setRootTemplate` path itself not read) |
| Mini player vs full template | Separate `CPUINowPlayingManager` objects, same unresolved path → same cache entry and same `MPCMediaRemoteController` | Always bound together |
| Scene disconnect/reconnect (new environment) | New managers, but `MPCPlayerPathCache` and the controller dictionary are process-wide in the host and still valid | **No** (READ for cache reuse) |
| App stops being "can be now playing" and resumes | `MPRemoteCommandCenter` → `MRMediaRemoteSetCanBeNowPlayingForPlayer`; daemon posts `PlayerDid(Un)registerCanBeNowPlaying`, which is not one of the invalidating notifications | **No** by itself (READ for the handler list; whether the daemon also changes the active player was not read) |
| A new player id appears / a player is removed | Player register/unregister alone: predicate needs `P.player`, which is nil → no. It rebinds **only if the client's active player changes** | **Yes when it changes the active player** |
| **Change the app client's active player** (second `MPNowPlayingSession`, or second NowPlaying `MediaSession`) | `ActivePlayerDidChange` for a client that `isEqual:` the path's → invalidation → reload → resolve again through the shortcut in 1.4 | **Yes** (each step READ; end to end untested) |
| App process replaced | Client unregister + register | **Yes** (READ; the drive log's one rebind) |

### 4.1 The public call chain for the active-player lever (READ)

- `-[MPNowPlayingSession becomeActiveIfPossibleWithCompletion:]` (0x1e1ac2c88) →
  `-[MPNowPlayingInfoCenter _becomeActiveIfPossibleWithCompletion:]` →
  `MRMediaRemoteSetNowPlayingPlayerIfPossible` (0x1e1bfbaf0) →
  `-[MRNowPlayingClient requestActiveForPlayerPath:completion:]` (0x1e1df311c):
  stamps that player's `activeRequestedDate = now`, then
  `reevaluateActivePlayerWithReason:completion:` (0x1e1df39a0).
- `reevaluate…` (only when the client's heuristic flag +0x48 is on, set in init from
  the origin being local): candidates = **non-default players that have an
  `activeRequestedDate`**, sorted descending by one key; first that passes a
  picture-in-picture/foreground test, else the first, else the default player;
  then `setActivePlayerPath:reason:completion:`.
  (The sort key's selector name lies outside the extracted file; "by
  `activeRequestedDate`" is INFERRED.)
- `-[MRNowPlayingClient setActivePlayerPath:reason:completion:]` (0x1e1df3384):
  **returns early when the player is already the active one**; otherwise logs
  `"Set: … setting … from <%@> to <%@>"` and calls `MRMediaRemoteServiceSetNowPlayingPlayer`
  → the daemon chain in 2.2.
- `-[MPNowPlayingSession invalidate]` and `-[MPNowPlayingInfoCenter dealloc]` call
  `MRMediaRemoteRemovePlayer` (0x1e1bfc7d8) → `-[MRNowPlayingClient removePlayer:]` +
  `MRMediaRemoteServiceRemovePlayer`.
- `NowPlaying.framework` imports `MRMediaRemoteSetNowPlayingPlayerIfPossible`,
  `MRMediaRemoteRemovePlayer`, `MRMediaRemoteCanBecomeActivePlayer` and has
  `requestToBecomeApplicationPrimary()` / `requestToBecomeSystemPrimary()` and an
  `ApplicationPrimarySessionCoordinator`. READ (imports and strings); that
  `requestToBecomeApplicationPrimary()` is the caller of the first is INFERRED.

Consequences for a spike:
- One player is not enough: asking the already-active player to become active is a
  no-op. Two non-default players, alternating, give one `ActivePlayerDidChange` per
  call. READ
- After the flip the host re-resolves through the shortcut, so it lands on whichever
  client is **system-active at that moment**. The flip has to come after
  MediaRemote's election has moved (the drive log put that ~0.4s after the new
  engine starts); a flip made early re-binds to the old one. A second flip a second
  or two later is a cheap net. INFERRED
- Both players have to carry the app's now-playing info and command handlers, since
  either may be the app's active one. INFERRED

### 4.2 What to watch on the Mac (all strings READ)

Process `CarPlayTemplateUIHost`, subsystem `com.apple.amp.mediaplaybackcore`:
`MRCPPC: Received invalidation for player path …`, `MRC: Resolving player path …`,
`MRC: Resolved player path … (resolved = …)`; subsystem `com.apple.amp.mediaplayer`
category `Middleware`: `RRC …: Needs reload [response invalid]`. In `mediaremoted`:
`Set: … setting activePlayerClient from <…> to <…>`. In the host from CarPlaySupport:
`Received a now playing update for the current app: …` / `… for a different app: … vs ours: …`.

---

## 5. Glyph, scrubber, button presses (Q5)

- Play/pause glyph: `-[CPSAudioPlaybackManager nowPlayingViewControllerIsPlaying:]`
  (0x8f458) returns `shouldShowPlayState`, set in
  `nowPlayingManager:didUpdateSnapshot:` (0x93368…) to `lastSnapshot.state == 2`,
  or to NO when the snapshot's bundle id is not the environment's
  (`"Received a now playing update for a different app: …"`). READ
- `CPUINowPlayingSnapshot initWithResponse:` (CarPlayUI 0x194d0):
  bundleIdentifier = `response.playerPath.representedBundleID`; title/artist/album/
  artwork from the playing item's song; `durationSnapshot` from the response item's
  `duration`; `state = response.state`. READ
- `response.state` = `-[MPCMediaRemoteMiddleware playerState]` (+0x68), set by
  `MPCMediaRemoteMiddlewarePlaybackStateOperation` (0x1ffec60b4) from
  `-[MPCMediaRemoteController playbackState]` (0x1ffeb871c) =
  `MRMediaRemoteGetPlaybackStateForPlayer(resolvedPlayerPath)`, mapped by the table at
  0x20013f040: MR 1→2 (playing), 2→4 (paused), 3→1 (stopped), 4→6 (interrupted),
  5→5 (seeking). READ. **It is the bound player's MediaRemote playback state.**
- Scrubber: `playerItemDuration:atIndexPath:chain:` (0x1ffec7038) from the bound
  player's content item (`elapsedTime`, `elapsedTimeTimestamp`, `duration`, start
  time) and `_playbackRateForContentItem:` (0x1ffec99c4): rate forced to 0 when the
  state is stopped/paused/interrupted, 1.0 when playing and the item has none. READ
- Button press: `-[CPUINowPlayingManager performCommandRequest:completion:]` (0x17d84)
  → `+[MPCPlayerChangeRequest performRequest:options:0x10000 completion:]` →
  `-[MPCMediaRemoteController sendCommand:options:completion:]` (0x1ffeb95a4) →
  `sendCommand:options:toPlayerPath:[self resolvedPlayerPath]`. READ for both ends;
  the body of `-[CPSAudioPlaybackManager nowPlayingViewController:didSendAction:state:]`
  was not read (INFERRED that it builds the request from the snapshot's command).
  **The press goes to the bound player, not the system-active one.**
- Why the button flips on every press: `sendCommand:` first runs
  `_onQueue_updateOptimisticStateForCommand:options:` (0x1ffec06f0): Play → optimistic
  state 1 (playing), Pause/Stop → 2 (paused), TogglePlayPause → the opposite of the
  current state, seek (0x18) → optimistic elapsed time. It is undone after 5.5s
  (`dispatch_time` 0x147d35700 ns; `"Undo optimistic state [timeout]"`) or on a
  non-zero status (`"… [failed] …"`); a success disarms the undo, and the optimistic
  state then stands until a real playback-state notification **for the bound path**
  arrives. READ. With the wrong player bound, none does.
- User apps also get a metadata throttle (`throttleBehavior == 1`,
  `-[CPUINowPlayingManager controller:defersResponseReplacement:]` block 0x17f68:
  `"Throttling snapshot update for app %@ with content item identifier %@"`). READ

---

## 6. The iOS 27 change (Q6)

- `CPNowPlayingTemplate.allowsMiniPlayer` is `API_AVAILABLE(ios(27.0))` in the SDK
  header. READ
- The mini player UI is behind the feature flag `CarPlay/CarPlay27`
  (`_os_feature_enabled_impl`) in `-[CPSTemplateInstance clientRequestNowPlayingTemplateAnimated:]`
  (0x3a984), `-[CPSTabBarViewController showNowPlayingButton:]`,
  `_updateNowPlayingButtonIfNeeded`, `-[CPSBaseTemplateViewController _nowPlayingBarButtonItem]`,
  `_updateTrailingBarButtons`, and `-[CPNowPlayingTemplate setNowPlayingMode:]` in
  the client library. READ
- **The bundle-id scoping is not behind that flag and not behind an SDK check**:
  `supportsAlwaysVisibleMiniPlayer` is `hasAudio || hasVideo` straight from the
  entitlements. The client library's two `dyld_program_sdk_at_least` calls are in
  `-[CPInterfaceController _handleCompletion:withSuccess:error:]` and
  `-[CPTemplateApplicationScene _deliverInterfaceControllerToDelegate]`, unrelated. READ
  So building against an older SDK or leaving `allowsMiniPlayer` off changes nothing.
- That this branch is new in iOS 27 is INFERRED (name, the API's availability, and
  the 26.6.1 behaviour); no iOS 26 binary was available to diff.

---

## 7. Not settled from these binaries

1. Whether the daemon accepts an active-player change, and posts it, while the app's
   client is not the system-active one. The handler read shows no such condition,
   but `_onQueue_popState` was not read line by line.
2. Whether flipping the app's active player disturbs the system election (pulls
   active back from RemotePlayerService). The other agent's `mediaremoted` reading
   should answer it.
3. Whether the `true` in `MRMediaRemoteNowPlayingResolvePlayerPathWithID` is
   `useDefaultPlayerIfNoneSpecified` (matters only when the shortcut misses).
4. `MPNowPlayingSession`'s requirements on iOS (it is built from `AVPlayer`s;
   `initWithPlayers:` was not read) and how two sessions share one `AVQueuePlayer`.
5. The iOS 26 `CPSTemplateEnvironment` for a diff.
6. `-[CPSAudioPlaybackManager nowPlayingViewController:didSendAction:state:]` body.
