# Existing iOS apps that combine Apple Music playback with other audio, and how each does it

Researched 2026-11-25 (iOS 27.2.1 current). Method notes for the report writer:

- Forum posts and App Store listings were read through a fetch tool that summarises pages. Quotes below are as that tool returned them; App Store listings were returned as short excerpts, not full text.
- "Developer-stated" means the developer or Apple said it in the cited page. "Inferred" items are in the Inferences blocks only.
- Nothing here was tested on a device by me.

## 1. Which apps interleave Apple Music catalog songs with non-Apple audio in a single queue?

### Takeaway

**I found no shipping app that is documented, by its developer or by a reviewer, to interleave DRM Apple Music catalog tracks with AVPlayer-played tracks in one queue with lock screen, background and CarPlay all working.** Every app that looks like "one queue" is single-engine (everything goes through MusicKit/MediaPlayer, or everything goes through the app's own engine under a private DJ licence); the few developers who say they run two engines under one queue report the same failures the spike measured, and none reports a clean fix.

### Cited Findings

**Pattern A: Apple-Music-only clients. One engine (MusicKit / MediaPlayer). "Local" music means the device's Music library, played by the same engine.**

- Marvis Pro: the listing says "It is required to have the Music app installed on your device to use Marvis" and "For Apple Music & iTunes Library"; no other audio source is offered. — [App Store: Marvis Pro](https://apps.apple.com/us/app/marvis-pro/id1447768809)
- Soor: "App only works with Apple Music or songs you uploaded to Music.app. No other music service is supported." and "Music app is required to use Soor." — [App Store: Soor](https://apps.apple.com/us/app/soor/id1439731526)
- Stezza: "Your music library and Apple Music in one player, and in one queue." and "Two tabs at the top. Same player. Same queue." The listing names no local-file or cloud source, and its 2.8.3 notes refer to "the Media Player framework". — [App Store: Stezza Music Player](https://apps.apple.com/us/app/stezza-music-player/id590317007)
- Cs Music Pro (formerly Cesium): the listing says it is not a standalone music player and depends on the built-in Music app's library. — [App Store: Cs Music Pro](https://apps.apple.com/app/cs-music-pro/id924491991)
- Albums (Adam Linder): the developer describes it as a MusicKit `ApplicationMusicPlayer` app where "the playback actually happens in the subprocess", and plans "to get the last of the load-bearing MediaPlayer code out of my codebase later this year". — [Apple Developer Forums 832470, June 2026](https://developer.apple.com/forums/thread/832470)
- Longplay: an album-focused Apple Music library player; CarPlay arrived with 2.0 (August 2023). — [TechCrunch, 2023-08-31](https://techcrunch.com/2023/08/31/longplay-rolls-out-a-big-refresh-to-its-album-focused-music-app); [App Store: Longplay](https://apps.apple.com/app/longplay/id1495152002)

**Pattern B: own-files / own-server players. One engine (their own). They do not play DRM Apple Music at all.**

- Doppler: the listing says it cannot bring in songs or playlists from Apple Music; it is an offline player for local files (FLAC, MP3, WAV, AAC, M4A). — [App Store: Doppler](https://apps.apple.com/app/id1468459747)
- Evermusic: sources are local files, cloud drives, media servers (Plex, Subsonic, Navidrome, Jellyfin, Emby), NAS shares and "the iPod library"; the listing never mentions Apple Music, DRM or MusicKit. It has a CarPlay app. — [App Store: Evermusic](https://apps.apple.com/us/app/evermusic-cloud-music-player/id885367198)
- CloudBeats: cloud drives, personal clouds and servers; nothing in the listing refers to Apple Music. — [App Store: CloudBeats](https://apps.apple.com/us/app/id573192227)
- VOX: the listing names an "iTunes music library" source; a reply on VOX's own forum states "VOX can NOT play DRM protected files" (author unattributed in what I retrieved). — [vox.rocks forum](https://vox.rocks/forum/t/vox-cant-see-itunes-music-library/8132); [App Store: VOX](https://apps.apple.com/app/apple-store/id916215494)
- Plexamp: asked for Apple Music integration, forum user "elan" answered "sorry, there isn't." and "Apple doesn't provide an integration.", adding that Plexamp's advanced features are built on sonic analysis, media analysis or rich metadata, so little would be left to offer (July 2023). The fetched page did not show a staff badge for elan. — [Plex forum 848645](https://forums.plex.tv/t/apple-music-integration-to-plex/848645)
- Roon: no Apple Music integration; community posts attribute this to Apple controlling the audio stream so Roon's engine could not process it. I retrieved only user posts, no dated staff statement. — [Roon community thread 27052](https://community.roonlabs.com/t/apple-music-integration-with-new-apple-music-web-api/27052)
- Steamclock (Party Monster, WeddingDJ; party-queue and DJ apps), 2016: AVFoundation APIs "are not compatible with Apple Music and the various iTunes features that depend on The Cloud"; `MPMusicPlayerController` is "more like a set of levers with which you can poke the system Music app than an API for making music apps"; you "can't crossfade songs". They asked Apple to "provide a sandboxed API that can decode Apple Music or other DRMed traks". **Old (2016); the diagnosis still matches 2026 reports below.** — [Steamclock blog, 2016-11-22](https://steamclock.com/blog/2016/11/apple-music-avfoundation/)

**Pattern C: two engines in one app (the spike's architecture). These exist; none is documented as seamless.**

- Prism Music (Lachlan Charlick), the closest analogue: "Prism is a versatile music player for Plex and Apple Music." "Access music already on your device or in your iCloud Music Library*, or add a free Plex account to stream your music from anywhere in the world." "The built-in iOS music app must be installed for local or iCloud Music Library support." Version 2.1 added a "New option to disable system music player for Apple Music libraries under Settings -> Playback"; 2.1.3 fixed the queue not advancing when "Use System Player" was disabled; 2.1.5 lists "Apple Music now-playing fixes"; 2.6.0 (2021-09-26) shipped a "New CarPlay app". **Last update 2.6.5 on 2022-02-15.** The listing does not say Plex and Apple Music tracks can share a queue or playlist, and does not mention catalog (subscription) tracks, only local and iCloud Music Library. — [App Store: Prism Music](https://apps.apple.com/us/app/prism-music/id1335007451)
- Mix – Offline Music Player (Artur Remizov): "Stream and download music from Google Drive, Dropbox, OneDrive, iCloud Drive, and Apple Music Library." Version 1.6 (2022-01-13): "Added ability to play downloaded DRM Protected audio from Music Library." Versions 1.8 and 1.8.1 (February 2023): "Fixed issue where next song would not play when device is locked." A reviewer: "Apple Music eventually supersedes the Mix app and after a while with the music paused if you tell Siri to 'play'." The listing does not say whether DRM tracks and cloud files share a playlist or queue. — [App Store: Mix](https://apps.apple.com/us/app/id1425975107)
- "PodMelody" (name as given by its developer; see Gaps): "an app of mine that plays both its own audio and Apple Music tracks has two Now Playing clients in MediaRemote, as any app using ApplicationMusicPlayer.shared does: its own process's MPNowPlayingInfoCenter.default(), and MusicKit's player hosted out of process by com.apple.MediaPlayer.RemotePlayerService." On iOS 27 its CarPlay Now Playing is broken during Apple Music tracks and it ships a workaround (details in section 5). — [Apple Developer Forums 847151, Sep 2026](https://developer.apple.com/forums/thread/847151)
- An unnamed app, December 2019: "we've introduced playlists which contain both content provided by the app and Apple Music content. For that use AVPlayer and MPMusicPlayerController respectively... The problem starts when the app leaves foreground. Once MPMusicPlayerController takes over it doesn't want to give up control, so if any AVPlayer content comes after MPMusicPlayerController content, the music stops." Still unresolved in a May 2023 reply. — [Apple Developer Forums 127163](https://developer.apple.com/forums/thread/127163)
- An unnamed app, August 2024: "a music player app that interchanges between ApplicationMusicPlayer and AVAudioEngine"; switching from MusicKit to its own engine in the background fails with `AVAudioSessionErrorCodeCannotInterruptOthers`. — [Apple Developer Forums 761769](https://developer.apple.com/forums/thread/761769)
- An unnamed app, March 2026: "I'm using MusicKit for DRM track playback in my iOS app and a third party library to play local user-owned music... Track navigation, app volume (rather than system volume), and scrubbing need to work consistently on a mix of tracks which could alternate DRM and cloud status within one album or playlist... How can I support playing DRM and Apple Music tracks while not surrendering the remote control features to the system?" 0 replies, 1.2k views. — [Apple Developer Forums 817509](https://developer.apple.com/forums/thread/817509)

**Pattern D: DJ partners. One engine (their own), fed Apple Music audio under a private arrangement.** See section 3.

**Pattern E: overlay. MusicKit (or the Music app) plays the music; the app adds its own voice on a mixable session.** See section 4.

**Pattern F: no in-app Apple Music playback at all.**

- Sonos: Apple Music has been a service inside the Sonos app since February 2016 and requires a subscription added to Sonos. — [Sonos support](https://support.sonos.com/services/apple-music); [MacStories, 2016](https://www.macstories.net/notes/apple-music-launching-on-sonos-tomorrow-some-beta-impressions/)
- Peloton "Track Love": a heart saves a class's song to a "My Peloton Music" playlist that syncs to Apple Music or Spotify; it does not play Apple Music in the app. Sources are 2019–2020. — [Peloton blog](https://onepeloton.com/blog/peloton-track-love); [Pocket-lint](https://www.pocket-lint.com/fitness-trackers/news/peloton/158594-how-to-get-your-saved-favourite-peloton-music-into-apple-music-or-spotify)

**Pattern G: MusicKit JS in a web view.**

- A developer embedding the whole music.apple.com page in `WKWebView` with a JavaScript bridge (iOS 27.2.1) saw track-to-track transitions fail; Apple's DTS Engineer replied: "The music.apple.com website isn't a documented integration point for apps", and "The documentation doesn't describe which environments MusicKit on the Web supports, including a `WKWebView` in an iOS app." — [Apple Developer Forums 857756, Nov 2026](https://developer.apple.com/forums/thread/857756)
- Earlier reports: MusicKit JS on iPhone stops at the end of a track when the phone is locked because it relies on a single media element; `WKWebView` cannot start a new audio element in the background. (From search-result summaries; dates not checked.) — [Apple Developer Forums 699926](https://developer.apple.com/forums/thread/699926); [Apple Developer Forums 781787](https://developer.apple.com/forums/thread/781787)

### Inferences

- The owner's belief that "other apps do this successfully" is not supported by anything I could find. The apps that feel seamless (Marvis, Soor, Albums, Longplay, Stezza) never leave MusicKit: their "library plus Apple Music" queue is two kinds of MusicKit item, not two engines.
- Stezza's "one queue" claim is almost certainly this single-engine case: its other source is "your music library" (the iPhone's), and no file or server source is listed.
- Prism Music is the only Plex client found that also plays the Music library. Its settings toggle ("Use System Player" for Apple Music libraries) and separate fixes for "Apple Music queue and resume" suggest two libraries with two playback paths, not an interleaved queue. It has not been updated since February 2022, so it says nothing about iOS 26/27 behaviour.
- Mix must use a MediaPlayer music player for the DRM tracks (nothing else can decode them) beside its own player for cloud files. Its "next song would not play when device is locked" fix and the "Apple Music eventually supersedes the Mix app" review are consistent with the background-handoff and Now-Playing-ownership problems, but the listing does not tie them to Apple Music tracks.
- Developers have been asking Apple this exact question since at least 2019 (four threads: 2019, 2024, March 2026, September 2026). Two of the four have no reply at all and none has a fix from Apple, which is itself evidence that there is no supported way to do it.

### Gaps

- **PodMelody could not be found** by web search (no App Store listing surfaced). Its existence and behaviour rest on its developer's forum post alone.
- Prism Music and Mix: whether a single queue can actually alternate Plex/cloud tracks with Music-library tracks is not stated on either listing. An earlier search summary claimed a Mix reviewer adds "Apple Music songs and local MP3s to the same playlist"; the fetched listing did not show that review, so treat it as unverified. Only installing them would settle it.
- Not verified, no reliable source found: AmpMe's current sources; Symfonium (no iOS evidence found); Power Player; Flacbox; Roon ARC (only user posts about Roon in general).
- "Unified" Spotify + Apple Music + local players: Plum's listing (Spotify plus local files synced via the Music app) surfaced in search but I did not open it; I found no app claiming one queue across Spotify, Apple Music catalog and files.
- App Store listings were returned as excerpts; a feature absent from an excerpt is weak evidence that the app lacks it.

## 2. For each: which Apple Music playback path, who is the Now Playing app, and how do lock screen and CarPlay behave?

### Takeaway

Apple Music audio reaches the listener by exactly three public routes (the application player, hosted out of process; the system player, which is the Music app; MusicKit JS in a web page) plus one private one (DJ partners). With the application player the Now Playing client is a second, system-run player registered for the app, and the framework, not the app, handles remote commands.

### Cited Findings

- Apple's documentation, application player: "If you use an *application music player*, the system sends these commands as remote control events to your app, but you don't provide code to handle them. The framework receives and handles the remote control events." — [Apple: MPMusicPlayerController](https://developer.apple.com/documentation/mediaplayer/mpmusicplayercontroller)
- Apple's documentation, system player: "your app uses the Music app to play audio, which means that the Music app is the Now Playing app. The Music app receives and handles the remote control events." — [Apple: MPMusicPlayerController](https://developer.apple.com/documentation/mediaplayer/mpmusicplayercontroller)
- An app using `ApplicationMusicPlayer.shared` has "two Now Playing clients in MediaRemote... its own process's MPNowPlayingInfoCenter.default(), and MusicKit's player hosted out of process by com.apple.MediaPlayer.RemotePlayerService", and "MediaRemote elects between them correctly - the client whose process is making sound becomes active - and both the Lock Screen and the CarPlay dashboard follow the change." (developer's log reading, iOS 27) — [Apple Developer Forums 847151](https://developer.apple.com/forums/thread/847151)
- With `ApplicationMusicPlayer` "my app automatically gets the media controls on the lock screen: Play/ Pause, Skip Buttons, Playback Position etc."; attempts to customise them through `MPRemoteCommandCenter` had "no success" (FB17995050). — [Apple Developer Forums 797887, Aug–Sep 2025](https://developer.apple.com/forums/thread/797887)
- `MPRemoteCommandCenter` handlers "never get called" with `applicationMusicPlayer`; the poster later wrote "I talked to Apple via Support. Their engineers say that customising MPRemoteCommandCenter is NOT supposed to work with any of this. Notifications work fine though." (secondhand report of Apple Support, August 2021) — [Apple Developer Forums 688007](https://developer.apple.com/forums/thread/688007)
- Marvis Pro offers both players: a reviewer wrote "the notification/lock screen widget won't open the Mavis Pro app. It will open the Apple Music app" and "you have to change the app player in the settings if you want the music to stop playing when you force close the app" (2021 review). — [App Store: Marvis Pro](https://apps.apple.com/us/app/marvis-pro/id1447768809)
- Soor offers both and has changed its mind: 2.6.6 (2022-03-22) removed the Application Queue player ("Only System Player is available"); 2.8.2 (2022-09-09) marks CarPlay liking and shuffling "(Application Player only)"; 3.0 (2022-10-21) lock screen Now Playing Insights work only with the "System" player type. — [App Store: Soor](https://apps.apple.com/us/app/soor/id1439731526)
- Albums: `AVRoutePickerView` "does not work with ApplicationMusicPlayer (FB13934910)", `MPVolumeView` "does not work with ApplicationMusicPlayer (FB21042385)", and library tracks played in it "do not update the last played date or play count" (FB17675148). Apple DTS (Richard Yeh) replied only that the reports were received. — [Apple Developer Forums 832470, June 2026](https://developer.apple.com/forums/thread/832470)
- djay: Apple Music tracks "always stream live" and play in djay's own decks; Neural Mix (stems) and recording are disabled for them. — [Algoriddim help: streaming services](https://help.algoriddim.com/hc/en-us/articles/360012493060-What-streaming-service-options-are-available-in-djay)
- A third-party reference (written for coding agents, not Apple documentation) says the application player "publishes Now Playing on its own, but not through your app's `MPNowPlayingInfoCenter` dictionary", that writing `nowPlayingInfo` anyway is "the most common mistake", and for hybrid apps advises "`stop()` rather than `pause()`" when leaving MusicKit and clearing the app's own dictionary on every switch. **Low authority; no measurements given.** — [Axiom: MusicKit Now Playing reference](https://charleswiltgen.github.io/Axiom/reference/now-playing-musickit)

| App | Apple Music path | Other audio | Now Playing owner during Apple Music | Source |
|---|---|---|---|---|
| Marvis Pro | application or system player (setting) | none | framework's player, or Music app | listing, above |
| Soor | application or system player (setting) | none | framework's player, or Music app | listing, above |
| Albums | `ApplicationMusicPlayer` (out of process) | none | framework's player | forum 832470 |
| Stezza | Media Player / MusicKit player | none found | not stated | listing |
| Prism Music | system player by default, application player optional | Plex streams (own player) | not stated | listing |
| Mix | a MediaPlayer player for downloaded DRM tracks | cloud-drive files (own player) | not stated | listing |
| PodMelody | `ApplicationMusicPlayer` | "its own audio" | RemotePlayerService client; CarPlay template stuck on the app's own | forum 847151 |
| djay, Serato, rekordbox, Engine DJ | partner integration into their own engine | local files, other services | the DJ app | section 3 |
| Sonos, Peloton | none in app | — | — | above |

### Inferences

- No public route delivers decrypted Apple Music audio into the app's process. The only apps that mix Apple Music into their own engine are the DJ partners, and that is a private arrangement (section 3).
- Soor removing the application queue player in 2022 and restoring it later, Marvis exposing the choice as a setting, and Albums' open feedback list (no AirPlay picker, no volume view, no play counts) show that even single-engine apps treat the application player as fragile.
- For a hybrid app the two Now Playing clients are unavoidable: the lock screen follows whichever process is making sound, so during an Apple Music song the lock screen is MusicKit's, with MusicKit's commands. That matches the spike's problem 3 and is documented behaviour, not a bug.

### Gaps

- Whether Marvis Pro, Soor, Albums or Longplay write `MPNowPlayingInfoCenter` themselves is not stated by any of their developers; see section 6.
- Stezza's, Prism's and Mix's Now Playing behaviour is not described anywhere I found.

## 3. What is Apple's "DJ with Apple Music" programme?

### Takeaway

It is a closed partner programme, announced 25 March 2025, that lets a handful of DJ vendors stream the Apple Music catalog into their own mixing engines, including on Windows, Android and DJ hardware, with recording and stems disabled. There is no public API, entitlement or application form; two developers who asked Apple on the forums in 2026 have had no answer.

### Cited Findings

- Announced 2025-03-25: integrations with AlphaTheta (rekordbox), Serato, inMusic's Engine DJ, Denon DJ, Numark and RANE DJ, joining Algoriddim's djay Pro; a subscription is required. — [MacRumors, 2025-03-25](https://www.macrumors.com/2025/03/25/dj-with-apple-music/); [Engadget](https://www.engadget.com/entertainment/music/apple-music-integration-is-now-available-on-more-dj-platforms-140009346.html); [MacStories](https://www.macstories.net/news/apple-courts-djs-with-new-dj-with-apple-music-program/)
- On the listener side it is a category page in the Music app with DJ-oriented editorial playlists and a curator page per partner. — [MacStories](https://www.macstories.net/news/apple-courts-djs-with-new-dj-with-apple-music-program/); [Apple Music: DJ with Apple Music](https://music.apple.com/curator/dj-with-apple-music/1798261090)
- djay had it first: announced 2024-02-02, "available in 167 countries across iPhone, iPad, Mac, Apple Vision Pro, Windows, and Android"; requires djay 5.1. — [Algoriddim community announcement](https://community.algoriddim.com/t/announcement-apple-music-integration-with-djay/24279)
- Restrictions in djay: Apple Music tracks always stream live (songs downloaded in the Music app do not work offline in djay); Neural Mix stem separation "isn't currently available for Apple Music or Spotify tracks"; "Mix recording is disabled while using any streaming service"; the limits follow rights holders' licensing terms. — [Algoriddim help](https://help.algoriddim.com/hc/en-us/articles/360012493060-What-streaming-service-options-are-available-in-djay)
- Reviewer's first look: streamed tracks load on decks and work with Automix, cue points and loops; "There's no stems" and "You can't record". — [Digital DJ Tips](https://www.digitaldjtips.com/first-look-at-algoriddim-djay-pros-apple-music-integration/)
- Separately, djay's older help page says songs added to the local library via an Apple Music subscription are DRM-protected and cannot be played in djay, i.e. the local-library (MediaPlayer) route still cannot feed a DJ engine. (From a search summary; page not opened.) — [Algoriddim help: DRM-protected songs](https://help.algoriddim.com/topic/music-streaming/drm-protected-songs)
- A developer, August 2026: "ApplicationMusicPlayer manages the playback queue and crossfade internally. I cannot independently control the outgoing and incoming Apple Music tracks as two decks"; asks whether "a restricted entitlement, API, or developer program" exists. 0 replies. — [Apple Developer Forums 843627](https://developer.apple.com/forums/thread/843627)
- A DJ app vendor (SpinCut DJ), about three weeks before 2026-11-25: "ordinary catalog access and protected queue playback do not establish a documented route to feed subscription audio into our custom engine"; "Apple Developer Support advised us to ask the Developer Forums about the required technical integration"; asks for "the current official application or referral process". 0 replies. — [Apple Developer Forums 854096](https://developer.apple.com/forums/thread/854096)

### Inferences

- Partners must receive Apple Music audio in a form their own engines can process: the integration runs on Windows, Android and standalone DJ hardware, where MusicKit's application player does not exist, and it supports two independently controlled decks, which the public player cannot do (forum 843627). No source states the mechanism (SDK, licensed decryption, or otherwise).
- The programme is commercial and negotiated per vendor, with contractual feature limits (no recording, no stems, no offline). Nothing suggests it would be extended to a general-purpose music player, whose use case (ordinary listening beside another library) is what the public MusicKit player already covers.
- So the DJ apps are not evidence that an ordinary developer can get in-process Apple Music audio. They are the exception that shows what it takes.

### Gaps

- No Apple page describing eligibility, an application form or a contact was found. Apple's own newsroom text for the announcement was not retrieved; the date and partner list come from press coverage.
- How the audio is delivered to partners is undocumented publicly.
- Whether Serato, rekordbox and Engine DJ carry the same no-recording, no-stems limits as djay was not checked for each.

## 4. How do apps that play their own audio over Apple Music configure the audio session?

### Takeaway

They let MusicKit or the Music app own playback and Now Playing, and play their own sound on a mixable session (`.mixWithOthers`, with `.duckOthers` around speech). Apple's own public advice for any app audio beside the application player is the same: make the app's session mixable. This is an overlay pattern; it does not give the app's own audio the lock screen.

### Cited Findings

- Apple engineer, August 2024, on switching from `ApplicationMusicPlayer` to the app's own engine in the background: `AVAudioSessionErrorCodeCannotInterruptOthers` "indictates an attempt to make a nonmixable audio session active while the app was in the background. So likely the error is due to your app's audio session not being mixable, that is, not including the AVAudioSessionCategoryOptionMixWithOthers option". — [Apple Developer Forums 761769](https://developer.apple.com/forums/thread/761769)
- A 2016 radar, "Playing using MPMusicPlayerController.applicationMusicPlayer triggers AVAudioSession interruption": per the search summary, Apple's reply was that this interrupts the app's session unless it is set to `mixWithOthers`, and recommended that option. (The page itself blocked fetching; **old, summary only**.) — [Open Radar 28431676](https://openradar.appspot.com/28431676)
- Workout app, August 2023: MusicKit plays a playlist, the speech synthesizer talks over it. "The answer was to set the audio session to duckmode. Before using the speech synthesizer I set the session to duck mode and then I set it back to mixed mode after. This causes music played through musickit to lower in volume." "It doesn't work with AVAudioPlayer", and with MusicKit, speech and a sound effect at once "There's no way for the session to be configured correctly." — [Apple Developer Forums 735644](https://developer.apple.com/forums/thread/735644)
- Contradicting report, April 2025: with `.playback`, `.spokenAudio`, `[.duckOthers, .mixWithOthers]`, "`.duckOthers` is not ducking the Application Music Player output". 0 replies. — [Apple Developer Forums 782869](https://developer.apple.com/forums/thread/782869)
- The cost of holding a mixable session, from the 2019 hybrid app: "I'm loosing lockscreen controls, therefore I'm also loosing airplay." — [Apple Developer Forums 127163](https://developer.apple.com/forums/thread/127163)
- Stationhead: hosts no music; each user links a Spotify or Apple Music account and the music plays under that listener's own subscription, even on a different service from the host; the host talks over it and can bring callers on air. — [TechCrunch, 2017-11-29](https://techcrunch.com/2017/11/29/stationhead/); [RAIN News](https://rainnews.com/stationhead-adds-apple-music-to-its-radio-dj-app/); [Make Tech Easier](https://maketecheasier.com/stationhead-makes-spotify-apple-music-more-fun/)
- Nike Run Club: the runner picks Apple Music or Spotify from the run screen (an Apple Music subscription is required), or starts any other app first and then the run; users report coach audio lowering the music's volume. The Apple Music integration dates from 2016 (version 5.1). — [Nike help](https://www.nike.com/help/a/nrc-music); [9to5Mac, 2016](https://9to5mac.com/2016/10/27/nike-run-club-apple-music-gps-apple-watch-series-2/); [MacRumors forum](https://forums.macrumors.com/threads/nike-run-club-question.2469173)

### Inferences

- In every overlay app the app's own sound is secondary and short or continuous-but-mixable (voice, cues). MusicKit is the non-mixable primary and so the Now Playing app. That is the inverse of what a mixed queue needs for a Plex track, which must itself be the non-mixable Now Playing client.
- Stationhead on iOS very likely plays Apple Music through MusicKit in each listener's app and carries the host's voice as a separate mixable stream; a single mixed broadcast would need a licence it explicitly avoids. No engineering source confirms this.
- The spike's "hold our session mixable, then reclaim exclusive once AVPlayer is playing" is the same family of workaround the 2019 developer tried ("setting `.mixWithOthers` 3 seconds before MPMediaItem ends, and then disabling it back once AVPlayer starts"). That developer reported the Music player still kept the lock screen; the spike's finding that the takeover succeeds once AVPlayer is audibly playing may be a real improvement in newer iOS or a timing difference. Nobody has published a confirmed version.

### Gaps

- No engineering write-up of Stationhead's iOS audio architecture, or of any fitness app's, was found.
- Whether `.duckOthers` ducks the application player is reported both ways (2023 yes, 2025 no) with no Apple answer.
- The Open Radar text was not readable; its content rests on a search summary.

## 5. What do developers report about running AVPlayer and ApplicationMusicPlayer / applicationQueuePlayer in the same app?

### Takeaway

Every failure in the spike has a public precedent: remote commands captured by the framework's player, the background refusal to hand audio back (`CannotInterruptOthers`), and CarPlay's Now Playing reading the wrong client. The CarPlay one is a **reported iOS 27 regression (FB24840951), still present in iOS 27.2.1**, which worked on iOS 26.6.1. Apple has answered only the audio-session question, and only with "make your session mixable".

### Cited Findings

**Remote commands go to the framework's player**

- Documented by Apple: with an application music player "The framework receives and handles the remote control events." — [Apple: MPMusicPlayerController](https://developer.apple.com/documentation/mediaplayer/mpmusicplayercontroller)
- Confirmed in practice in 2021 and 2025 (handlers never called; customisation unsupported; FB17995050). — [Forums 688007](https://developer.apple.com/forums/thread/688007); [Forums 797887](https://developer.apple.com/forums/thread/797887)
- March 2026, hybrid app asking how to play DRM tracks "while not surrendering the remote control features to the system": unanswered. — [Forums 817509](https://developer.apple.com/forums/thread/817509)

**Background handoff from the Music player back to the app's own player fails**

- 2019, `MPMusicPlayerController` to `AVPlayer`: "Works perfectly in the foreground and not at all in the background" (May 2023 reply: "3 years later, this is still a show-stopping issue... I've tried tearing down my instance, ending event listeners, brute forcing the audio session to be mixed with others...nothing."). A related report filed as FB7622685. No Apple reply. — [Forums 127163](https://developer.apple.com/forums/thread/127163)
- 2024, `ApplicationMusicPlayer` to `AVAudioEngine`: fails in the background with `AVAudioSessionErrorCodeCannotInterruptOthers`; "the issue does not occur if we are moving playback from AVAudioEngine to ApplicationMusicPlayer". The poster's direct question, whether `ApplicationMusicPlayer` "has its own audio focus separated from the app's own audio focus" and how to make it "return focus to the app", was not answered; the Apple engineer addressed only the error code (mixable session). — [Forums 761769](https://developer.apple.com/forums/thread/761769)

**CarPlay Now Playing with two clients (iOS 27)**

- "My CPNowPlayingTemplate does not [follow the change]. It stays on whichever client it was on when the change happened, so during an Apple Music track the car shows my own (now stale) entry with the clock frozen and a play glyph while music is audible; in some sessions the reverse, where my own audio after a track gets a blank template whose play presses are delivered to MusicKit's empty player and interrupt playback." — [Forums 847151, Sep 2026](https://developer.apple.com/forums/thread/847151)
- "On iOS 26.6.1 with the same build, the same template host reads and commands RemotePlayerService/<app> during the track and <app> > default afterwards. So the routing of commands to the active client is not what changed - what the template reads and sends to is." On iOS 27, "no contentItemChange for the RemotePlayerService path is ever posted to CarPlayTemplateUIHost, though it is posted to springboard, CarPlayApp and MediaRemoteUI." Filed as FB24840951. — [Forums 847151](https://developer.apple.com/forums/thread/847151)
- `MPNowPlayingSession` does not solve it: it "accepts only AVPlayer instances, so it cannot represent either an AVAudioEngine graph or MusicKit's player; tested with a dormant AVPlayer it reported isActive == true every time and moved the template on some tracks and not others." — [Forums 847151](https://developer.apple.com/forums/thread/847151)
- The only workaround reported: "republishing my own entry once a second as a new content item, which the template does re-read, so the clock steps instead of freezing. That ships in PodMelody 1.1.4... and it doesn't resolve the mismatched play/pause glyph." — [Forums 847151](https://developer.apple.com/forums/thread/847151)
- Corroboration: a second developer filed FB25020681 (October 2026); a third wrote about a week before 2026-11-25, "Still experiencing the same issue in iOS 27.2.1." No Apple reply in the thread. — [Forums 847151](https://developer.apple.com/forums/thread/847151)
- Untested idea from the same post: whether `CPNowPlayingTemplate.shared.allowsMiniPlayer = false` (the MiniPlayer is new in iOS 27) changes which client is read. — [Forums 847151](https://developer.apple.com/forums/thread/847151)

**Other application-player limits developers hit**

- No in-app AirPlay picker, no volume view, no play-count updates (FB13934910, FB21042385, FB17675148). — [Forums 832470](https://developer.apple.com/forums/thread/832470)
- Two simultaneous outputs are impossible: "If it's running at the same time, we'll only output one or the other" (2020, unanswered). — [Forums 129582](https://developer.apple.com/forums/thread/129582)

### Inferences

- The spike's problem 6 (the car shows the app's own paused player during an Apple Music song, and the car's commands reach the app's handlers) is the same symptom, with the same mediaremoted reading, as FB24840951. On iOS 26 the template followed MusicKit's client during the song. So this may be Apple's to fix, and a duplicate Feedback is the action the thread asks for. Until then the once-a-second republish is the known mitigation; the spike notes list the same idea as its fallback.
- If the regression is fixed, the car would show MusicKit's client during an Apple Music song: MusicKit's metadata, MusicKit's shuffle and repeat state, and next/previous going to MusicKit. The padded queue would then be needed for the car as it is for the lock screen.
- The spike's problem 3a is the 2019 and 2024 reports. Apple's only stated remedy is a mixable session, which is what the spike already does; the "reclaim exclusive after AVPlayer is playing" step is not described by anyone else and remains unsupported behaviour.
- The spike's problem 3 is documented, intended behaviour. No workaround other than shaping MusicKit's queue (as the spike's padding does) is described by anyone.
- No Apple engineer has ever publicly said that alternating the application player with an app's own player in one queue is supported, or how to do it.

### Gaps

- No GitHub issue or open-source project doing this handoff was found; the search returned only forum threads.
- No Stack Overflow thread with an accepted answer was found.
- Feedback numbers are not publicly readable, so their status is unknown.
- I found no post describing the spike's two tricks (padding MusicKit's queue to catch remote next/previous; taking the session back only once AVPlayer is playing), so there is no outside confirmation that either survives across iOS releases.

## 6. Do Marvis Pro / Soor-style apps have working CarPlay Now Playing, and who writes MPNowPlayingInfoCenter?

### Takeaway

Yes: Marvis Pro, Soor and Longplay all ship CarPlay apps on top of the Music players, so CarPlay Now Playing works when MusicKit's client is the only one the app has. None of their developers says whether they write `MPNowPlayingInfoCenter`; the available evidence says the framework publishes it and they leave it alone.

### Cited Findings

- Marvis Pro: the description says "Supports CarPlay"; the version 11 release note reads "CarPlay • We took the scenic route, but we're finally here." (shown as posted "22h ago" when fetched on 2026-11-25, and repeated beside an older entry, so the exact date is ambiguous). A January 2021 review had called the lack of a CarPlay app a deal breaker. — [App Store: Marvis Pro](https://apps.apple.com/us/app/marvis-pro/id1447768809)
- Soor: CarPlay since 2.8 (2022-09-02), "Browse and play library and Apple Music content", with a now-playing tab; 2.8.2 added CarPlay liking and shuffling "(Application Player only)"; 2.8.3 fixed sorting when playing from CarPlay. — [App Store: Soor](https://apps.apple.com/us/app/soor/id1439731526)
- Longplay: CarPlay since 2.0 (August 2023); the listing also lists Siri, Shortcuts and Spotlight; a user reported CarPlay breaking after an update and the developer said it was fixed in 2.1.3. — [TechCrunch, 2023-08-31](https://techcrunch.com/2023/08/31/longplay-rolls-out-a-big-refresh-to-its-album-focused-music-app); [App Store: Longplay](https://apps.apple.com/de/app/longplay/id1495152002)
- Prism Music (Plex plus Music library) shipped a "New CarPlay app" in 2.6.0 (2021-09-26); a 2019 reviewer bought it "to be able to access my Plex music library from CarPlay, which it does pretty well". Nothing describes CarPlay during Music-library playback. — [App Store: Prism Music](https://apps.apple.com/us/app/prism-music/id1335007451)
- Apple: `CPNowPlayingTemplate` is a shared system template available to apps with the audio entitlement; apps configure it but do not create one. — [Apple: CPNowPlayingTemplate](https://developer.apple.com/documentation/carplay/cpnowplayingtemplate)
- With `ApplicationMusicPlayer` the lock screen controls appear "automatically" with no app code. — [Forums 797887](https://developer.apple.com/forums/thread/797887)
- Third-party reference (low authority): the application player publishes Now Playing itself, out of process, and an app that also writes `nowPlayingInfo` "replaces the service's metadata with a snapshot that lacks artwork and goes stale at the next track change". — [Axiom: MusicKit Now Playing reference](https://charleswiltgen.github.io/Axiom/reference/now-playing-musickit)
- The iOS 27 template bug is specific to an app with two clients: "between an app's own client and its ApplicationMusicPlayer client". — [Forums 847151](https://developer.apple.com/forums/thread/847151)

### Inferences

- An Apple-Music-only app has one meaningful Now Playing client (MusicKit's), so CarPlay has nothing to choose between. Their working CarPlay says nothing about a hybrid app's.
- By the same logic, a hybrid app that never publishes its own Now Playing info during an Apple Music song is in the same state as these apps for that song. This is the spike's untested "We write lock screen info: off" case. The iOS 27 report suggests it may still fail, because the template reportedly stays on "whichever client it was on when the change happened" rather than choosing by which has info.
- Soor tying CarPlay like and shuffle to the application player, and lock screen insights to the system player, shows these developers choose a player per feature rather than making one player do everything.

### Gaps

- No developer statement on whether Marvis Pro, Soor, Albums or Longplay write `MPNowPlayingInfoCenter` or register `MPRemoteCommandCenter` handlers.
- Whether these apps' CarPlay Now Playing is intact on iOS 27 was not checked; no complaint surfaced, but I did not search each app's support channels.
- Albums' CarPlay support was not verified.
- Marvis Pro's CarPlay release date is ambiguous in the fetched listing.
