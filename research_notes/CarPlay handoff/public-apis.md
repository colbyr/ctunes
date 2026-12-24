# What each public Now Playing API sends to MediaRemote

Read from the iOS 27.1 **simulator** builds (arm64) under
`/private/tmp/claude-501/s/391604902977/scratchpad/dsc/bin/`, with `otool -tV` and `nm` only.
Every claim is marked **READ** (seen in disassembly, an interface, a plist or a log) or
**INFERRED**. Addresses are the simulator images' own. Working files (disassemblies, helper
scripts) are in `/private/tmp/claude-501/s/391604902977/scratchpad/work/`.

**One warning that colours everything below:** the simulator's `mediaremoted` is not the
device's. It takes an explicit playback state from any client (no entitlement check), and it
has no remote-session server at all (eligibility forced off). A desk test that shows an
explicit state landing proves the client path only.

---

## 0. The rule that decides what a player's state is (daemon)

`-[MRDNowPlayingPlayerClient _onQueue_playbackState]` (`0x10002dfd0`) — READ:

```
s = self->_playerPlaybackState            (+0x38, explicit)
if (s.playbackState == 0 /*Unknown*/) s = self->_inferredPlayerPlaybackState   (+0x40)
if (s.playbackState != 0) return s
item = [playbackQueue contentItemWithOffset:0]
st   = item.metadata.hasPlaybackRate ? (|rate| <= eps ? 2 Paused : 1 Playing) : 0
date = hasElapsedTimeTimestamp ? elapsedTimeTimestamp : now
return State(st, date)
```

Explicit beats inferred, inferred beats the rate in the now-playing info.

- Explicit is written only by `-[MRDNowPlayingPlayerClient updatePlaybackState:date:]`
  (`0x10002d804`), whose one caller is the XPC handler
  `-[MRDNowPlayingServer _handleSetPlaybackStateMessage:fromClient:]` (`0x1000d1e2c`). Nothing
  resets it. Same value as before returns silently; a change logs
  `Set: <path> setting playback state from <X> to <Y>`. READ.
- Inferred is written only by
  `-[MRDNowPlayingOriginClient _onQueue_reloadInferredStateFromDataSource:reason:]`
  (`0x1000a159c`), which does nothing when the origin has no data source (`cbz x21`), and
  otherwise sets every player of every client on the origin from
  `_onQueue_calculateInferredPlaybackStateForPlayer:` (`0x1000a2670`). READ.
  - Outline of that function, READ: with `MRUserSettings.supportMultiplayerHost`,
    `[dataSource nowPlayingSessions][@(player.audioSessionID)].isPlaying`; else with
    `supportNowPlayingPIP` and `player.mxSessionIDs.count > 0`, the player's MX session ids
    intersected with the playing ones; else Paused unless this is the inferred now-playing
    client's active player, which takes the data source's state.
  - So a local player's inferred state is never Unknown once the reload has run: it is
    Paused or Playing by whether **the audio session attached to that player** is playing.
    The rate fallback is therefore unreachable for a local player. INFERRED from the two
    functions together.
- Which origins have a data source, `-[MRDNowPlayingServer _addOrigin:withDeviceInfo:emitNotification:]`
  (`0x1000db554`), READ: the local origin, and a non-local origin only when
  `origin.isLocallyHosted && supportMultiplayerHost`. `-[MROrigin isLocal]` is `type == 0`;
  `isLocallyHosted` is a separate flag (byte +0x9).
- A client not entitled for bit 0x40 has every local path forced to its own pid and bundle
  id (`resolvePlayerPath:fromClient:useDefaultPlayerIfNoneSpecified:`, `0x1000cd4e8`). An
  ordinary app addresses only players under its own client. READ.

---

## 1. `-[MPNowPlayingInfoCenter setPlaybackState:]` on iOS

Client, MediaPlayer `0x1e1ad089c` (blocks `0x1e1ad08f4`, `0x1e1ad09f8`) — READ:

```
dispatch_async(self->_accessQueue /*+0x28*/, ^{
  if (self->_invalidated /*+0x128*/) return;
  if (self->_playbackState /*+0x90*/ == new) return;        // same value: nothing is sent
  self->_playbackState = new;
  mr = {1→1 Playing, 2→2 Paused, 3→3 Stopped, 4→4 Interrupted, 1000→5, else 0};
  dispatch_async([[self class] serviceQueue], ^{
     MRMediaRemoteSetPlaybackStateForPlayer(self->_playerPath /*+0x140*/, mr, NULL, NULL);
  });
});
```

- No platform, SDK, player-id or entitlement test on the client. The default center and a
  session's center run the same code; only `_playerPath` differs. READ.
- `+defaultCenter` (`0x1e1acfd78`) is `initWithPlayerID:nil` → local origin, local client,
  `[MRPlayer defaultPlayer]`. Centers are uniqued per player path. READ.
- `setNowPlayingInfo:` → `_onQueue_pushNowPlayingInfoAndRetry:` →
  `MRMediaRemoteSetNowPlayingInfoForPlayer` only; it never sets a state. READ.
- MediaRemote: `MRMediaRemoteSetPlaybackStateForPlayer` (`0x1e1bff03c`) →
  `…WithTimestamp` (`0x1e1bff0f8`) → local cache update → `MRMediaRemoteServiceSetPlaybackState`
  (`0x1e1c43a88`): XPC message `0x0200000000000013` with the player path,
  `MRXPC_PLAYBACK_STATE_KEY` and `MRXPC_TIMESTAMP`, sent unconditionally. READ.
- Simulator daemon: the handler (`0x1000d1e2c`) looks the path up, logs
  `Unable to set playback state. No now playing client found for %@` when there is none,
  and otherwise stores it. **No entitlement check.** READ.

### Why it produced nothing on a device

Two explanations, both consistent with what was read; the binaries here cannot pick one.

1. **The device daemon drops it for a client without
   `com.apple.mediaremote.set-playback-state`.** INFERRED, about 80%. Evidence, all READ:
   - RemotePlayerService's and mediaremoted's own entitlements carry that string. No code in
     the simulator `mediaremoted`, `MediaRemote`, `MediaPlayer`, `NowPlaying`,
     `MediaPlaybackCore`, nor in this Mac's macOS 27.3 `mediaremoted`, refers to it. So the
     check exists only in a build not on this Mac.
   - The simulator daemon's `-[MRDMediaRemoteClient initWithConnection:queue:]` never sets
     entitlement bits 0x1, 0x4 or 0x40. The device log
     (`/private/tmp/claude-501/s/391604902977/scratchpad/findings/log/mrd-all.txt`) shows
     masks with 0x4 set for RemotePlayerService (264241684), mediaremoted and MediaRemoteUI,
     and `entitlements=0` for the app.
   - In that log every explicit `setting playback state` line on the local origin is on
     `RemotePlayerService/com.colbyr.ctunes ❯ com.colbyr.ctunes` (44 lines). The app's own
     player only ever gets `setting inferred playback state` (15).
   - Apple documents the property as macOS-only, which fits a daemon that takes it from
     anyone on macOS (and in the simulator, built the same way) and not on iOS.
2. **Nothing changed.** Setting the value the center already holds is dropped on the client,
   and the daemon logs only a change. A test that set `.playing` twice, or set it before the
   player existed in the daemon, would show nothing either way.

**Missing to settle it:** a device (arm64e) `mediaremoted` from an iOS 27.x IPSW:
`_handleSetPlaybackStateMessage:fromClient:` and `-[MRDMediaRemoteClient initWithConnection:queue:]`.
Short of that, one device run that sets `.paused` and then `.playing` on a live player and
greps for `setting playback state` on the app's own path.

---

## 2. `MPNowPlayingSession` (MediaPlayer) — and question A

All READ unless marked.

- `initWithPlayers:` (`0x1e1ac1d20`): `[[MRPlayer alloc] initWithIdentifier:[[NSUUID UUID] UUIDString] displayName:…]`,
  path = local origin ❯ local client ❯ that player, then `initWithPlayerPath:routingContextID:`
  (`0x1e1ac1a48`). Asserts (`handleFailureInMethod`) when `players` is nil or empty. KVO on
  each AVPlayer's `mxSessionID`; `updateMediaExperienceIDs`.
- `initWithPlayerPath:routingContextID:`: sessions uniqued per path; gets or makes an
  `MPNowPlayingInfoCenter` and an `MPRemoteCommandCenter` for the path;
  `canBecomeActive = MRMediaRemoteCanBecomeActivePlayer(path)`;
  `MRMediaRemoteSetWantsNowPlayingNotifications`; observes
  `kMRMediaRemoteActivePlayerDidChange` and the PiP notification.
- `updateMediaExperienceIDs` (`0x1e1ac2648`): every player's `mxSessionID` →
  `MRMediaRemoteSetMXSessionIDForPlayer(path, ids, …)`. This is what ties the session's MR
  player to audio sessions for inference (section 0).
- `updateAudioSession:` (`0x1e1ac2afc`) →
  `MRMediaRemoteSetAVAudioSessionOpaqueSessionIDForPlayer(path, session.opaqueSessionID)`.
  Not public; no caller in the binaries read.
- `setAutomaticallyPublishesNowPlayingInfo:` (`0x1e1ac1f90`) → observers →
  `updateNowPlayingInfo` (`0x1e1ac4b5c`): a dictionary from `players.firstObject` (rate from
  `effectivePlaybackRateWithPlayer:`, elapsed, duration) → `setNowPlayingInfo:`; nil with no
  current item. **It never calls `setPlaybackState:`.** Nothing in MediaPlayer does.
- `nowPlayingInfoCenter` getter (`0x1e1ac21f0`): with automatic publishing on it logs a fault
  ("using MPNowPlayingInfoCenter is unsupported when using automatic publishing") and still
  returns the center.
- So `session.nowPlayingInfoCenter.playbackState = .playing` is section 1's call on the
  session's UUID player: sent by the client, fate on device as in section 1.
- `MPRemoteCommandCenter` for the session:
  `_locked_reevaluateCanBeNowPlayingApplication` (`0x1e1ae7e8c`):

  ```
  if (_disableAutomaticCanBeNowPlaying /*+0x28*/) return;
  can = (byte +0x2a == 1) ? !(byte +0x40) : NO;     // +0x2a: any command handler registered (ivar name INFERRED)
  if (_canBeNowPlayingApplication /*+0x2b*/ != can) { log "[RCC] reevaluateCanBeNowPlayingApplication: …"; store }
  ```
  and `_scheduleSupportedCommandsChanged:` (block `0x1e1ae8194`) →
  `MRMediaRemoteSetSupportedCommandsForPlayer` + `MRMediaRemoteSetCanBeNowPlayingForPlayer(path, can)`.
  **A session's player is flagged "can be now playing" only once a handler is added to that
  session's own `remoteCommandCenter`.**

### A. Two sessions, and switching between them

- **Two at once: yes.** Each `initWithPlayers:` makes a new UUID player; the only uniquing is
  per path. No count limit, no test that the AVPlayer has an item or is playing. An AVPlayer
  is required (non-empty array), idle is fine. READ.
- **`becomeActiveIfPossibleWithCompletion:`** (`0x1e1ac2c88`) →
  `-[MPNowPlayingInfoCenter _becomeActiveIfPossibleWithCompletion:]` (`0x1e1ad2790`) →
  **`MRMediaRemoteSetNowPlayingPlayerIfPossible(sessionPlayerPath, queue, block)`**. The
  block sets `active = (error == nil)` and calls back with it. (The unconditional
  `MRMediaRemoteSetNowPlayingPlayer` is behind the private `becomeActive`, `0x1e1ad2588`.) READ.
- `MRMediaRemoteSetNowPlayingPlayerIfPossible` (`0x1e1bfbaf0`) →
  `-[MRNowPlayingClient requestActiveForPlayerPath:completion:]` (`0x1e1df311c`):
  `[playerClient setActiveRequestedDate:now]` then
  `reevaluateActivePlayerWithReason:completion:` (`0x1e1df39a0`). READ:

  ```
  if (!_useMediaRemoteActivePlayerHeuristic /*+0x48, set to 1 at init*/) return;
  c = playerClients where !player.isDefaultPlayer && activeRequestedDate != nil     (block 0x1e1df3bd4)
  c = c sorted by one key, descending       // key selector unresolved; INFERRED activeRequestedDate
  best = first of c matching the PiP preference (foreground: not PiP; background: PiP)   (block 0x1e1df3c4c)
         ?: c.firstObject
         ?: the default player                                                       (block 0x1e1df3cb4)
  [self setActivePlayerPath:best.playerPath reason:… completion:…]
  ```
- `-[MRNowPlayingClient setActivePlayerPath:reason:completion:]` (`0x1e1df3384`), READ:
  **same player as the current active one → `completion(nil)` and no XPC (a no-op)**;
  otherwise logs `Set: … from <old> to <new>` in the app and sends
  `MRMediaRemoteServiceSetNowPlayingPlayer`.
- Daemon `-[MRDNowPlayingServer _handleSetNowPlayingPlayerMessage:fromClient:]`
  (`0x1000d316c`): resolve the path (forced to the caller's client), `queryExistingPlayerPath:`,
  `[nowPlayingClient setActivePlayerClient:playerClient]`. No entitlement, no test of state,
  info or handlers; the player only has to exist. `_onQueue_setActivePlayerClient:`
  (`0x1000ded5c`) logs **`Set: <client> setting activePlayerClient from <old path> to <new path>`**.
  READ. The first player a client registers becomes active by itself
  (`_onQueue_addPlayer:`, count == 1).
- **`canBecomeActive`** is `MRMediaRemoteCanBecomeActivePlayer(path)` (`0x1e1bfbec8`), taken
  at init and again on every `ActivePlayerDidChange`. It is computed in the app's process:

  ```
  n = client.playerClients.count
  if (n < 2) return YES
  if (player is the default player) return NO
  if (!playerClient.isPictureInPictureEnabled) return YES
  return n == 2
  ```
  Nothing about playing, having an item, info or handlers. For a session's player it is
  false only with PiP on and a player count other than two. **Corollary: once any second
  player exists, the default player (the one `MPNowPlayingInfoCenter.default()` and
  `MPRemoteCommandCenter.shared()` feed) can no longer ask to be active, and is chosen only
  when no session has ever asked.** READ.
- `isActive` follows the notification: `[userInfo player path isEqual:self.playerPath]`
  (block `0x1e1ac54fc`). The session that loses is only marked inactive; its player stays.
- `dealloc` (`0x1e1ac2274`) removes KVO and notifications only. `MRMediaRemoteRemovePlayer`
  is in `invalidate` (`0x1e1ac23ac`), which is not public: **a released session leaves its
  player registered** until the process exits. READ (no caller of `invalidate` looked for
  beyond MediaPlayer's symbols: INFERRED that dropping the reference does not invalidate).
- Other triggers of the same reevaluation in the app's process, READ:
  `applicationDidEnterBackground` / `applicationWillEnterForeground` (they only flip the PiP
  preference), a player being created, `removePlayer:`, a PiP status change.

---

## 3. NowPlaying.framework `MediaSession` (local) — and question B

- Imports (READ, `nm -u`): `MRMediaRemoteSetNowPlayingInfoForPlayer`,
  `…SetSupportedCommandsForPlayer`, `…AddCommandHandlerForPlayer` / `…Remove…`,
  `…SetCanBeNowPlayingForPlayer`, `…SetNowPlayingPlayerIfPossible`, `…CanBecomeActivePlayer`,
  `…RemovePlayer`, `…SetWantsNowPlayingNotifications`, `…GetPictureInPictureStatusForPlayer`,
  `MRNowPlayingCreateDerivedIdentifier`. **No `MRMediaRemoteSetPlaybackState*` and no audio
  session or MX session call.**
- `.playing(rate:)` therefore leaves the process only inside the info dictionary
  (`kMRMediaRemoteNowPlayingInfoPlaybackRate`, `…DefaultPlaybackRate`, `…ElapsedTime`,
  `…Timestamp`), pushed at `0x2d254`. **The state is never sent explicitly.** On the local
  origin the daemon then answers from inference (section 0), which is why the device log
  shows `playbackRate changed to 1.000000` and an inferred Paused together. READ + INFERRED.
- `MediaSession.init` (`0xb0ec`), READ: `[[MRPlayer alloc] initWithIdentifier:id displayName:id]`
  with the representable's `id` (helper `0xd83c`), path = local origin ❯ local client ❯
  player; `canBecomeApplicationPrimary = MRMediaRemoteCanBecomeActivePlayer(path)` (byte
  +0x21), `isApplicationPrimary = false` (+0x20); `MRMediaRemoteSetCanBeNowPlayingForPlayer(path, true)`
  at `0xb2d4`, always; `MRMediaRemoteAddCommandHandlerForPlayer` at `0xb420`, always;
  observers for `kMRMediaRemoteActivePlayerDidChange` and the PiP notification; an
  `MRNowPlayingSessionController` observer.
- `requestToBecomeApplicationPrimary()` (`0xc04c`), READ:

  ```
  if isApplicationPrimary { return }                         // no-op
  guard canBecomeApplicationPrimary else { throw .invalidState }    // enum byte 2
  await continuation {                                        // 0xc2ac
     MRMediaRemoteSetNowPlayingPlayerIfPossible(playerPath, queue) { error in    // 0xc464
        self gone  → throw .invalidState
        error != 0 → throw .internalFailure                   // enum byte 0
        else       → isApplicationPrimary = true; resume
     }
  }
  ```
- `requestToBecomeSystemPrimary()` (`0xc654`), READ: awaits the above, then
  `[MRNowPlayingSessionController setActiveSessionIdentifier:nil completion:]` (`0xc830`,
  `x2 = 0`); any error → `.internalFailure` (`0xc948`).
  - That is XPC message `0x0D0000000000000F` (`-[MRMediaRemoteService setActiveSessionIdentifier:completion:]`,
    `0x1e1c3f1f0`).
  - Daemon `-[MRDMediaRemoteServer handleXPCMessage:fromClient:]` (`0x1000e42c4`): with no
    `nowPlayingSessionServer` it logs `XPC message for MRXPCServiceNowPlayingSessions but
    server is not available - returning error` and answers error 5, "remote sessions are not
    available". The server exists only while the device is eligible (section 4). READ.
  - With a server, `-[MRDNowPlayingSessionServer _handleSetActiveSessionMessage:fromClient:]`
    (`0x1000fae28`), nil identifier ("Incoming request to set ASE to local"), rejects with
    error 5 unless all three hold, READ:
    1. the caller's bundle id is the frontmost client's ("Client is not the foreground app");
    2. the active system endpoint is not another app's remote session ("ASE is not from this
       client");
    3. `nowPlayingServer.localActivePlayerPath.client.bundleIdentifier` is the caller's
       ("Client is not the now-playing client").
    Then it logs `Validated: client is foreground, owns ASE, and is the now-playing client`
    and points the active system endpoint at the local device.
  - `isSystemPrimary` is not set by that request. It follows
    `-[MRNowPlayingSessionController _updateEffectiveSessionIdentifier]` (`0x1e1c34450`):
    `activeSessionIdentifier = daemonSessionIdentifier ?? nowPlayingPlayerIdentifier`, and
    the session compares it with its own id (`0xb6c4`). READ.
  - **So the throw and the later "success" are two separate things.** The request fails
    (`internalFailure`) when the session server is absent, when the app is not in front, or
    when the app is not yet the local now-playing client, which it becomes only once its
    audio is counted as playing. `isSystemPrimary` turns true by itself when the system's
    now-playing player becomes this session's player. Which of the three applied on the
    device is in the daemon's log as one of the `Rejecting set ASE to local: …` lines, or
    the "server is not available" line. In the simulator it is always the latter. READ for
    the mechanism, INFERRED for which one was hit.

### B. Two `MediaSession`s

- **Same call:** yes. `requestToBecomeApplicationPrimary()` on the other one ends in
  `MRMediaRemoteSetNowPlayingPlayerIfPossible` with its path, then section 2's
  reevaluation, `MRMediaRemoteServiceSetNowPlayingPlayer` and the daemon's
  `setting activePlayerClient` line. On the session that is already primary it returns
  before any call. READ.
- **`canBecomeApplicationPrimary`** is the same `MRMediaRemoteCanBecomeActivePlayer`
  predicate, refreshed on every `ActivePlayerDidChange` (`0xcd60`). True for a session's
  player unless PiP is on with a player count other than two. No requirement on content,
  snapshot or commands. READ.
- **The loser** has `isApplicationPrimary` set false by the notification handler
  (`0xcd60`: own path compared with the notification's). Its player is kept. READ.
- **`deinit`** (`0xc9fc`…): `MRMediaRemoteSetCanBeNowPlayingForPlayer(path, false)` (`0xcab4`),
  **`MRMediaRemoteRemovePlayer(path, nil, nil)`** (`0xcac4`),
  `MRMediaRemoteRemoveCommandHandlerForPlayer` (`0xcb08`). READ. Removing a player also
  reevaluates the active one.
- `ApplicationPrimarySessionCoordinator` (stripped; `0x2ebc0`…) holds the process's sessions
  weakly and reevaluates when one is added or removed; with exactly one it calls a witness
  on it. INFERRED: a lone session is promoted automatically, two are left to the app.

---

## 4. `RemoteMediaSession`

- Host app side (READ, interface + imports): `start(attributes:)` (`0xfa28`) →
  `-[MRNowPlayingSessionController startSessionWithIdentifier:payload:bundleIdentifier:completion:]`
  → XPC `0x0D00000000000001` (id, bundle id, payload = the encoded attributes). `update` is
  `0x0D…03`, `registeredSessions` and `end` beside them. All of it is the app talking to
  `mediaremoted`; no server of the app's is involved in starting or updating. The push
  tokens (`pushToStartToken`, the session's `pushToken`; APNs topic suffix
  `.push-type.nowplaying`) are a second way in, for a server to start or update a session
  with the app not running.
- Daemon, `-[MRDNowPlayingSessionServer startSessionWithIdentifier:payload:bundleIdentifier:completion:]`
  (`0x1000f5350`): validates the payload, updates if the session exists, otherwise
  `extensionForContainingBundleIdentifier:operationType:body:completion:` launches the app's
  extension and calls `registerSessionWithIdentifier:payload:bundleIdentifier:reply:` on it.
  READ.
- **Extension point: `com.apple.nowplaying.remote-media`**
  (`-[MRDNowPlayingSessionServer _setupExtensionMonitoring]`, `0x1000f63c0`,
  `_EXQuery initWithExtensionPointIdentifier:`). An ExtensionKit `AppExtension` conforming to
  `RemoteMediaSessionExtension`. READ. No entitlement test was seen on the start or register
  handlers in the simulator daemon (READ); what the device asks of the app cannot be read
  here.
- The extension builds the app's `RemoteMediaSessionRepresentable` and registers it
  (`0x0D…02`). `_registerNowPlayingSessionWithConfiguration:bundleIdentifier:pid:completion:`
  (`0x1000f7724`), READ:
  - needs a parent bundle id, a non-empty id, a valid payload and **at least one device**
    ("session does not contain any device"); at most 10 sessions an app; one session a
    device;
  - makes **a new origin**: `[[MROrigin alloc] initWithIdentifier:[MROrigin generateOriginIdentifier] type:1 displayName:firstDevice.name]`
    (type 1 is not local), a client with the extension's pid and bundle id and
    `parentApplicationBundleIdentifier` = the app, `[MRPlayer defaultPlayer]`;
  - wraps it in `MRDNowPlayingSessionExternalDevice`
    (`initWithConfiguration:routingContextIdentifier:playerPath:`, `0x1000f1478`): an
    `MRExternalOutputContextDataSource` of output devices made from the `MediaDevice`s,
    `registerOrigin:deviceInfo:`, `MRMediaRemoteSetNowPlayingClientForOrigin`,
    `MRMediaRemoteSetNowPlayingPlayer`, `MRMediaRemoteSetCanBeNowPlayingForPlayer(…, 1)`,
    command and queue callbacks that relaunch the extension;
  - asks for an update token, persists the session, schedules its lifetime.
- **So it is a separate origin presented as an external device (an endpoint, like an AirPlay
  target), not a player on the local origin.** READ.
- **State:** the extension publishes with `-[MRNowPlayingSession setNowPlayingInfo:policy:completion:]`
  (`0x1e1c33068`) → `MRMediaRemoteSetNowPlayingInfoForPlayer` on that path, and commands
  with `…SetSupportedCommandsForPlayer`. No explicit state. But this origin has no
  inference data source (section 0), so explicit and inferred both stay Unknown and the
  daemon returns the rate-derived state. **By construction the state is what the snapshot
  says.** READ for each half, INFERRED for the sum.
- **How often the extension runs:** per operation. Start, each `update(_:)`, each remote
  command, each playback-queue request, volume changes, and a token update, each a launch
  with a watchdog and then termination (log lines `Started %@ for %@ (timeout=…, pid=…)`,
  `Watchdog fired`, `Terminated extension process`). The session ends when its update
  token's lifetime elapses (`_lifetimeDeadlineForSession:`, `0x1000f4994`,
  "update token lifetime elapsed"). READ.
- **Becoming what the system shows:** `requestToBecomeSystemPrimary()` →
  `setActiveSessionIdentifier:<id>` → the same handler as section 3: the app must be
  frontmost, own the session, and the session must have output devices; then
  `MRUpdateActiveSystemEndpointRequest` moves the active system endpoint to the session's
  device. READ.
- **Gate:** the whole server exists only when `OSEligibility` domain **`mendelevium`**
  answers eligible (`0x1001e36b4`; `-[MRDMediaRemoteServer remoteSessionEligibilityMonitor:didChangeEligibility:]`,
  `0x1000e1820`, "creating / tearing down external session server"). READ. **Every iOS 27
  simulator on this Mac has it forced to not eligible, reason "Simulator"** (the devices'
  `data/private/var/db/os_eligibility/eligibility.plist`), so `start` and both
  `requestToBecomeSystemPrimary()`s fail there with error 5. READ. What the domain needs on
  a phone (region, account) is in `eligibilityd`, not read.
- **Where it shows:** not settled. `MediaDevice.DeviceType` has `.car`, and the daemon has
  `MRDDefaultAppVendedSessionOwnerResolver` and `MRDHostedRoutingController` paths for these
  sessions, but whether the lock screen, Control Center and CarPlay's template follow the
  active system endpoint to such an origin was not read. If the car's template resolves a
  path from the app's bundle id on the local origin, it will not land here.

---

## 5. How MusicKit's player gets an explicit state

- The only caller of `setPlaybackState:` in anything read is MediaPlaybackCore's
  `-[_MPCMediaRemotePublisher engine:didChangeToState:]` (`0x1ffe799b8`) and
  `engine:didChangeToItem:` (`0x1ffe79940`), on `_infoCenter` (+0x80) =
  `engine.initializationParameters.nowPlayingInfoCenter`. `becomeActive` (`0x1ffe78804`) →
  `-[MPNowPlayingInfoCenter becomeActive]` → `MRMediaRemoteSetNowPlayingPlayer`. READ.
- RemotePlayerService (strings and imports, READ): `-[MPCPlaybackEngine initWithPlayerID:]`,
  `becomeActive`, `MRMediaRemoteGetLocalOrigin`, `MRMediaRemoteSetParentApplication`,
  a per-host `initWithConnection:bundleID:pid:playbackEngine:`. `-[MPCPlaybackEngine start]`
  (`0x1ffea24c0`) calls `MRMediaRemoteSetParentApplication` when the client has a parent
  bundle id.
- Path on the device (log, READ):
  `LOCL ❯ com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes (pid) ❯ com.colbyr.ctunes`:
  the service's own client, parent application the host app, player id the host's bundle id.
- **It is the same public property, set in a process that holds
  `com.apple.mediaremote.set-playback-state`.** The parent-application call is private. An
  ordinary app reaches this player only by letting MusicKit play. INFERRED from the above.

---

## 6. `AVPlayer.setDisconnectedFromSystemAudio(_:)`

- `-[AVPlayer(AVPlayerAudioSessionParticipant) setDisconnectedFromSystemAudio:completionHandler:]`
  (`0x1d39b16c8`; blocks `0x1d39b177c`, `0x1d39b185c`), READ: stores the flag
  (`AVPlayerInternal` +0x158), calls `-[AVPlayer _setSuppressesAudioRendering:flag]`
  (`0x1d39aaa2c`, a pending FigPlayer property), fires the completion handlers, and does the
  same to the interstitial player. `_participatesInAudioSession` is the flag's inverse.
- So "disconnected" is "renders no audio"; nothing here stops the player or its timebase.
  INFERRED that the clock runs. **Whether a disconnected player still counts as a playing
  audio session is decided in MediaToolbox (FigPlayer), which is not among the binaries
  here. Not settled.** If it does not count, such a player in an `MPNowPlayingSession` is
  inferred Paused like any silent one.

---

## 7. Question C: ids, log lines, and what each player needs

| Route | Player id that reaches MediaRemote | Made by |
|---|---|---|
| `MPNowPlayingInfoCenter.default()` / `MPRemoteCommandCenter.shared()` | the default player (shows as the client alone, or `❯ player`) | first use |
| `MPNowPlayingSession(players:)` | a fresh `NSUUID` string per session, per launch | `initWithPlayers:` |
| NowPlaying `MediaSession` | the representable's `id`, as given | `MediaSession.init` |
| MusicKit | `RemotePlayerService/<app> ❯ <app bundle id>` | the service |
| `RemoteMediaSession` | a generated origin ❯ extension client (parent = app) ❯ default player | the daemon |

Lines to look for in `mediaremoted`:

- active player moved: `Set: … com.colbyr.ctunes … setting activePlayerClient from <…❯ A> to <…❯ B>`;
- a player created: `[MRDNowPlayingClient] Creating playerClient for …`;
- explicit state: `Set: <path> setting playback state from <…> to <Playing>`; inferred:
  `setting inferred playback state`;
- a rejected system-primary request: `[MRDNowPlayingSessionServer] Rejecting set ASE to local: …`,
  or `XPC message for MRXPCServiceNowPlayingSessions but server is not available`.

What each player needs to be switched to:

- **Nothing, as far as the switch goes.** Neither the client's predicate nor the daemon's
  handler looks at info, commands or state. READ.
- **For the switch to be useful, both need handlers and info.** After a switch the system
  reads info and sends commands to the active player, so whichever is active must have
  both. An `MPNowPlayingSession`'s player is "can be now playing" only with a handler on its
  own command center; a `MediaSession`'s always is. And once a second player exists, what
  the app writes to `MPNowPlayingInfoCenter.default()` belongs to a player that can no
  longer be active. READ for the parts, INFERRED for the consequence.
- A flip that names the already-active player sends nothing, so it has to alternate.

---

## 8. Configurations, ranked for "the app owns a player whose playing state is declared while the app's process is silent"

1. **`RemoteMediaSession` with a `RemoteMediaSessionExtension`.** The only public route
   where the state is declared by construction (section 4). Calls: an ExtensionKit extension
   at `com.apple.nowplaying.remote-media`; `RemoteMediaSession.start(attributes:)` with at
   least one `MediaDevice`; `update(_:)` on every change; `requestToBecomeSystemPrimary()`
   with the app in front. Confirm: `Registered session … with 1 device(s)`,
   `Updating system endpoint to …`. Against it: a separate origin shown as an external
   device, dead in the simulator, gated by an eligibility domain on the phone, needs the app
   frontmost to take over, and nothing read says the car's template looks at it.
2. **`MPNowPlayingInfoCenter.playbackState` on a session's center (or the default one).**
   `MPNowPlayingSession(players: [idle AVPlayer])`, `automaticallyPublishesNowPlayingInfo = false`,
   a handler on `session.remoteCommandCenter`, info on `session.nowPlayingInfoCenter`, then
   `.paused` followed by `.playing`, and `becomeActiveIfPossible`. Confirm:
   `setting playback state from <Paused> to <Playing>` on the app's own path. Lands in the
   simulator; about one in five that it lands on a phone (section 1). One device run settles
   it for good.
3. **Make the inferred state true instead of declaring one:** an `MPNowPlayingSession` over
   an AVPlayer that is really playing (silence), so the session's MX session counts as
   playing while MusicKit plays the music. Public, and the daemon's inference is keyed on
   exactly that id (section 0). Confirm: `setting inferred playback state … to <Playing>` on
   the session's UUID player. Not read: whether the app's own session playing interrupts
   RemotePlayerService's, and which inference branch a phone runs (`supportMultiplayerHost`,
   `supportNowPlayingPIP` are device settings). Needs a phone.
4. **Two non-default players and a flip** (sections 2A, 3B). Declares nothing, but it is the
   lever that works exactly as hoped: two `MPNowPlayingSession`s or two `MediaSession`s,
   alternate `becomeActiveIfPossible` / `requestToBecomeApplicationPrimary()`, look for
   `setting activePlayerClient from … to …`. Testable at the desk.
5. **NowPlaying `MediaSession` alone.** Cannot declare a state: it never sends one.

## 9. What these binaries cannot settle

- Whether the device daemon drops `SetPlaybackState` from an unentitled client: needs a
  device `mediaremoted`, or one device run with a forced change.
- What makes a phone eligible under `mendelevium`: `eligibilityd`, or
  `/private/var/db/os_eligibility/eligibility.plist` from the phone (a sysdiagnose has it).
- Whether a `RemoteMediaSession`'s origin is what CarPlay, the lock screen and Control
  Center draw: SpringBoard / CarPlay-side code not read here.
- Whether a player disconnected from system audio counts as a playing session: MediaToolbox.
- How the daemon decides "frontmost" (`-[MRDMediaRemoteServer frontmostClient]` calls a
  helper at `0x10015d8d4`, not read): matters for a system-primary request made from the car
  with the phone locked.

---

## 10. Question D: the players RemotePlayerService registers, and what moves its active one

**One player per host app, whichever front end is used. It is made active once, when the
service process first takes a connection. Nothing the host does afterwards changes it.**

- `-[MPRemotePlayerService listener:shouldAcceptNewConnection:]` (RemotePlayerService
  `0x100002068`…, main-queue block `0x1000021d4`), READ:

  ```
  bundleID = MSVBundleIDForAuditToken(connection.auditToken);   pid = connection.processIdentifier
  // block:
  [… setGlobalPrivacyClientWithAuditToken:connection.auditToken];
  [… setXPCHostApplicationIdentifier:bundleID];
  engine = service->_playbackEngine;                     // first ivar, +0x8
  if (engine == nil) {                                   // cbnz x0, 0x100002380 skips all of this
      engine = service->_playbackEngine = [[MPCPlaybackEngine alloc] initWithPlayerID:bundleID];
      [engine setDisableAutoPlay:YES];
      [engine start];
      [engine becomeActive];                             // → MRMediaRemoteSetNowPlayingPlayer
      MRMediaRemoteSetParentApplication(MRMediaRemoteGetLocalOrigin(), bundleID);
  }
  [engine setRemoteHostProcessAuditToken:connection.auditToken];
  [[MPRemotePlayerServiceConnection alloc] initWithConnection:connection bundleID:bundleID pid:pid playbackEngine:engine];
  ```
  The player id is the host's bundle id; the engine is kept on the service object and every
  later connection reuses it. That block is what the drive log shows as
  `setting activePlayerClient …` with `ParentAppBundleIdentifier changed … to <app>`.
- The service binary has no other MediaRemote call: its whole selector table holds
  `becomeActive` once and no stop, invalidate-engine, remove-player or resign. The rest is
  process assertions, a `BKSApplicationStateMonitor` handler
  (`reportUserBackgroundedApplication`) and `getServerEndpointWithReply:`.
  `_mediaServicesReset:` is an empty method (`0x1000014e4`: `ret`). READ.
- In MediaPlaybackCore the only route to `MRMediaRemoteSetNowPlayingPlayer` is
  `-[MPCPlaybackEngine becomeActive]` → `-[_MPCMediaRemotePublisher becomeActive]`
  (`0x1ffe78804`) → `-[MPNowPlayingInfoCenter becomeActive]`, and nothing inside
  MediaPlaybackCore calls the engine's `becomeActive`. It contains no
  `MRMediaRemoteRemovePlayer`. Engine state changes only call `setPlaybackState:` on the same
  player (section 5). READ (callers searched across the whole disassembly).
- The three front ends, READ:
  - `+[MPMusicPlayerController applicationMusicPlayer]` (`0x1e1ab462c`) is a tail call to
    `applicationQueuePlayer`: **one object**, a `dispatch_once` singleton, one connection.
  - MusicKit's `ApplicationMusicPlayer.shared` wraps **its own**
    `[[MPMusicPlayerApplicationController alloc] initWithClientIdentifier:MPMusicPlayerControllerClientIdentifierMusicKitApplicationPlayer queue:nil]`
    (MusicKit `+[MusicKit_SoftLinking_MPMusicPlayerController applicationMusicPlayer]`,
    `0x20a4fce5c`, also a once-only static).
  - Each controller opens its own `NSXPCConnection` to
    `com.apple.MediaPlayer.RemotePlayerService`
    (`-[MPMusicPlayerApplicationController _establishConnectionIfNeeded]`, `0x1e1ab2978`) and
    asks for the server endpoint.
- So an app that touches MusicKit's player and `MPMusicPlayerController`'s has two
  connections to one service process (`XPCService.ServiceType = Application`, one instance
  an app: INFERRED from the plist and from the service being written to reuse its engine),
  **one engine, one player, and no second `becomeActive`.** Starting playback on the other
  front end changes nothing in MediaRemote's player set.
- The host's other calls, READ:
  - `stop`, a new queue, `prepareToPlay`: `onServer:` calls to the in-service
    `MPCMusicPlayerControllerServer`; transport and queue only.
  - `beginGeneratingPlaybackNotifications` / `endGeneratingPlaybackNotifications`
    (`0x1e1ab16f0`, `0x1e1ab1790`): only `setWantsReverseProcessAssertion:` on the service.
  - Releasing a controller: `-[MPMusicPlayerApplicationController dealloc]` invalidates its
    connection, and the service's invalidation handler only drops the process assertion.
    Both public controllers are static singletons, so this cannot be reached anyway.
  - The app-side connection is cleared only from its own interruption and invalidation
    handlers and after a failed connect.
- **The one thing that repeats the event is a new service process**: a new pid is a new
  MediaRemote client, the old client's players unregister, and the first connection builds
  an engine and calls `becomeActive` again. The host has no call that ends the service; it
  happens when the system kills it (idle, memory, a crash). INFERRED.

**Verdict on the second route:** no public lever. The app cannot make the active player
change inside RemotePlayerService's client. The first route (two players under the app's own
client, sections 2A and 3B) is the one an app controls.
