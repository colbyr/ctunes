# One engine per queue: MusicKit for the whole queue, native runs, or Apple-library files in AVPlayer

Researched 2026-11-25 (iOS 27.x current). Evidence is labelled **[doc]** Apple documentation or SDK declaration, **[report]** a developer or user report (dated; anything before 2024 is old and flagged), **[project]** this project's own measurements. Forum pages show month and year only. "Search summary" means the claim came from a search result digest and the page itself was not opened.

SDK paths used below:
- `MK` = `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.2.sdk/System/Library/Frameworks/MusicKit.framework/Modules/MusicKit.swiftmodule/arm64e-apple-ios.swiftinterface`
- `MP` = `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.2.sdk/System/Library/Frameworks/MediaPlayer.framework/Headers`
- Project notes = `/Users/colbyrabideau/src/ctunes/.claude/worktrees/apple-music-spike/notes/apple-music.md`

The three ideas: **(a)** play the library's tracks through MusicKit too (catalog match or iCloud Music Library copy); **(b)** hand MusicKit real multi-song runs and cross engines only at run boundaries; **(c)** play DRM-free Apple-library files in AVPlayer through `MPMediaItem.assetURL`.

## 1. What ApplicationMusicPlayer and applicationQueuePlayer can play, by which identifiers, and whether catalog and library items mix

### Takeaway
Both players accept catalog items and device-library items (uploads and synced files included, as `MPMediaItem`s or library `Song`s), but **one queue holding both kinds is the longest-running bug in the API**: reported in 2022, 2024 and again in July 2026, with one "fixed in iOS 18.1" report in between. Worse for idea (a): reports say the system swaps in the library copy of any catalog song the user owns, so an all-catalog queue turns mixed by itself when the user's own files are also in their iCloud Music Library.

### Cited Findings
- **[doc]** `ApplicationMusicPlayer.Queue` is built from any `PlayableMusicItem` (`init(for:startingAt:)`), from `Entry` values, or from `init(album:startingAt:)` / `init(playlist:startingAt:)` (iOS 16.4). `PlayableMusicItem` only requires `playParameters: PlayParameters?`, an opaque `Codable` struct. `Song`, `Track`, `Album`, `Playlist`, `Station`, `Playlist.Entry` conform. — `MK` lines 3172-3201, 3597-3612
- **[doc]** MediaPlayer has three queue descriptors: `MPMusicPlayerMediaItemQueueDescriptor` (an `MPMediaQuery` or `MPMediaItemCollection`, i.e. device-library items), `MPMusicPlayerStoreQueueDescriptor(storeIDs:)` (catalog ids) and `MPMusicPlayerPlayParametersQueueDescriptor`. `MPMediaItem.playbackStoreID` "Matches the id used by MPMusicPlayerController to enqueue store tracks". — `MP/MPMusicPlayerQueueDescriptor.h`, `MP/MPMediaItem.h` lines 196-199
- **[doc]** `MPMusicPlayerController` is "An object that plays audio media items from the device's Music app library"; `applicationQueuePlayer` "provides greater control over the contents of the queue and is the preferred player". — [Apple: MPMusicPlayerController](https://developer.apple.com/documentation/mediaplayer/mpmusicplayercontroller.md)
- **[doc]** `MusicLibraryRequest` on iOS "will not actually load data from the network. Instead, it will load items from the copy of the user's library that is stored on device", is "capable of fetching already downloaded content, supporting a fully offline experience", and library albums "are the same Album structure that you would get from one of our various catalog requests and have the same capabilities". — [WWDC22 session 110347](https://developer.apple.com/videos/play/wwdc2022/110347/)
- **[doc]** `MusicSubscription` exposes `canPlayCatalogContent`, `canBecomeSubscriber`, `hasCloudLibraryEnabled`; `MusicPropertySource` is `.catalog` or `.library`, used by `with(_:preferredSource:)`. — `MK` lines 3651-3655, 679-682
- **[report, Jul 2022, iOS 16 betas]** FB10967343: with one library song then one catalog song, "The player will play just the first song, then it acts as if the queue has ended"; "printing queue.entries shows just the number of items that were from the same source type". Failed the same way through `ApplicationMusicPlayer.Queue(for:)` and through `MPMusicPlayerPlayParametersQueueDescriptor`. No Apple reply. — [Forum thread 711209](https://developer.apple.com/forums/thread/711209)
- **[report, Jul-Sep 2024]** FB14491999: a mixed queue "will play only one kind of item (library or non-library) or will just stop playing when the next item is of a different kind", present on iOS 17 and iOS 18 beta 4; the reporter's own accepted answer: "Fixed in iOS 18.1 beta 5." — [Forum thread 760547](https://developer.apple.com/forums/thread/760547)
- **[report, Sep-Oct 2024, iOS 18.0]** A regression where a queue of catalog songs breaks "if at least one song that is added to the queue is also in to the Apple Music Library on the device": "the queue does not accept all the items, and only items that are in the Library are playable", `SystemMusicPlayer` no better, and `playbackStatus` reads `paused` while the song is audible. Apple asked for a bug report; FB15179078 "has identified a fix", not in iOS 18.0.1. — [Forum thread 764701](https://developer.apple.com/forums/thread/764701)
- **[report, Jul 2026]** FB23707746, a reply in the 2022 thread: the app passes a pure catalog `Song` array; "The system substitutes the local library item for any catalog ID the user owns, then fails on the mix it created"; `prepareToPlay` fails with `MPMusicPlayerControllerErrorDomain` code 6 or "Prepare queue failed with unexpected start item"; `Queue(for:)` with no start item "succeeds" while silently discarding every store-only song; called the same defect as FB10967343, "still unfixed on macOS 26.5.2". **Conflicts with the "fixed in iOS 18.1 beta 5" report above; the 2026 report is on macOS.** — [Forum thread 711209](https://developer.apple.com/forums/thread/711209); contradicted by [Forum thread 760547](https://developer.apple.com/forums/thread/760547)
- **[report, Oct 2026, tvOS 27.0]** Library songs fetched with `MusicLibraryRequest<Song>()` played for months, then some fail in `ApplicationMusicPlayer` and `SystemMusicPlayer` with `MPMusicPlayerControllerErrorDomain Code=6 "Prepare to play failed"` (underlying `NSCocoaErrorDomain 4099`) while another library song plays; the Music app and another third-party player play the failing song on the same device; the catalog equivalent plays. FB25227879; Apple Developer Support reproduced it on tvOS 27.0 (24J361). Library ids there are `i.`-prefixed (`i.ldDOAp0UrAa62J`). — [Forum thread 851981](https://developer.apple.com/forums/thread/851981)
- **[report, Feb 2026, iPadOS 26.4 beta]** Catalog songs that resolve fine fail to play on one device of four with `MPMusicPlayerControllerErrorDomain.6 "Failed to prepare to play"`, always the same ids, then work again a day later with no change. Apple did not say whether an app can rely on every catalog song playing. — [Forum thread 816964](https://developer.apple.com/forums/thread/816964)
- **[report, Aug 2021, old]** An Apple Frameworks Engineer showed converting `Track.playParameters` to `MPMusicPlayerPlayParameters` through `Codable` and appending to `applicationQueuePlayer`, as the way to put `MPMediaItem` and MusicKit items in one queue. — [Forum thread 687819](https://developer.apple.com/forums/thread/687819)
- **[report, Nov 2021, old, unanswered]** An uploaded iCloud Music Library song has no `catalogId` in the Apple Music API response; the poster could not play it through MusicKit for Android. — [Forum thread 694989](https://developer.apple.com/forums/thread/694989)
- **[report, search summary]** A forum answer says the album persistent id (`MPMediaItemPropertyAlbumPersistentID`) can be passed to `MusicLibraryRequest` filters under `\.id`; nothing equivalent was found for songs. — [Forum thread 708008](https://developer.apple.com/forums/thread/708008)

### Inferences
- Homogeneous queues are the only safe shape: all catalog (for songs the user does not own in their Apple library) or all device-library. Idea (a) by Sync Library puts library items next to the Apple Music catalog songs that prompted the whole exercise, which is exactly the mixed queue; idea (a) by catalog match stays homogeneous only if the user's files are *not* also in their iCloud Music Library.
- A library `Song` and an `MPMediaItem` are two views of the same on-device record, so the MediaPlayer route (`MPMediaItemCollection`) is the more direct one for uploads with no catalog id.

### Gaps
- No report found that states whether the mixed-queue defect is present or fixed on iOS 27.x specifically.
- No authoritative source on whether an uploaded, not-downloaded cloud item streams in a third-party app's player (the Music app does it); needs a device test.
- No confirmed mapping between a library `Song.id` and `MPMediaItem.persistentID` for songs.

## 2. How a native queue behaves when managed from outside

### Takeaway
A native queue is dependable when set once and left to play; it is fragile under frequent mutation. Insertion offers only "after current" and "tail", inserted entries are transient until the out-of-process engine resolves them, the end of the queue is a `.paused` with no notification, and AutoMix is not exposed to third parties (the SDK has only `none` and `crossfade`).

### Cited Findings
- **[doc]** `MusicPlayer.Queue.insert(_:position:)` takes `EntryInsertionPosition`, whose only cases are `.afterCurrentEntry` and `.tail`. `ApplicationMusicPlayer.Queue.entries` is a settable `RangeReplaceableCollection` and `MutableCollection`, so replace and reorder exist in the API; `currentEntry` is get/set; `Entry` has `isTransient`, `transientItem`, `startTime`, `endTime`. — `MK` lines 3193-3201, 3295-3307, 3341-3343, 3354-3372
- **[doc]** `Queue` is an `ObservableObject` and, from iOS 26.4, `Observable`; `affectsListeningHistory` (iOS 26.4): "If `false`, or the user has Settings > Music > Use Listening History set to off, this queue will not show up in the Music app's Recently Played." — `MK` (Queue extension); [Apple: affectsListeningHistory](https://developer.apple.com/documentation/musickit/musicplayer/queue/affectslisteninghistory.md)
- **[doc]** `ApplicationMusicPlayer.transition` (iOS 18, iOS only) is `MusicPlayer.Transition`: `.none` or `.crossfade(options:)` with an optional duration. No AutoMix case in the iOS 27.2 SDK. `State` has `repeatMode`, `shuffleMode` (`.songs`), `playbackRate`, `audioVariant`; `PlaybackStatus` includes `.interrupted`. — `MK` lines 3184, 3455-3461, 3541-3543
- **[doc]** MediaPlayer: `perform(queueTransaction:completionHandler:)` with `insert(_:after:)` and `remove(_:)`, `items: [MPMediaItem]`, `MPMusicPlayerControllerQueueDidChangeNotification`; `prepend` is "after the now playing item", `append` the end. — `MP/MPMusicPlayerApplicationController.h`, `MP/MPMusicPlayerController.h` lines 93-103
- **[report, Feb 2022, Apple Frameworks Engineer, old]** An inserted entry "remains transient until ApplicationMusicPlayer gets notified by the playback engine of the new state of the queue"; an inserted album is replaced asynchronously by one entry per track; inserting right after a transient entry logs "Inserting entries at the beginning of the queue because previous entry … is unexpectedly transient"; the engineer's own workaround ("avoid inserting new entries right after an existing Entry that has isTransient set to true") is "not a satisfactory answer". `objectWillChange` fires on every change including resolution. — [Forum thread 701326](https://developer.apple.com/forums/thread/701326)
- **[report, Jul 2022, old]** FB10967076: `.insert` on the queue raised "Publishing changes from background thread" from a `@MainActor` caller. — [Forum thread 711209](https://developer.apple.com/forums/thread/711209)
- **[report, Sep 2021, Apple Frameworks Engineer, old]** End of queue on `applicationQueuePlayer`: "the player goes back to .paused state when it reaches the end of the playback queue is actually the intended behavior"; "it would return to the beginning of the queue, but leave it .paused". No end-of-song or end-of-queue notification exists; FB6489728 (2019) is unresolved; developers use heuristics that break when "Skip" is pressed on the lock screen (Oct 2022); a spurious INTERRUPTED state after `play` on iOS 18 (Jan 2025). — [Forum thread 687819](https://developer.apple.com/forums/thread/687819)
- **[report, search summaries, not opened]** `perform(queueTransaction:)` takes seconds to iterate items (2021); an iOS 17 beta `append`/`prepend` bug with a crash, FB13010449, fixed in a later beta (2023); "ApplicationMusicPlayer stops with error after skipping quickly over playlist entries"; library albums played out of order on iOS 16.6 and 17 while catalog albums were fine; `applicationQueuePlayer` stopping in the background "after exactly 30 songs" (2019, old); `currentPlaybackRate` "no longer working in iOS 26.0". — [682064](https://developer.apple.com/forums/thread/682064), [736032](https://developer.apple.com/forums/thread/736032), [771700](https://developer.apple.com/forums/thread/771700), [733008](https://developer.apple.com/forums/thread/733008), [126425](https://developer.apple.com/forums/thread/126425), [801861](https://developer.apple.com/forums/thread/801861)
- **[report, Jul-Nov 2025]** Whether AutoMix reaches MusicKit apps was asked and never answered by Apple; a later question notes AutoMix may not apply to skip presses. Apple's support text scopes AutoMix to "music from the Apple Music catalog" on iOS 26 and later (search summary). — [Forum thread 792669](https://developer.apple.com/forums/thread/792669)
- **[project, Nov 2026, iOS 27]** `Queue(entries, startingAt:)` was not honoured for three entries of one song; `currentEntry` lags `skipToNextEntry()` returning by ~20ms; `skipToNextEntry()` can return without moving right after a queue replaced one still playing; at the end MusicKit resets `playbackTime` to 0 and then reports `.paused` ~0.2s later; status walks stopped → paused → playing at load; shuffle and repeat are MusicKit's own state unless forced off. — Project notes, "Problems" 3 and 4

### Inferences
- For idea (b) the reliable recipe is: build each run's queue whole (`Queue(for: songs, startingAt:)` or `Queue(album:startingAt:)`), never insert into it, and rebuild it when the user reorders or uses Play Next. Each rebuild is a queue swap while playing, which is the case the project saw `skipToNextEntry()` drop.
- Gapless within an Apple Music album is plausibly better inside one native queue than across queues of one, but no source confirms gapless behaviour for `ApplicationMusicPlayer`.

### Gaps
- No source found on gapless playback in `ApplicationMusicPlayer` on iOS 26 or 27, nor on whether the user's Music-app AutoMix or crossfade setting leaks into a third-party queue.
- No developer write-ups from Marvis, Soor, Albums or Longplay about queue mutation were found in this pass.

## 3. Matching a personal library to the Apple Music catalog

### Takeaway
ISRC lookup exists and is exact where it applies, but the server library has no ISRCs to feed it: Plex exposes at best a MusicBrainz recording id, and only about 14% of MusicBrainz recordings carry an ISRC. Realistic matching is metadata search (artist, album, title, duration), which the prototype already does for hiding duplicates. No published hit rate for ordinary libraries was found.

### Cited Findings
- **[doc]** `GET https://api.music.apple.com/v1/catalog/{storefront}/songs?filter[isrc]=…`. Apple's own example returns **four** catalog song ids for one ISRC in `meta.filters.isrc`, so an ISRC does not select one edition. — [Apple Music API: Get Multiple Catalog Songs by ISRC](https://developer.apple.com/documentation/applemusicapi/get-multiple-catalog-songs-by-isrc.md)
- **[doc]** In MusicKit the catalog `SongFilter` has `id` and `isrc` (`MusicCatalogResourceRequest<Song>(matching: \.isrc, equalTo:)` or `memberOf:`), and `AlbumFilter` has `upc`. — `MK` lines 844-847, 2068-2071, 2940-2941
- **[report, 2019-2020, old; search summaries]** ISRC lookup "doesn't always give results"; a near-identical ISRC existed for the same song; a compilation track carries a different ISRC from the best match; the `isrc` attribute is not returned for tracks coming from a library or playlist list; songs are missing in some storefronts. — [119222](https://developer.apple.com/forums/thread/119222), [132606](https://developer.apple.com/forums/thread/132606), [716866](https://developer.apple.com/forums/thread/716866)
- **[report, Aug (year not shown)]** A cross-service matching write-up: "Labels mint a fresh ISRC for every commercial variant of a recording"; "Regional releases sometimes get their own"; "A reissue through a new distributor often gets one even when the audio is bit-identical"; the same ISRC is sometimes attached to two different tracks; duration is used "as a tiebreaker"; "Titles are massively reused" so artist agreement is required. It gives no match rates. — [dev.to: Matching 90M music tracks](https://dev.to/christiaanrc/matching-90m-music-tracks-across-six-platforms-isrcs-fuzzy-matching-and-what-breaks-1hn)
- **[doc]** Rate limits: the API "limits the number of requests your app can make using a developer token within a specific period of time" and answers `429 Too Many Requests`; no threshold is published (search summary of Apple's pages); forum questions about the numbers are unanswered. — [Apple: HTTP status codes](https://developer.apple.com/documentation/applemusicapi/http-status-codes.md), [Forum thread 699396](https://developer.apple.com/forums/thread/699396)
- **[project]** Fixture tracks from the server carry `guid: plex://track/…`, `parentGuid`, `grandparentGuid`, and no ISRC or MusicBrainz key. The source says "Plex rarely carries an ISRC or a UPC". — `/Users/colbyrabideau/src/ctunes/.claude/worktrees/apple-music-spike/Tests/PlexKitTests/Fixtures/tracks.json`, `/Users/colbyrabideau/src/ctunes/.claude/worktrees/apple-music-spike/Sources/PlexKit/AppleMusicSource.swift` line 122
- **[report, 2023-2025, Plex forum; search summaries]** `/library/metadata/{ratingKey}` includes the item's MusicBrainz id in a `Guid` field "if it exists", in the form `mbid://<uuid>`; `includeGuids` can be added to other requests; the track id follows the MusicBrainz *recording*, not the release. No ISRC field is mentioned anywhere. — [Plex forum: Include MBIDs in more API responses](https://forums.plex.tv/t/include-mbids-in-more-api-responses/925119), [Plex forum: includeGuids](https://forums.plex.tv/t/implemented-add-includeguids-url-parameter-to-return-external-guids/735620), [Plex forum: MBID in the database](https://forums.plex.tv/t/is-the-musicbrainz-id-or-guid-available-in-the-plex-metadata/844741)
- **[report, search summary]** MusicBrainz statistics, 2026-02-14 snapshot: 5,424,796 of 37,873,093 recordings have ISRCs, about 14.3% (10.9% in April 2024). The MusicBrainz API can include ISRCs for a recording. — [MusicBrainz statistics mirror](https://brainz.musichoarders.xyz/statistics), [MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API)
- **[report, 2012-2023, old]** Apple's own matching (iTunes Match, iCloud Music Library) has swapped explicit for clean and studio for live; Apple moved Apple Music subscribers from metadata matching to audio fingerprinting in July 2016. — [Apple Community: explicit/clean](https://discussions.apple.com/thread/3645896), [Apple Community: wrong songs, 2023](https://discussions-cn-prz.apple.com/thread/255302167), [MacRumors, 2016-07-18](https://www.macrumors.com/2016/07/18/apple-music-itunes-match-audio-fingerprint/)
- **[project]** The prototype already folds names for matching (`MusicMatch`: case, accents, "The", "&", edition brackets and suffixes) and "errs toward showing a duplicate, never toward hiding something not owned". — Project notes, "The prototype"

### Inferences
- The MusicBrainz bridge (Plex `mbid://` → recording → ISRC → `filter[isrc]`) can only help the minority of tracks that Plex matched to MusicBrainz *and* whose recording has an ISRC there; it needs one extra request per track to a third service. It is a precision booster on top of search, not the main path.
- For *playing a substitute*, the tolerance is the opposite of the prototype's current rule: a wrong remaster or a clean edit played in place of the owned file is a visible error, so only confident matches (album UPC or album-level track list agreement plus duration within a couple of seconds) should be swapped, and the rest stay on AVPlayer.
- Because one ISRC returns several catalog songs, the album has to be chosen too (matching album title or UPC), or Now Playing shows a compilation's cover.

### Gaps
- No published or reported hit rate for matching an ordinary personal library to the Apple Music catalog was found; it has to be measured on the real library.
- MusicBrainz's ISRC share is over all recordings; the share for a typical owned library is unknown.
- Apple Music API rate thresholds are unpublished.

## 4. Sync Library / iTunes Match as a bridge

### Takeaway
Putting the same files into the user's iCloud Music Library makes them visible to `MusicLibraryRequest` and `MPMediaQuery` and playable by Apple's player, but at a high price: a second copy of the library kept on a Mac or PC, a 100,000-song and 200 MB cap, lossless files reduced to 256 kbps AAC, and a queue that then mixes library items with catalog songs, the bug in section 1. Linking a cloud item back to a server track is metadata matching again.

### Cited Findings
- **[doc]** Sync Library needs an Apple Music subscription ("You must be an Apple Music subscriber to access your music on your other devices using Sync Library"). Limits: "Up to 100,000 songs, not including songs (or music videos) purchased from the iTunes Store; files can be no larger than 200MB". "Matched songs (songs available in the iTunes Store, whether or not you purchased them there)" are kept "at iTunes Plus quality (256kbps DRM-free AAC) and other songs at their original quality." — [Apple Music User Guide for Mac](https://support.apple.com/en-gb/guide/music/musa3dd5209/mac)
- **[doc, older Apple support text, via search summary]** "Song files longer than two hours in length won't upload"; DRM songs "won't match or upload … unless your computer is authorized"; "If you have songs encoded in ALAC, WAV, or AIFF formats, we create an AAC 256Kbps version and upload it … Your original music file remains untouched on your Mac or PC"; AAC or MP3 files "that don't meet certain quality criteria aren't matched or uploaded". — [Apple Support HT205919](https://support.apple.com/en-mide/HT205919)
- **[doc, published 2025-05-28]** iTunes Match (no Apple Music subscription needed) "uploads your music library from the Apple Music app on your Mac or PC" and "automatically scans your music library for matches"; it "isn't a back up service"; subscribing is done in the Music app on a Mac or PC; it renews yearly. — [Apple Support: Subscribe to iTunes Match](https://support.apple.com/en-bn/HT204146)
- **[report, 2015-2022, old]** A song is ineligible if it "was encoded at 96 Kbps or less" (an Apple Community reply quoting Apple). — [Apple Community thread 8160391](https://discussions.apple.com/thread/8160391)
- **[report, Nov 2024]** Past 100,000 songs the library stops syncing and users see Sync Library switch itself off. — [Apple Community thread 256106591](https://discussions.apple.com/thread/256106591)
- **[report, 2015, old; search summary]** Albums often match partially ("about two out of 10 tracks get uploaded"); matched tracks are 256 kbps AAC, uploaded ones keep their format. — [Macworld: Fixing iTunes Match's quirks](https://www.macworld.com/article/2925577/ask-the-itunes-guy-fixing-itunes-matchs-quirks.html)
- **[doc]** A third-party app reads the result with `MusicLibraryRequest` (on-device copy, offline capable, `includeOnlyDownloadedContent`) or `MPMediaQuery` (`isCloudItem`, `hasProtectedAsset`, `persistentID`, `playbackStoreID`). `LibrarySongFilter` offers only `id`, `albums`, `artists`, `genres`, `albumTitle`, `artistName`, `composerName`, `title`; sort properties add `duration`, `trackNumber`, `discNumber`, `playCount`, `lastPlayedDate`, `libraryAddedDate`. There is no ISRC or file-hash filter. — `MK` lines 158-162, 2092-2112; `MP/MPMediaItem.h`
- **[doc]** `MusicLibrary` offers `add`, `add(_:to:)`, `createPlaylist`, `edit`; there is no API to download or upload a file. — `MK` lines 404-431
- **[report]** Apple Music subscribers can get protected copies of music they own: making a purchased song available offline in the Music app by default, "you're not getting the DRM-free version of the song you paid for" (Capo support page, undated); Anytune's support says the Music app "sometimes downloads protected files" for songs bought, matched or uploaded, cured by turning off sync and syncing from a computer (search snippet only; the page returned 403). — [Capo: Fixing Music Imports](https://www.supermegaultragroovy.com/products/capo/support/fixing-music-imports.html), [Anytune support article](https://anytune.zendesk.com/hc/en-us/articles/4410003256973)
- **[report, Oct 2026]** Some library songs fail to prepare in third-party players on tvOS 27 while the Music app plays them (section 1). — [Forum thread 851981](https://developer.apple.com/forums/thread/851981)

### Inferences
- Setup for the user: add the server's music folder to Music on a Mac (or Apple Music for Windows) with Sync Library on, wait for the match and upload, and repeat for every new album. A server on a NAS has no Music app, so this is a manual second library.
- Since the cloud copy is made from the same tagged files, title, artist, album, disc and track number and duration should agree closely with the server's, so the link is easier than catalog matching; it is still inferred, not an identifier.
- A matched cloud item may carry a catalog id (`playbackStoreID`) and an upload does not, which is the "system substitutes the library item" ingredient of the 2026 mixed-queue report.
- The bridge gives the Music app everything the server gives the app already (the user's own files, streamed), minus lossless, so its only purpose would be the single engine.

### Gaps
- Not verified: whether an uploaded, not-downloaded track streams in `applicationQueuePlayer` or `ApplicationMusicPlayer` on iOS 27, and whether `playbackStoreID` is empty for uploads.
- The current wording of the two-hour and bitrate rules was not found on a current Apple page; the quotes are from older support text.

## 5. MPMediaItem.assetURL with AVPlayer

### Takeaway
`assetURL` is documented in one sentence and its nil cases are folklore: it is non-nil for DRM-free files physically on the device (computer-synced files, downloaded iTunes Plus purchases, downloaded iTunes Match tracks) and nil for Apple Music subscription items and anything cloud-only. The flags that should tell them apart have been wrong in several releases. It never covers an Apple Music catalog song, so it cannot serve the gap-filling case at all.

### Cited Findings
- **[doc]** `assetURL`: "A URL pointing to the media item, which you can use to create an AVAsset object or other URL-based AVFoundation object." Nothing on nil cases, DRM or background use. — [Apple: assetURL](https://developer.apple.com/documentation/mediaplayer/mpmediaitem/asseturl.md)
- **[doc]** `assetURL` is nullable (iOS 8); `isCloudItem` and `hasProtectedAsset` (iOS 9.2) are filterable properties. — `MP/MPMediaItem.h` lines 148-158
- **[report, 2015, old]** "only the Apple Music item" returns nil; an item "downloaded from iTunes Match returns the assetURL without any problems". — [Forum thread 7791](https://developer.apple.com/forums/thread/7791), [Forum thread 5613](https://developer.apple.com/forums/thread/5613)
- **[report, old Stack Overflow mirror]** Items with `isCloudItem == true` had nil `assetURL` while `hasProtectedAsset` was false. — [Stack Overflow mirror](https://kiwix.lema.org/stackoverflow.com_en_all_2023-11/questions/44402143/how-to-resolve-when-mpmediaitem-asseturl-is-nil)
- **[report, 2019, old]** On iOS 13 beta 8 `hasProtectedAsset` and `isCloudItem` always returned NO. — [Forum thread 121892](https://developer.apple.com/forums/thread/121892)
- **[report, Aug-Sep 2023, iOS 17 betas]** `AVAudioFile` on the `assetURL` of purchased songs failed (`ExtAudioFileOpenURL` error -54; "URL type ipod-library isn't supported"), "affecting other apps on the App Store"; a user reported it fixed in beta 8. No Apple reply. — [Forum thread 734937](https://developer.apple.com/forums/thread/734937)
- **[report, Jun-Aug 2024]** `MPMediaQuery` returns some recently played Apple Music downloads whose `hasProtectedAsset` "always return false" and which cannot be played; another developer sees the opposite, local downloads missing from results. No Apple reply. — [Forum thread 757432](https://developer.apple.com/forums/thread/757432)
- **[report, 2025, search summary]** On iOS 26 beta 3 an app crashed at `scheduleFile` playing a music-library file through `AVAudioEngine`; a 2024 thread is titled "Issue with AVAsset access in iOS 18 beta". — [Forum thread 793455](https://developer.apple.com/forums/thread/793455), [Forum thread 758691](https://developer.apple.com/forums/thread/758691)
- **[report, Feb 2024, unanswered]** MusicKit's `Song.url` "seems to be nil" for local DRM-free tracks; `MPMediaItem.assetURL` is the only route to the file on iOS. — [Forum thread 746946](https://developer.apple.com/forums/thread/746946)
- **[report]** Apps built on it are practice and transcription tools that need samples (Capo, Anytune), and both document that Apple Music subscribers' downloads come down protected (section 4). DJ apps reach the Apple Music catalog through a separate partner integration launched March 2025 (djay, Serato, rekordbox, Engine DJ), not through `assetURL` or public MusicKit. — [Capo: Fixing Music Imports](https://www.supermegaultragroovy.com/products/capo/support/fixing-music-imports.html), [MacRumors, 2025-03-25](https://www.macrumors.com/2025/03/25/dj-with-apple-music/)

### Inferences
- An `ipod-library://` URL in an `AVPlayerItem` plays under the app's own audio session, so background playback, `AVQueuePlayer` and the existing hand-advanced queue should treat it like a local file; no source states this for iOS 26 or 27.
- Every item must be validated at load (`assetURL != nil`, then the item actually reaching `.readyToPlay`), because the flags are unreliable; the app already rebuilds or skips an item that fails.
- For a user whose own files are on the media server, DRM-free files in the Apple library are mostly the same music twice. The marginal content is iTunes Store purchases never copied to the server.

### Gaps
- No report found on `assetURL` behaviour on iOS 27 specifically.
- Whether a not-yet-downloaded purchased or matched item can be fetched by a third-party app: no API found for it (see section 4), not tested.

## 6. Product shape of (b): one source at a time with an explicit switch

### Takeaway
No write-up of an iOS app that runs "one source at a time with an explicit switch" was found, so (b) has no documented precedent to copy. What is documented is that an app with two now-playing clients is exactly the case iOS 27's CarPlay template mishandles, so fewer crossings help the audio but do not fix the car's display.

### Cited Findings
- **[doc]** With an application music player "the system sends these commands as remote control events to your app, but you don't provide code to handle them. The framework receives and handles the remote control events." — [Apple: MPMusicPlayerController](https://developer.apple.com/documentation/mediaplayer/mpmusicplayercontroller.md)
- **[report, Sep-Nov 2026, iOS 27 through 27.2.1]** A hybrid app (own audio plus `ApplicationMusicPlayer`) has two MediaRemote clients. The lock screen and the CarPlay dashboard follow the active one; "My CPNowPlayingTemplate does not. It stays on whichever client it was on when the change happened, so during an Apple Music track the car shows my own (now stale) entry with the clock frozen and a play glyph while music is audible; in some sessions the reverse, where my own audio after a track gets a blank template whose play presses are delivered to MusicKit's empty player and interrupt playback." On iOS 26.6.1 the same build's template followed the active client. FB24840951 and FB25020681; no Apple reply; still reported on iOS 27.2.1. `MPNowPlayingSession` "accepts only AVPlayer instances"; the only thing that moved the car was "republishing my own entry once a second as a new content item", which leaves the play/pause glyph wrong. — [Forum thread 847151](https://developer.apple.com/forums/thread/847151)
- **[doc]** `MPNowPlayingSession(players: [AVPlayer])` takes only `AVPlayer`s; `CPNowPlayingTemplate.allowsMiniPlayer` is new in iOS 27. — `MP/MPNowPlayingSession.h` lines 37-38, `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.2.sdk/System/Library/Frameworks/CarPlay.framework/Headers/CPNowPlayingTemplate.h` line 90
- **[report, App Store listings, search summary]** One player "works with your local music library or as an alternative Apple Music player" and offers several queues; another lists NAS, cloud drives, local files and streaming services in one interface. Neither listing says how a queue mixing the two behaves. — [Mixtapes listing](https://apps.apple.com/app/id1571885606), [Primuse listing](https://apps.apple.com/sa/app/primuse/id6761675450)
- **[project]** In the prototype Apple Music appears as whole albums on an artist's shelf, as albums and songs in search, and a song tapped plays its album from that song; it is in no mix. The handoff costs ~0.8s into MusicKit and each one risks the background takeover (3a). — Project notes, "The prototype", "Findings"

### Inferences
- The prototype's entry points already produce long runs: an Apple Music album played from its page is one run of 10 or so songs with no crossing at all. Per-track crossings come from Play Next / Add to Queue of single songs and from any future mix or shuffle across sources; the spread shuffle by artist then album would interleave sources as often as it can.
- Within a run: next, previous and end-of-track are MusicKit's (remote-command failure gone inside the run, no session fight, no background takeover). At the run's edges the same four problems return, once per run instead of once per song.
- The price is authority over the queue: Up Next has to be mirrored into MusicKit's queue and rebuilt on every reorder, Play Next of a server track in mid-run splits the run, and repeat and shuffle have to be translated rather than forced off.
- A stricter product rule (an Apple Music album or playlist replaces the queue; server tracks cannot be added to it, and vice versa) removes crossings entirely except on a user's tap, when the app is in the foreground and the takeover is allowed. It gives up the stated goal of mixing.

### Gaps
- No evidence on how existing multi-source iOS players handle the boundary; listings do not say and no developer post was found.
- Untested: whether a remote "next" on the last song of a native run reaches the app, or stalls in MusicKit as it did with a queue of one.

## 7. Offline and cellular

### Takeaway
The server path is the only one the app can make work offline on purpose (pins, cache). Anything played through MusicKit is offline only if the Music app already downloaded it, a third-party app cannot trigger that download, and failure surfaces as a generic "prepare to play" error rather than a reason.

### Cited Findings
- **[doc]** `MusicLibraryRequest` reads the on-device library and supports "a fully offline experience"; `includeOnlyDownloadedContent` restricts to downloaded items. — [WWDC22 session 110347](https://developer.apple.com/videos/play/wwdc2022/110347/); `MK` line 162
- **[doc]** No download API: `MusicLibrary` has only `add`, `add(_:to:)`, `createPlaylist`, `edit`. — `MK` lines 404-431
- **[doc]** Error surface: `prepareToPlay()`, `play()`, `skipToNextEntry()` are `async throws`; `MPErrorCode` lists `networkConnectionFailed` (3), `cloudServiceCapabilityMissing` (2), `notFound` (4), `requestTimedOut` (7); `MusicSubscription.Error` has `permissionDenied`, `privacyAcknowledgementRequired`. — `MK` lines 3269-3282, 3669; `MP/MPError.h`
- **[report, 2026]** What developers actually receive for an unplayable song is `MPMusicPlayerControllerErrorDomain` code 6, "Failed to prepare to play", for both catalog and library songs, with no cause. — [Forum thread 816964](https://developer.apple.com/forums/thread/816964), [Forum thread 851981](https://developer.apple.com/forums/thread/851981)
- **[report, 2022-2025, Music app users]** Downloaded songs sometimes refuse to play in Airplane Mode until the phone has been online again. — [Apple Community thread 253479454](https://discussions.apple.com/thread/253479454)
- **[project]** "only what the Music app downloaded plays offline"; a muted song under screen capture still reports playing, with nothing in the API saying so. — Project notes, "Beyond playback", "Problems" 2

### Inferences
- Under idea (a) a queue routed through MusicKit loses the app's offline answer for tracks the server library has pinned: the pinned file is in the app's container and MusicKit cannot play it. Offline, (a) must fall back to AVPlayer for every track, which is the app's present behaviour.
- `assetURL` items under (c) are local files by definition and play with no connection.
- Cellular streaming quality and whether streaming on cellular is allowed for MusicKit playback follow the user's Music settings, not the app's per-device streaming quality; this is assumed, not sourced.

### Gaps
- No source found for what `ApplicationMusicPlayer` throws or reports when a catalog song is asked for with no connection, or when it runs out of buffer mid-song.

## 8. Per idea: which of the four failures go away, and what it costs

### Takeaway
(a) is the only idea that removes engine switching for a mixed queue, and only for the tracks that match confidently, at the cost of the server's files, cache, pins and quality settings for that queue. (b) cuts the number of crossings rather than removing them and suits how the prototype already surfaces Apple Music. (c) is technically the cleanest and covers almost none of the content the feature is for.

### Cited Findings
- **[project]** The four failures: the two non-mixable sessions interrupt each other (1); while MusicKit plays, remote commands go to `RemotePlayerService`, not the app (3); in the background `AVPlayer` cannot take the audio back from MusicKit (3a); CarPlay's Now Playing reads the app's own player and shows an Apple Music song as paused (6). — Project notes, "Problems"
- **[report, Sep-Nov 2026]** The CarPlay template defect is tied to an app having two now-playing clients and is filed against iOS 27 (FB24840951). — [Forum thread 847151](https://developer.apple.com/forums/thread/847151)
- **[doc]** For an application music player the framework, not the app, handles remote commands. — [Apple: MPMusicPlayerController](https://developer.apple.com/documentation/mediaplayer/mpmusicplayercontroller.md)
- **[report, 2022-2026]** Mixed library-plus-catalog queues stop at the boundary, and owned catalog songs are swapped for library items. — [Forum thread 711209](https://developer.apple.com/forums/thread/711209), [Forum thread 764701](https://developer.apple.com/forums/thread/764701)
- **[doc]** `affectsListeningHistory = false` (iOS 26.4) keeps a queue out of the Music app's Recently Played. — [Apple: affectsListeningHistory](https://developer.apple.com/documentation/musickit/musicplayer/queue/affectslisteninghistory.md)
- **[doc]** Matched cloud copies are 256 kbps AAC; lossless uploads are converted to 256 kbps AAC. — [Apple Music User Guide for Mac](https://support.apple.com/en-gb/guide/music/musa3dd5209/mac), [Apple Support HT205919](https://support.apple.com/en-mide/HT205919)

### Inferences
**(a) Whole queue through MusicKit, library tracks resolved to catalog songs.**
- Removes: the session fight, the background takeover (AVPlayer never plays during that queue), and, if a real multi-song queue is handed over, the remote-command problem. CarPlay's display is *unknown*: with the app publishing no now-playing info of its own for that queue, the template may follow MusicKit's client, but the iOS 27 report says the template host is not told about that client at all. This is the same untested toggle the project notes list.
- Coverage: every library track in the queue must match, or the queue still crosses engines at each unmatched track. No hit rate was found; live recordings, bootlegs, vinyl rips, out-of-catalog releases and anything regional will not match. It applies only when the queue contains Apple Music songs, so a pure-library queue is untouched.
- Costs: the server's lossless files and the user's exact edition (replaced by Apple's, possibly a remaster or clean edit); the transcoder, stream quality cap, prefetch window, cache and pins (so no offline for that queue); server play counts and On Rotation unless the app reports the play to the server itself for the matched track; hearts and vetoes need the server key carried beside the catalog id; plays land in the user's Apple Music history unless `affectsListeningHistory` is turned off; silent mute under screen capture applies to the user's own music too; and exposure to the code-6 and mixed-queue defects if the user's files are also in their iCloud Music Library.
- By Sync Library instead of the catalog: same removals, but the queue is library items plus catalog songs (the defect in section 1), and the user has to maintain a second library within the 100,000-song and 200 MB limits. Not recommended on the evidence.

**(b) Native runs, crossing only at run boundaries.**
- Removes nothing outright; it divides the frequency of the session handoff and the background takeover by the run length, and makes next, previous and track end native inside a run. CarPlay's display stays wrong during every Apple Music run (the app still has two clients).
- Coverage: complete for whole Apple Music albums and playlists played from their own page (the prototype's shelf and search album paths); poor for single songs queued among server tracks and for any shuffled mix.
- Costs: the queue is mirrored into MusicKit and rebuilt on reorder, with the transient-entry and dropped-skip hazards; shuffle and repeat need translating; the run's last track still needs the end detection and padding the spike built. None of the server-side features are lost, since server tracks stay on AVPlayer.

**(c) DRM-free Apple-library files through `assetURL` in AVPlayer.**
- Removes all four failures for the items it covers, since they play in the app's own engine.
- Coverage: none of the Apple Music catalog (the gap-filling content); only files on the device that are purchased, matched-and-downloaded or computer-synced, and for an Apple Music subscriber even those may arrive protected. For someone whose music is already on the server this is near zero new content.
- Costs: a second library reader with unreliable flags, no stream fallback, no way to trigger a download.

**Combination that the evidence supports:** keep the two-engine queue, apply (b)'s rule where it is free (an Apple Music album or playlist played whole is one native queue), and treat (a) as an optional "play this queue from Apple Music" mode only after measuring the match rate on the real library and testing the CarPlay display with the app's own now-playing info cleared.

### Gaps
- The match rate of the actual library against the catalog, which decides whether (a) is worth building, is unmeasured.
- Whether CarPlay's template shows MusicKit's client correctly on iOS 27 when the app has published nothing is untested and unreported.
- Whether the mixed-queue substitution happens on iOS 27 for a user with Sync Library on needs a device test with an owned song in an all-catalog queue.
