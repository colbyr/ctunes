# iOS 27 CarPlay Now Playing bug (FB24840951): public state on 2026-12-23

How to read the evidence labels:

- **[read]** I downloaded the page or file and read the text myself (Apple documentation `.md` endpoints, release notes, the releases RSS feed, the WWDC transcript, WebKit source, two raw GitHub Markdown files).
- **[fetch]** The page loaded through the fetch tool, which hands back a small model's extraction of the page, not the raw HTML. Quotes are as that tool relayed them. I asked twice for thread 847151 and got the same text both times.
- **[snippet]** Only a search-result summary. Not opened. Treat as a lead.

Not loaded: see section 8.

---

## 1. Thread 847151 now

URL: https://developer.apple.com/forums/thread/847151 **[fetch]**, loaded 2026-12-23 (first attempt was HTTP 429; a plain `curl` got Apple's "Security Verification" bot page, which I did not try to get past).

Header as shown: Created "Sep ’26" · Replies 3 · Boosts 2 · Views 948 · Participants 4. Forum: App & System Services > CarPlay. Tags: CarPlay, Media Player, MusicKit.

Replies, in order:

| Author | Date shown | Text |
|---|---|---|
| jeffgman | "Oct ’26" | "I am seeing the same thing and filed feedback number FB25020681." |
| jims1103 | "Nov ’26" | "Still experiencing the same issue in iOS 27.2.1. Would be nice to have a fix for this sooner than later." |
| kleneau | "1w" (so about 2026-12-10 to 12-16) | "Phew I am not alone. I am seeing this as well. I just switched to using the NowPlaying framework hoping that would fix it but I still see it like I had with MPNowPlayingInfocenter." |

What changed since late November: **one new reply** (kleneau, about a week ago). It is the first public report that adopting the NowPlaying framework (`MediaSession`) in place of `MPNowPlayingInfoCenter` does **not** fix the template.

Still true:

- No Apple staff reply, no accepted or recommended answer.
- No workaround posted beyond the original post's once-a-second republish ("a workaround for an OS bug rather than a fix - and it doesn't resolve the mismatched play/pause glyph").
- The original poster has not reported back on `allowsMiniPlayer = false`.
- No mention of iOS 27.3, 27.3.1, 27.4, a beta or a fix. The newest OS version named anywhere in the thread is 27.2.1.

The CarPlay tag listing (https://developer.apple.com/forums/tags/carplay?sortBy=lastUpdated **[fetch]**) and Media Player tag listing (https://developer.apple.com/forums/tags/media-player/?sortBy=lastUpdated **[fetch]**) both show the thread as last updated "1w" with 3 replies, which agrees.

A search snippet claimed the listing shows "about 1.4k views and a March 2026 date" **[snippet]**. That contradicts the page itself (948 views, Sep ’26) and should be ignored.

### A second thread on the same bug

https://developer.apple.com/forums/thread/864278 **[fetch]** "Mixing ApplicationMusicPlayer and AVAudioEngine calls in a music app", Media Technologies > Audio, created "1w", 1 reply (the author's own), 76 views, no Apple reply.

Issue 2 in the post, quoted as relayed:

> "With iOS 27, a new issue has appeared when switching from `ApplicationMusicPlayer` to `AVAudioEngine` or vice versa in CarPlay. [...] My app uses the traditional NowPlaying API. With this API, NowPlaying works correctly on the iPhone and iPad. [...] switching between `ApplicationMusicPlayer` and `AVAudioEngine` seems to completely confuse the NowPlaying interface in CarPlay. [...] This issue occurs regardless of whether the app is in the foreground or background. Given that this scenario was working well enough prior to iOS 27, it seems to me that this is a regression in behavior."

The author's follow-up names "FB24840951 and FB2502068" (the second is one digit short of FB25020681) as the same problem.

Issue 1 in the same post is relevant to any design that hands audio back from MusicKit to the app's own engine with the phone locked:

> "if the app moves into the background, it is unable to switch from `ApplicationMusicPlayer` to `AVAudioEngine`. The `AVAudioSession` needs to be activated to use `AVAudioEngine`, and this activation fails when the app is in the background. [...] The reverse is not an issue."

So there are now at least **four independent reporters** in public (original poster, jeffgman, jims1103, kleneau) plus this fifth developer in a separate thread.

---

## 2. Release notes and current versions

### Current versions (Apple developer releases feed **[read]**, https://developer.apple.com/news/releases/rss/releases.rss)

| Release | Build | Date |
|---|---|---|
| iOS 27.4 beta 1 v2 | 24D5036l | 2026-12-22 |
| **iOS 27.3.1** (current public release) | 24C101 | 2026-12-21 |
| iOS 27.4 beta | 24D5036h | 2026-12-15 |
| iOS 27.3 | 24C69 | 2026-12-14 |
| iOS 27.3 RC | 24C65 | 2026-12-07 |
| iOS 27.3 beta 3 / beta 2 v2 / beta 2 / beta 1 | 24C5058a / 24C5049f / 24C5049d / 24C5037i | 11-30 / 11-19 / 11-16 / 11-03 |
| iOS 27.2.1 | 24B156 | 2026-11-09 |
| iOS 27.2 | 24B119 | 2026-10-26 |
| iOS 27.0.1 | 24A446 | 2026-09-28 |
| iOS 27.0 | 24A437 | 2026-09-14 |
| Xcode 27.3 | 27C47 | 2026-12-14 |

There was no iOS 27.1 (27.0.1 went to 27.2), and there is no "iOS & iPadOS 27.1 Release Notes" page (404). No Xcode 27.4 release notes page exists yet (404). No iOS 27.3.1 release notes page is listed.

### iOS & iPadOS 27.4 beta release notes **[read]**
https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27_4-release-notes

One section only, "Trust Evaluation" (a deprecation about AIA intermediate fetching, 192098607). **Nothing** under CarPlay, MediaPlayer, MusicKit, Now Playing or MediaRemote. The page does not break entries out by build.

### iOS & iPadOS 27.3 release notes **[read]**
https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27_3-release-notes

Sections: App Intents, Apple Video Podcasts in the Apple TV app, Core Image, Live Caller ID Lookup, NEURLFilter, Siri, StoreKit, StoreKit Testing in Xcode, SwiftUI. **Nothing** under CarPlay, MediaPlayer, MusicKit, Now Playing or MediaRemote.

### iOS & iPadOS 27.2 release notes **[read]**
https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27_2-release-notes

Sections: App Tracking Transparency, Health, Nearby Interaction, Quest Lab Appointments, Shortcuts, Simulator, StoreKit Testing in Xcode, UIKit. **Nothing** relevant.

### iOS & iPadOS 27 release notes **[read]** (for the baseline)
https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes

Entries that touch this area, quoted exactly. The page does not say which beta each was resolved in.

CarPlay, Resolved Issues:

> "Fixed: Your vehicle’s next and previous track steering wheel buttons might not function correctly in CarPlay. (177832695)"
>
> "Fixed: In CarPlay, playback of stereo music content might be silent after playback of Spatial Audio content. (178189709)"

(The other four CarPlay fixes are `CPNavigationSession` and `CPMapPanel`. The one CarPlay known issue is Siri response time.)

"Now Playing", Known Issues:

> "`RemoteMediaSession` and `RemoteMediaSessionRepresentable` always provision Now Playing start and update push tokens for the `production` APNs environment, even if the `aps-environment` configuration is set to `development`. (186036238)
> **Workaround:** Use the `production` environment for testing and validation."

"NowPlaying", Resolved Issues:

> "Fixed: Newly created RemoteMediaSession won’t be visible in control center if created while the app is open in the foreground. (183641494)"

System Experience, Resolved: "Fixed: After using iPhone Mirroring or other non-main display experiences, a black pill may appear on the CarPlay screen." (not ours)

There is no MusicKit, MediaPlayer or MediaRemote section in any iOS 27.x release notes page. The template regression has never appeared as a known issue.

Press coverage of the point releases agrees: 9to5Mac's CarPlay round-ups for iOS 27.2 (2026-11-27, Podcasts sections and Siri) and iOS 27.3 (2026-12-10, Siri app actions) mention nothing about the Now Playing screen, the mini player or third-party audio apps **[fetch]** (https://9to5mac.com/2026/11/27/ios-27-2-has-two-carplay-improvements-heres-whats-new/, https://9to5mac.com/2026/12/10/carplay-gets-better-in-ios-27-3-with-convenient-new-upgrade/). I found no public statement of what iOS 27.3.1 changed.

**Nobody has publicly tested this bug on iOS 27.3, 27.3.1 or the 27.4 beta.** The latest version anyone names is 27.2.1; the newest reply (about a week old, so after 27.3 shipped on 12-14 or just before) gives no version.

### Xcode release notes that bear on desk testing **[read]**
https://developer.apple.com/documentation/xcode-release-notes/xcode-27_3-release-notes and `…/xcode-27_2-release-notes`, Device Hub, Known Issues (same text in both):

> "Device Hub support for CarPlay requires devices to be physically connected via USB cable (not over the network). iOS Simulator is not supported for CarPlay. (179494052) (FB23101450)"

So Device Hub's CarPlay screen is a real iPhone over USB, never a simulator. Xcode 27 also lists "Fixed: Cannot start a CarPlay connection with CarPlay Simulator when accessed via Device Hub. (179523697)".

---

## 3. NowPlaying framework documentation

All **[read]** from the `.md` form of the documentation pages (for example https://developer.apple.com/documentation/nowplaying.md).

### Framework overview, https://developer.apple.com/documentation/nowplaying

> "The Now Playing interface integrates the controls on the Lock Screen, in Control Center, on Apple Watch, and in CarPlay."

> "**Local sessions:** Publish playback that happens on the current device. [...] **Remote sessions:** Publish playback that happens on external devices, such as speakers, streaming sticks, or smart TVs. Create an app extension that conforms to `RemoteMediaSessionExtension` and provide sessions conforming to `RemoteMediaSessionRepresentable`. Start remote sessions from your app using `RemoteMediaSession`, or from your server using push notifications when your app isn’t running."

> "Important: Don’t mix the Now Playing framework with the `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` APIs from the MediaPlayer framework **for local playback**. Doing so results in undefined behavior." (emphasis mine: the warning is scoped to local playback, and says nothing about remote sessions.)

Nothing in the framework documentation mentions MusicKit, `ApplicationMusicPlayer` or `MPNowPlayingSession`.

### Remote sessions: intended use
https://developer.apple.com/documentation/nowplaying/remotemediasession

> "Use a remote session to represent media playback sessions happening outside of this device, but that your app wants to donate to the system so they may appear in the system’s Now Playing interface."

https://developer.apple.com/documentation/nowplaying/publishing-remote-media-sessions

> "A remote session represents media playback happening on an external device such as a speaker, streaming stick, or smart TV. When you publish a remote session, the framework makes the external device’s playback available for display on the Lock Screen and Control Center. Your app extension handles any commands the system routes back to the device."

### Remote sessions: what adoption requires

- **Extension point.** "Add an app extension target to your project. In the extension’s Info pane in Xcode, add an `EXAppExtensionAttributes` dictionary with an `EXExtensionPointIdentifier` of `com.apple.nowplaying.remote-media`." The WWDC code shows the same as `AppExtensionPoint.Identifier(host: "com.apple.nowplaying", name: "remote-media")`.
- **Extension type.** `@main` type conforming to `RemoteMediaSessionExtension` (inherits `AppExtension`, ExtensionFoundation), returning `RemoteMediaSessionExtensionConfiguration(extension: self)` and implementing `session(_:)`.
- **Shared attributes.** A `Codable` type conforming to `RemoteMediaSessionAttributes` (requires `var id: String`). "the host encodes it when starting or updating a session, and the extension decodes it to create or refresh a session."
- **The session object lives in the extension.** `RemoteMediaSessionRepresentable`: `content`, `playbackSnapshot`, `commands`, `devices: [MediaDevice]`, `update(_:)`, `pushToken`, `pushTokenUpdates`. "This object is expected to interact with a remote device, and thus may require some form of remote connection that you set up on initialization." The command closures run in the extension process, not the app.
- **In-app API.** `RemoteMediaSession.start(attributes:)`, `update(_:)`, `end()`, `sessions()`, `requestToBecomeSystemPrimary()`, `isSystemPrimary`.
- **Entitlement.** The documentation names **no entitlement** for remote sessions. Push is optional in the docs' flow; the release note above mentions `aps-environment`.
- **Push.** `apns-push-type: nowplaying`, `apns-topic: <bundle id>.push-type.nowplaying`; `aps.event` is `start`, `update` or `end`; start goes to `RemoteMediaSession.pushToStartToken`, update and end to the session's `pushToken`.
- **Availability** (page metadata): `RemoteMediaSession` is iOS 27.0, iPadOS 27.0, Mac Catalyst 27.0 only (not macOS, tvOS, watchOS, visionOS), and unavailable in app extensions. `MediaSession` is iOS, iPadOS, Catalyst, macOS, tvOS, visionOS, watchOS 27.0, and also unavailable in iOS app extensions.

### Remote sessions: where they appear

Every remote-session page says "Lock Screen and Control Center". **CarPlay is never named for remote sessions.** CarPlay is named only in the framework overview and for local sessions:

> "A local session publishes media that’s playing on the current device. When you create one, the system shows your content’s metadata and playback controls across the Lock Screen, Control Center, and connected accessories, including CarPlay and AirPlay-capable devices." (publishing-media-sessions)

`MediaDevice.DeviceType` does include `case car` ("An in-car entertainment system.") and `case phone` ("A phone."), alongside speaker, tv, mediaStick, web and others; `speakerGroup` is 27.2+. Those are icons for the device a remote session plays on, not a statement that the session shows in CarPlay.

### Remote sessions: limits stated

`RemoteMediaSession.requestToBecomeSystemPrimary()`:

> "Note: Calling this method doesn’t guarantee the system displays your session on the Lock Screen or in Control Center."
> "Note: Your app must be in the foreground when calling this method, otherwise this request doesn’t take effect."
> "Throws: `RemoteMediaSessionError.internalFailure` if the system couldn’t promote the session."

`RemoteMediaSessionError` has two cases: `internalFailure` ("An internal system error occurred.") and `invalidAttributes`. `start(attributes:)` throws `internalFailure` "if the system couldn’t register the session."

### Can a local and a remote session coexist in one app?

The documentation does not say they can't, and the WWDC sample app does both: session 312 ("In addition to playing on iPhone, I made my audio engine available on smart speakers, which can be controlled by my app."). The `requestToBecomeSystemPrimary()` discussion says "if your app has two playing sessions and the user has indicated they want to focus on one of those sessions, call `requestToBecomeSystemPrimary` on that session." Nothing describes a local and a remote session being live at the same moment, and nothing describes how either relates to a MusicKit player.

### Local `MediaSession` and the audio session

publishing-media-sessions:

> "If your app plays audio (such as music, a podcast, or an audiobook), configure the audio session before calling `requestToBecomeApplicationPrimary()`" (followed by `setCategory(.playback)` and `setActive(true)`).

> "Apps can have more than one local session. For example, your app can be both a music player and a podcast player. [...] Use `requestToBecomeApplicationPrimary()` to switch which session represents your app to the system."

`MediaSession.requestToBecomeSystemPrimary()`:

> "Note: For local playback, calling this method isn’t required unless your app needs to take over as the system primary from another session."
> "Throws: `MediaSessionError.invalidState` if the session can’t become application primary. `MediaSessionError.internalFailure` if the system couldn’t promote the session."

`MediaPlaybackSnapshot.PlaybackState` (cases `buffering`, `interrupted`, `paused`, `playing(rate:)`, `stopped`):

> "Use this type to inform the system about the current state of media playback in your session. The system uses the playback state to update the Now Playing interface **and manage audio session behavior appropriately**."

That sentence is the only place Apple connects a declared snapshot to the audio session. Nowhere does the documentation promise that a declared `.playing` stands when the process has no running audio, and nowhere does it say the state is inferred. It is silent.

### CarPlay documentation now points at the NowPlaying framework

https://developer.apple.com/documentation/carplay/configuring-the-now-playing-interface-for-your-app **[read]**

> "Because it’s a shared resource, apps advertise their content to the system using the types of the NowPlaying framework."
> "Note: If your app runs on iOS 26 and earlier, you can use the MediaPlayer framework to provide Now Playing information."

But the class page still describes the old path, https://developer.apple.com/documentation/carplay/cpnowplayingtemplate **[read]**:

> "To provide the Now Playing interface with information about the media you’re playing, play your media using the types of the MediaPlayer and AVKit frameworks. Each framework has its own form of Now Playing support, which CarPlay uses to populate the template. For example, a type like `MPMusicPlayerController` manages a queue of songs to play, and communicates the current and next song directly to the Now Playing interface."

That second passage is Apple's own statement that a MediaPlayer music player is meant to feed the template directly, which is useful wording for a bug report or DTS request. `allowsMiniPlayer` (iOS 27): "When the Now Playing template isn’t visible, the system adds a mini-player interface to the navigation bar of your app’s other templates. [...] The default value of this property is `true`".

`MPNowPlayingSession` **[read]** is unchanged: `init(players: [AVPlayer])`, "An `AVPlayer` object can have only one Now Playing session." `MPNowPlayingInfoCenter.playbackState` **[read]**: "This property only applies to macOS."

### WWDC26 session 312, "Meet the Now Playing framework" **[read]**
https://developer.apple.com/videos/play/wwdc2026/312/ (transcript and code read in full)

- Remote sessions: "To surface the content playing on that speaker in the system, I used the remote media sessions API. This API uses an app extension and push notifications to receive updates about the speaker."
- "When the interaction originates from iPhone system UI, the system calls a command handler in the app extension."
- Local sessions in the talk are created in one line (`MediaSession(model)`) "in the same place where I set up my audio engine"; the talk never calls `requestToBecomeApplicationPrimary()`.
- Nothing about MusicKit, `MPNowPlayingInfoCenter`, CarPlay behaviour beyond naming it as a surface, or how state relates to the audio session.
- Resources listed: "Routing media to third-party devices", "Publishing remote media sessions", "Publishing media sessions", "Setting up a remote notification server". **No downloadable sample code project** is linked from the session, and none appears in the framework's topic list.

WWDC26 session 212 "Rev up your CarPlay app" **[read]**: "All apps that show now playing will automatically show the MiniPlayer. [...] set the now playing template's "allowsMiniPlayer" property to false, and the now playing icon will appear in the navigation bar instead of the MiniPlayer."

---

## 4. Other developers' experience since September 2026

### 4a. Remote sessions on real devices: the best third-party source

"iOS 27 remote Now Playing sessions: field notes" **[read]**, raw file at https://raw.githubusercontent.com/Djoko-cli/platine/main/docs/ios27-remote-now-playing.md (rendered: https://github.com/Djoko-cli/platine/blob/main/docs/ios27-remote-now-playing.md). iPhone on iOS 27.x (27.2 for the last tests), October 2026, each claim marked established or observed.

> "**Established: `requestToBecomeSystemPrimary` does not force it.** Called with the app in the foreground, it is accepted (`mediaremoted` logs "set active session"), but the Lock Screen keeps the endpoint iOS selected (`ProactiveSystemEndpoint remains … selectionReason = UserSelected`). Once, with no active speaker, it failed (`internalFailure`)."

> "**Observed: iOS decides who owns the Lock Screen, and we found no reliable trigger.** [...] a card started by push while the app was closed appeared in Control Center only, and moved to the Lock Screen and the Dynamic Island once the user touched it there (twice)."

> "**Established: the extension cannot reach the local network,** even when the app itself has been granted local network access. Connections to LAN addresses are refused by NECP; `mediaremoted`'s log shows it applies a "Network restriction" to the extension."

> "**Established: `mediaremoted` keeps the extension's process alive and reuses it after the app is reinstalled.**"

> "**Observed: iOS suspends the extension soon after it returns.**"

> "**Established: tapping the card opens the app that owns the session** [...] Nothing in the framework's public interface (SDK 27.2) chooses another app"

> "The app needs the `aps-environment` entitlement; without it `RemoteMediaSession.pushToStartToken` stays empty."

Surfaces named throughout: Control Center, Lock Screen, Dynamic Island. CarPlay is never mentioned. The log vocabulary ("endpoint", `ProactiveSystemEndpoint`) suggests the system treats a remote session as a route/endpoint beside the local one, not as a Now Playing client of the app.

### 4b. Remote sessions do not run on the simulator

https://github.com/Public-Vinyl-Radio/groovenet/issues/1542 **[fetch]**, spike comment dated 2026-12-17, read from the iOS 27.3 SDK and a simulator:

> "The simulator cannot run remote sessions." "`RemoteMediaSession.start` throws `internalFailure`, and the system log says" "`MRNowPlayingSessionErrorDomain Code=5 "remote sessions are not available"`" "`mediaremoted` logs `RemoteSessionEligibilityMonitor … notEligible` (an `OSEligibility` domain, `mendelevium`)" "and the simulator has no way to become eligible." "So every behaviour question below needs the real iPhone."

Also from that issue: "`mediaremoted` has an `MRDRemoteSessionStalenessController` with a `remoteSessionStalenessGraceInterval`, so a session nobody updates is eventually treated as stale." And on `requestToBecomeSystemPrimary()`: "It doesn't force the lock screen even in the foreground (`mediaremoted` accepts it and leaves the user-selected endpoint)." (that line restates the field notes above).

The matching PR https://github.com/Public-Vinyl-Radio/groovenet/pull/1549 **[fetch]** (merged 2026-12-17): "Remote sessions can't be seen on the simulator: iOS answers "remote sessions are not available" there." and "Local playback's lock screen is unchanged." In that app the two never run together: "In remote mode local playback is stopped, so the two never show at once."

Consequence for us: **an `internalFailure` from `RemoteMediaSession.start` or `requestToBecomeSystemPrimary` on a Mac-only setup says nothing about a phone.** The gate is an OS eligibility domain; whether it also depends on region or device class on real hardware is not documented anywhere I found.

### 4c. Local `MediaSession`: `requestToBecomeSystemPrimary` returning `internalFailure`

https://developer.apple.com/forums/thread/848425 "Possible iOS 27 Simulator bug with NowPlaying: metadata only appears after second lock cycle, playback buttons missing", Sep ’26, 0 replies. The thread itself would not load (429); the text below is the excerpt on the Media Player tag page **[fetch]**:

> "I start playback and call requestToBecomeApplicationPrimary(). It succeeds and isApplicationPrimary becomes true, but isSystemPrimary remains false. [...] Calling requestToBecomeSystemPrimary() directly has also consistently returned: internalFailure [...] I have not yet tested the same build on a physical iOS 27 device"

A Medium article ("SwiftUI: LockScreen/ControlCenter Media Control Two Ways") is described in search results as saying that calling `requestToBecomeSystemPrimary()` "will simply result in an Error for local playbacks" **[snippet]**; the page itself returned 403.

### 4d. NowPlaying framework beside MusicKit

- Thread 847151, kleneau, about a week ago **[fetch]**: switching to the NowPlaying framework did not change the CarPlay behaviour. This is the only public data point I found for the framework beside `ApplicationMusicPlayer`.
- https://github.com/xurble/overplay/issues/61 **[fetch]** (opened 2026-10-04, closed 2026-10-06): a MusicKit-only app took the opposite approach and stopped publishing anything itself. Acceptance criterion: "Overplay makes no `MPNowPlayingInfoCenter` writes" unless a diagnostic mirror is on, because the system host "already owns Now Playing for `ApplicationMusicPlayer`." Its open question cites thread 847151: "Does CarPlay's Now Playing template follow `ApplicationMusicPlayer`'s host on the installed iOS version?" The CarPlay items were **not verified** in a car ("has not used CarPlay since the rewrite").
- A project that keeps MusicKit on the shared centre and puts only its own stream player on an `MPNowPlayingSession` behind a debug switch, with a note that "pause and resume on the Lock Screen go to MusicKit" once the session is set up **[snippet]**; the PR page returned 404, so this is unverified.
- No write-up of a local `MediaSession` holding a declared `.playing` while MusicKit's out-of-process player makes the sound. Nobody has published a success or a failure for that.

### 4e. CarPlay Now Playing on iOS 27, other apps

- https://github.com/playola-radio/playola-radio-ios/pull/530 **[fetch]**, merged 2026-11-24: "On iOS 27, CarPlay's automatic mini player appears to replace the Now Playing button." "In the owner's car, tapping it did not open the full Now Playing screen, leaving listeners unable to reach Stop." Fix: `allowsMiniPlayer = false` on iOS 27+. Self-described as unconfirmed: "The cause is the best explanation from a screenshot and has not yet been confirmed in a car." It says nothing about which client the template reads.
- https://github.com/codybrom/Blankie/pull/125 **[fetch]**, merged 2026-10-14, `MediaSession` on an iPhone 17 Pro with the CarPlay scheme: "backend line, clean publishes, application primary, timer bar visible in CarPlay." Device console showed "Application exceeded audio metadata throttle limit", after which "the system drops updates, artwork included." The system "reads duration once per content id" and reads artwork once per item. Design rule: "The backend never activates the audio session; the primary request waits for playback to start." Single-client app, so no evidence about two clients.
- A crash on iOS 27.2 from the template stack passing CarPlay's limit of five, since Now Playing counts as a template the system pushes itself **[snippet]** (github.com/mtxmiller/LyrPlay/pull/132).
- Other iOS 27 CarPlay results in search (a navigation-banner overlap bug in Google Maps and Waze, an audiobook app restarting books) are unrelated to the Now Playing client **[snippet]**.

### 4f. An ADR that chose `MediaSession` for CarPlay without running it

https://raw.githubusercontent.com/djensenius/audiobookshelf-apple/main/docs/adr/0006-now-playing.md **[read]**, dated 2026-11-09. Typecheck-only ("Nothing in this spike was run."), but it records SDK facts read from the 27.2 swiftinterface:

- "`MediaSession` is `@available(iOSApplicationExtension, unavailable)`."
- "On macOS, the only things missing are `isSystemPrimary` and `requestToBecomeSystemPrimary()`, which are iOS-only."
- A single module that imports and uses both NowPlaying and MediaPlayer "typechecks cleanly" (mixing is not a compile error).
- On CarPlay: "The NowPlaying overview says it integrates with CarPlay, but nothing documents how the rate button behaves with this framework."

### 4g. `RemoteMediaSession` used for on-device playback

**No public example found.** Every project that calls `RemoteMediaSession.start` uses it for a device other than the phone (home-assistant/iOS#5690, closed unmerged 2026-12-15 after being split; tp/Louie#23, merged 2026-11-21, not verified on a signed device; groovenet; the field notes above). None of them runs a remote session while the same phone is the one making sound, and none mentions CarPlay.

---

## 5. How WebKit publishes Now Playing for a page (context)

**[read]** `Source/WebCore/platform/audio/cocoa/MediaSessionManagerCocoa.mm` on `main`, https://github.com/WebKit/WebKit/blob/main/Source/WebCore/platform/audio/cocoa/MediaSessionManagerCocoa.mm

As of commit 71fce45 (2026-12-09, "Adopt MPRemoteCommandCenter and MPNowPlayingInfoCenter instead of MediaRemote SPI", https://github.com/WebKit/WebKit/commit/71fce45fae43ef1f9aea3649cd1f10548e69e22f), `setNowPlayingInfo` publishes through the public API: `[center setPlaybackState:nowPlayingInfo.isPlaying ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused]` and `[center setNowPlayingInfo:info]` on `MPNowPlayingInfoCenter`, with the rate key forced to 0 when not playing. Two MediaRemote calls remain because, per the commit message, they "have no public replacement": `MRMediaRemoteSetCanBeNowPlayingApplication(true)` and `MRMediaRemoteSetParentApplication(MRMediaRemoteGetLocalOrigin(), sourceApplicationIdentifier)`, the latter being what attributes the GPU process's client to the host app. Before that commit the same function called `MRMediaRemoteSetNowPlayingApplicationPlaybackStateForOrigin(MRMediaRemoteGetLocalOrigin(), kMRPlaybackStatePlaying|Paused, …)` and `MRMediaRemoteSetNowPlayingInfoWithMergePolicy(info, MRMediaRemoteMergePolicyReplace)`. The `isPlaying` flag comes from the **media element's** platform session, not from script: `MediaElementSession::computeNowPlayingInfo()` sets `bool isPlaying = state() == PlatformMediaSession::State::Playing` (`Source/WebCore/html/MediaElementSession.cpp`), and `MediaSession::updateNowPlayingInfo` then overrides only duration, rate, position, title, artist, album and artwork (`Source/WebCore/Modules/mediasession/MediaSession.cpp`). Setting `navigator.mediaSession.playbackState` drives a separate platform session's begin/pause bookkeeping but is not what `isPlaying` is read from.

---

## 6. Code-level support (DTS) today

**[read]** https://developer.apple.com/support/technical/ (fetched 2026-12-23)

- Who: "Members of the Apple Developer Program and Apple Developer Enterprise Program can request code-level support for Apple frameworks, APIs, and tools. Support is provided in English via the developer forums or email."
- Forums first, as a step before submitting: "If you can’t find an answer, start a new thread with your question to get guidance from Apple engineers and other developers." The page's order is: check resources, search and post on the forums, try to debug, then "Still need help with your code?"
- The form: the "Start your request" button goes to **https://developer.apple.com/contact/request/code-level-support/**, which redirects to Apple Account sign-in. I did not sign in, so I have not seen the form's fields.
- What they ask for: "Submit only one support issue (a single, discrete problem) per request." "Provide a clear and detailed description [...] Include steps you’ve taken to solve the problem and conditions we should consider, such as failures on specific hardware or OS versions." "Ask a specific question and explain the outcome you expect". "Provide clear and concise steps to reproduce the issue." Supporting files: "A focused sample Xcode project, whenever possible", symbolicated crash reports and diagnostic logs, screenshots and videos, exact error text. "When you receive an acknowledgement email for your support request, you can reply with your files as attachments."
- Feedback number: the page asks for it explicitly only for beta software: "when you encounter an issue in beta software, we recommend that you always file a bug report via Feedback Assistant first, then include the Feedback Assistant ID in your support request." For a regression in release software the page doesn't require one, but both FB24840951 and FB25020681 exist and belong in the request.
- Limit of what DTS will say: "we’re not able to complete development work, provide details on APIs or system configuration settings that are internal to Apple, or describe functionality implementation in other apps."
- How many requests a membership includes: **no number is stated** on the Code-level Support page, the membership benefits page (https://developer.apple.com/programs/whats-included/, "Code-level support requests: Ask Apple engineers to help troubleshoot your code") or the account comparison page. The only public statement of the current rule is second-hand: https://developer.apple.com/forums/thread/761576 **[fetch]** ("Inquiry on Code-Level Support Quota and Additional Purchase Options", Aug ’24), where the poster pastes what they say is Apple's email reply: "Starting in June 2024, we've change our support process so that we no longer enforce the limit of 2 unpaid support incidents per year. For that reason, we've removed the ability to purchase incidents, or to query the balance of available incidents, from the account pages on developer.apple.com." The same poster says Code-Level Support "advised me to post questions on the Developer Forum." No Apple staff posted in that thread, so this is a developer's report of an Apple email, consistent with the number having vanished from Apple's own pages. Other search summaries say DTS aims to answer within three business days and now handles most requests in public on the forums, with email for what can't be public **[snippet]**.

Practical reading: there is already a forum thread with four reporters and no Apple reply, which is exactly the "posted on the forums, still stuck" case the page describes. A request through the form can cite thread 847151 and both Feedback numbers and attach a focused sample project.

---

## 7. How MediaRemote decides playback state and how the template resolves its player

Nothing from Apple. The solid public material is all log reading by third parties:

- **The entitlement behind `MPNowPlayingInfoCenter.playbackState` on iOS.** https://github.com/johnpc/cadence/pull/438 **[fetch]**, merged 2026-12-20, quoting an iPhone's log: "Ignoring setPlaybackState because application does not contain entitlement com.apple.mediaremote.set-playback-state". Commit message: "MPNowPlayingInfoCenter.playbackState is ignored without a private entitlement." An older forum thread, "Signing error when implementing playbackState reporting" (https://developer.apple.com/forums/thread/678108), is summarised in search results as the same log line plus a provisioning failure when the entitlement was added **[snippet]**. Apple's own page says only "This property only applies to macOS."
- **Election.** Same PR: "the app has two Now Playing clients (ours and WebKit's GPU-process client)", "mediaremoted elects the one producing audio, so WebKit's wins and stays elected while paused", and later "Popping nowPlayingAppStack → active client = none; lock-screen card gone". This is the closest public analogue to our two-client case: a second client in another process, attributed to the app through a parent-application link, wins because it makes the sound.
- **Simulator differs from a device.** https://github.com/KodeStar/audiosilo-frontend/pull/88 **[fetch]**, merged 2026-10-09 (iOS 26.6.2 era): "iOS works out the state from the audio session on a device (the iPhone's lock screen is right), but the Simulator is macOS underneath, where MPNowPlayingInfoCenter.playbackState is the source". "mediaremoted's log has the reason: the app's PlaybackState goes "Unknown to Paused" and never to Playing". "Setting it flips mediaremoted to Playing in the Simulator; a device ignores it." Their simulator CarPlay "showed a play button, a frozen 0:00 and a "0x" rate while the book played." A Mac-only test of declared state can therefore pass where a phone fails, or the reverse.
- **Player paths on macOS.** https://github.com/ungive/mediaremote-adapter/issues/41 **[fetch]** (2026-09-28 onwards, macOS 27.0 build 26A5425a): `MRMediaRemoteGetNowPlayingClients` lists every client; `MRNowPlayingPlayerPathCreate(MRMediaRemoteGetLocalOrigin(), client, nil)` plus `MRMediaRemoteGetNowPlayingInfoForPlayer` reads one client's info; `MRMediaRemoteSendCommandToPlayer` with a per-app path still reached the elected app because the daemon received `unresolvedPath = 〖 LOCL ❯ ❯ 〗`; `MRMediaRemoteGetPlaybackStateForPlayer` crashed. macOS only, private API, not usable in a shipping app; useful only for knowing what the daemon models.
- **"Inferred playback state" as a log phrase.** Search results describe a forum post showing `mediaremoted` logging a client "setting inferred playback state" and an older log line "_calculateActiveNowPlayingClient choosing inferred client" **[snippet]**. I did not open a page containing either.
- **How the CarPlay template resolves its player path.** The only public description is the original post of thread 847151 (`handlePlaybackQueueRequest` from `CarPlayTemplateUIHost` returning the app's default player throughout; no `contentItemChange` for the RemotePlayerService path posted to `CarPlayTemplateUIHost`, though posted to springboard, CarPlayApp and MediaRemoteUI) **[fetch]**. No per-player audio session id write-up found.

---

## 8. What I could not load or verify

- **Forum pages are rate-limited and bot-walled.** `curl` gets a "Security Verification" page; the fetch tool succeeds about once every few minutes and returns HTTP 429 otherwise. Loaded: thread 847151 (twice), thread 864278, thread 761576, and the CarPlay, Media Player and MusicKit tag listings (first page of each, sorted by last update; the MusicKit listing shows nothing else on this subject since October). **Not loaded:** threads 848425 (only its tag-page excerpt), 848392 (title unknown; returned by search next to the others; tried seven times), 773870, 678108, 804008, and `/forums/activities/1588080`.
- **Apple staff badges:** the fetch tool reported no staff marker on any post in 847151 or 864278; the tag listings don't show staff markers at all. I could not inspect the raw HTML to confirm how a staff badge would render.
- **web.archive.org** is blocked for the fetch tool, so no archived copy of the thread was compared.
- **The DTS request form** sits behind sign-in; its fields are unseen.
- **Release notes for iOS 27.3.1 and Xcode 27.4** don't exist as pages. The 27.x pages aren't split by build, so "which beta" can't be answered from them.
- **Medium article** (403) and one GitHub PR (404) from search results were not readable.
- **GitHub code search** needs sign-in; projects calling `RemoteMediaSession.start` were found by web search only, so the list is not exhaustive.
- **Mastodon and personal blogs:** searches returned nothing on this bug beyond one Substack overview of the framework (https://antongubarenko.substack.com/p/ios-27-now-playing-framework, 2026-10-27 **[fetch]**), which reports no bugs and doesn't cover MusicKit or CarPlay behaviour.
- All GitHub PR and issue pages are **[fetch]**, so their quotes passed through the fetch tool's extraction. The two raw Markdown files and everything from developer.apple.com/documentation, the WWDC pages, the RSS feed and WebKit are first-hand.
