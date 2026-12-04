# Supporting iOS 26: what ties the app to 27

**Status: looked at on 2026-11-30, not done.** The floor stays at 27.0.
This is what it would take, so the question doesn't need measuring again.

## Context

The project has been at `IPHONEOS_DEPLOYMENT_TARGET = 27.0` since
`a7eaad0` (2026-09-17, "Add Siri entities, the audio search query and
Play Audio"), before anything was released. Every version on the store
has required 27.0:

| Version | Build | Minimum iOS | Uploaded |
|---|---|---|---|
| 1.0 | 37 | 27.0 | 2026-10-31 |
| 1.0.1 | 1 | 27.0 | 2026-11-11 |
| 1.1.0 | 13 | 27.0 | 2026-11-24 |
| 1.2.0 (TestFlight) | 15 | 27.0 | 2026-11-30 |

So nobody on iOS 26 has ever been able to install it. The question came
up beside the conversion numbers in `notes/payments.md`: a phone that
hasn't taken 27 can't buy the app whatever the price.

One consequence worth having written down: **there is no older version
for the App Store to offer an iOS 26 phone.** When the app goes free,
nobody gets a "last compatible version" from before the trial existed.
That stops being true the day a build with a lower floor ships, which is
a reason to lower it in the same release as the trial or after, never in
one before it.

## Measured

Compiled against 26.0 with nothing else changed (Xcode 27.2):

```
xcodebuild -scheme ctunes -project App/ctunes.xcodeproj \
  -derivedDataPath build/DerivedData26 \
  -destination 'generic/platform=iOS Simulator' \
  IPHONEOS_DEPLOYMENT_TARGET=26.0 build
```

26 errors in 6 files, all "is only available in iOS 27.0 or newer", in
two places.

### 1. Siri's `.audio` app schema (19 errors)

| File | What is 27-only |
|---|---|
| `Siri/AudioEntities.swift` | `@AppEntity(schema: .audio.artist / .album / .song)` on `ArtistEntity`, `AlbumEntity`, `SongEntity`; `@AppEnum(schema: .audio.playbackAttributes / .queueInsertionLocation)` |
| `Siri/PlaylistEntity.swift` | `@AppEntity(schema: .audio.playlist)` on `PlaylistEntity` |
| `Siri/PlayAudioIntent.swift` | `@AppIntent(schema: .audio.playAudio)`, `.audio.warmupAudioQueueResult` |
| `Siri/AudioSearchQuery.swift` | `MediaIntents.AudioSearch` |
| `Siri/SiriDevHook.swift` | `AudioSearch`, debug only |

This is the layer that answers "play Loveless": the whole API arrived in
27, so an iOS 26 phone goes without it whatever is done.

### 2. Audio session interruptions in `AudioPlayer` (7 errors)

`observeInterruptions` and `handleInterruptionEnded` use the iOS 27
notifications: `AVAudioSession.didBecomeInactiveNotification` with its
`DeactivationContext`, and `resumptionRecommendationNotification` with
its `ResumptionContext` and `ResumptionRecommendation`. The seventh is
`AVPlayerItem.errorLog` read with `await`, which only feeds a log line.

This is the code that marks the player paused when Siri, a call or the
car's assistant takes the audio, and plays again after (`CLAUDE.md`, the
`AudioPlayer` paragraph).

### Everything else compiles for 26 as it is

The trial and StoreKit code, CarPlay, the widgets, downloads, the glass
button styles and `Observations`. The iPhone Duo layout is already
behind `#available(iOS 27.1, *)`, and `activateSession` already has a
pre-27 branch. PlexKit's own floor is iOS 18.

## What 26 would need

Not tried. This is the plan, and the parts marked unverified are guesses.

- **Mark the schema types `@available(iOS 27, *)`**: the four entities,
  the `AudioEntity` union, the two enums, `PlayAudioIntent`,
  `WarmupAudioQueueResult`, `AudioSearchQuery` and the three string
  queries beside it.
- **`PlaylistEntity` is the snag.** Play and Shuffle a playlist by name
  (`PlayPlaylistIntent`, `ShufflePlaylistIntent` in `AppShortcuts.swift`)
  are plain App Shortcuts that would work on 26, but their parameter is
  the schema entity. Either a second, schema-less playlist entity for
  the shortcuts, or those two shortcuts become 27-only as well.
  Unverified: whether the `appShortcuts` builder takes an availability
  check, and what the build's schema check and the `Metadata.appintents`
  extraction make of the split.
- **A pre-27 interruption path**: `AVAudioSession.interruptionNotification`,
  `.began` and `.ended` with `.shouldResume`, feeding the same
  `handleInterruptionBegan` and `handleInterruptionEnded`. Small, but it
  is the code the lock screen and a head unit depend on, and
  `interruptionNotification` reports differently enough (no source, so
  an interruption the app caused itself has to be told apart some other
  way) that it wants testing rather than trust.
- **The error log line** behind `#available`, or dropped on 26.

About a day of code. That is an estimate, not a measurement.

## Why it wasn't done

The code is the small part.

- **Nothing here can run it.** This Mac has the 27.0 and 27.1 simulator
  runtimes and no 26.
- **Both affected areas are the ones a simulator can't exercise**: Siri,
  and audio taken by a call or a car. It needs a phone on 26.
- **It is a second OS on every release** for one developer, in the two
  places that have already cost the most debugging.
- **The gain is unknown.** No figure for how many iPhones are still on
  26 was looked up, and App Store Connect's impressions don't say
  whether a phone that can't install was counted.

## When to look again

With the trial's release, if a phone on 26 is to hand: that is when
people are being sent to the listing, and "free to try" reaches further
with a lower floor. Otherwise when the store numbers after the price
change still point at reach rather than conversion.
