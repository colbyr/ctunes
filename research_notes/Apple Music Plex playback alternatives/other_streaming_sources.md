# Sources of gap-filling audio, other than Apple Music, that an iOS app can play in its own process

All facts were checked on 2026-11-25 unless a different date is given. Labels used in the findings:

- **[doc]**: the provider's own documentation, terms, spec or source code.
- **[dev]**: a developer's or user's report (forum, issue tracker, write-up).
- **[secondary]**: an aggregator, press article or a search-result snippet of a page that could not be fetched directly.

Product rule this is measured against (from `notes/apple-music.md` in the repo): "the library is home and the other source only fills gaps", with the gap songs sitting in the same queue as library tracks.

## Overall: which sources can put full-length gap audio into the app's own process, as of November 2026?

### Takeaway
No mainstream catalogue is open today to an independent developer for full-length, in-process playback: TIDAL is the only one with a public in-process iOS player SDK, and it serves 30-second previews to third-party clients while requests for the higher tier go unanswered. The routes that are real today are previews (TIDAL, Apple, Deezer, SoundCloud), open or Creative Commons catalogues (Audius, Jamendo, Internet Archive), and acquisition, where the missing album lands in the server and plays as an ordinary library track.

### Cited Findings

| Source | How a third-party iOS app gets access | What the audio is | In-process full tracks for an indie today? | Terms that matter | Evidence |
|---|---|---|---|---|---|
| TIDAL | Self-serve app registration; client gets the "Third party" tier; a higher tier exists but has no visible application route | HLS or DASH manifest; AAC, FLAC, hi-res FLAC, Atmos; FairPlay DRM where `drmData` is present; played by TIDAL's Swift player (AVQueuePlayer inside the host app) | No. Previews only (`FULL_REQUIRES_HIGHER_ACCESS_TIER`) | Developer terms could not be read (behind sign-in) | [API spec](https://tidal-music.github.io/tidal-api-reference/tidal-api-oas.json), [SDK repo](https://github.com/tidal-music/tidal-sdk-ios), [discussion 413](https://github.com/orgs/tidal-music/discussions/413) |
| Qobuz | Partner agreement only; individuals refused | Not verified from a primary source in this pass | No | Not public | [Roon forum, Jan 2022](https://community.roonlabs.com/t/is-there-a-qobuz-rest-api/183752) |
| Deezer | Simple API behind login; native SDK deprecated | 30-second MP3 extracts only | No | "full-length tracks URLs must never be accessible to the end-user"; offline storage "strictly forbidden" | [Deezer guidelines](https://developers.deezer.com/guidelines) |
| Spotify | Dev mode needs Premium, one client ID, five users | Plays in the Spotify app, not the host | No, and mixing is banned | "Do not create any product or service which is integrated with streams or content from another service" | [Spotify Developer Policy, 15 May 2025](https://developer.spotify.com/policy) |
| SoundCloud | API registration | AAC HLS (160k, 96k) | Technically yes, but not permitted beside other content | Bars "any playback experience which aggregates and streams User Content with content from other services"; no offline | [SoundCloud API Terms, 30 Mar 2024](https://developers.soundcloud.com/docs/api/terms-of-use) |
| YouTube / YouTube Music | YouTube Data API and embedded player only | Embedded video player | No | Background play is prohibited | [YouTube Developer Policies](https://developers.google.com/youtube/terms/developer-policies) |
| Amazon Music | Closed beta, approved partners | Not documented publicly; a "DRM Playback" section exists | No | Amazon must validate and approve the integration | [Amazon Music program overview](https://developer.amazon.com/docs/music/get_started_program-overview.html) |
| Napster | Consumer streaming ended January 2026 | n/a | No | n/a | [Vice](https://www.vice.com/en/article/napster-abruptly-pivots-to-ai-as-its-streaming-service-goes-down) |
| Bandcamp | API for labels and merch partners only | n/a | No | n/a | [Bandcamp developer page](https://bandcamp.com/developer) |
| Audius | Free API, optional API key | MP3 over HTTP with Range | Yes | Credit artists; per-track Open Music License since July 2025 | [Audius stream endpoint](https://docs.audius.org/developers/api/stream-track), [Audius ToS update](https://blog.audius.co/posts/audius-terms-of-service-update) |
| Jamendo | Free API for non-commercial use | Not confirmed in this pass | Yes, non-commercial | No cache-by-design or offline; credit and backlink | [Jamendo API terms](https://devportal.jamendo.com/api_terms_of_use) |
| Internet Archive | Open metadata API and download permalinks | Plain MP3, Ogg, FLAC files | Yes | Per-item rights; no app-specific terms found | [archive.org developer notes](https://gist.github.com/jjjake/e929a84535a5fc433aec) |
| Apple Music previews | MusicKit or iTunes Search API | Plain AAC preview URL | Previews only, and the terms are restrictive | "full songs must be enabled for playback"; promo previews "streamed only", no "independent entertainment value" | [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/), [iTunes Search API terms](https://performance-partners.apple.com/search-api) |
| Acquisition (iTunes Store, Qobuz store, Bandcamp, Lidarr) | Links out, or the server owner's own automation | An ordinary library file | Yes, by construction | Link-out rules in App Store guideline 3.1.1(a) | [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) |

- [dev] At least 20 threads opened between 28 September and 22 November 2026 in TIDAL's developer discussions ask for full-length playback access, and every one is marked unanswered — [TIDAL discussions list](https://github.com/orgs/tidal-music/discussions?discussions_q=playback+full+length)
- [dev] Open-source player maintainers report the same wall across services: "both TIDAL and Qobuz revoked their API keys/tokens for free open source use a long time ago" and "you will have to pay for native TIDAL or Qobuz integration" (search snippet of a moOde forum post, not fetched; two moOde threads were returned and the exact post was not confirmed) — [moOde forum](https://moodeaudio.org/forum/showthread.php?pid=45504)

### Inferences
- Every catalogue with major-label music either keeps full playback for commercial partners (TIDAL, Qobuz, Amazon), keeps it inside its own app (Spotify), or forbids it outright (Deezer, YouTube). An independent developer's realistic choices in late 2026 are previews, open catalogues, or acquisition.
- TIDAL is the one to watch: the engineering is done and public (an in-process Swift player, a third-party tier, a `playback` scope), and only the access decision is missing.
- The open catalogues (Audius, Jamendo, Internet Archive) are technically ideal for a single AVPlayer, but they will rarely hold the specific artist or album a library is missing, so they do not serve the "fill this gap" job.

### Gaps
- Catalogue sizes were not found on a primary source for any service; TIDAL's pricing page says only "millions of tracks" (search snippet) — [TIDAL pricing](https://tidal.com/pricing).
- Prices are from search snippets only: TIDAL Individual at $11.99/month in the US from 3 August 2026 ([TIDAL pricing](https://tidal.com/pricing)); Qobuz Studio Solo at $12.99/month or $129.99/year ([third-party tracker](https://recurdash.com/subscription-pricing/qobuz)). Neither page was fetched.

## TIDAL: the open developer platform and tidal-sdk-ios

### Takeaway
The Player module is a Swift package that runs in the host app's process on AVQueuePlayer and leaves the audio session category, now-playing info and remote commands to the host, which is exactly the shape wanted. But as of November 2026 a third-party client gets 30-second previews only, even for a logged-in subscriber, and TIDAL has no visible process for granting the higher tier.

### Cited Findings

What TIDAL documents:

- [doc] The API spec (version 1.10.269) says "Access tiers are hierarchical and assigned per client" and that "Your client's tier is shown on the developer dashboard". The tiers that appear in the spec are `INTERNAL` (364 operations), `THIRD_PARTY` (101) and `PARTNER` (1, `trackFiles`) — [TIDAL API spec](https://tidal-music.github.io/tidal-api-reference/tidal-api-oas.json)
- [doc] `GET /trackManifests/{id}` is a `THIRD_PARTY` tier endpoint. It accepts client credentials, or the authorization code flow with the `playback` scope ("Required to play media content and control playback", itself a `THIRD_PARTY` scope). Parameters: `manifestType` `HLS` or `MPEG_DASH`; `formats` `HEAACV1`, `AACLC`, `FLAC`, `FLAC_HIRES`, `EAC3_JOC`; `usage` `PLAYBACK` or `DOWNLOAD`; `uriScheme` `HTTPS` or `DATA` — [TIDAL API spec](https://tidal-music.github.io/tidal-api-reference/tidal-api-oas.json)
- [doc] The manifest response carries `trackPresentation` (`FULL` or `PREVIEW`) and `previewReason`, "Why a preview is served instead of the full track": `FULL_REQUIRES_SUBSCRIPTION`, `FULL_REQUIRES_PURCHASE` or `FULL_REQUIRES_HIGHER_ACCESS_TIER` — [TIDAL API spec](https://tidal-music.github.io/tidal-api-reference/tidal-api-oas.json)
- [doc] The manifest's `drmData` names `FAIRPLAY` or `WIDEVINE` with a licence URL and certificate URL, and is described as "DRM data. Absence implies no DRM." The spec also returns track and album normalization data (replay gain, peak) — [TIDAL API spec](https://tidal-music.github.io/tidal-api-reference/tidal-api-oas.json)
- [doc] The Player README: the module "encapsulates the playback functionality of TIDAL media products" and "uses Apple's `AVPlayer` as the media player". It requires the Auth and EventProducer modules — [Player README](https://github.com/tidal-music/tidal-sdk-ios/blob/main/Sources/Player/README.md)
- [doc] The same README: "currently only the `Client Credentials` flow is publicly supported. This enables the test app to play 30-second tracks previews. Full length playback is only enabled when the client is authenticated through `Device Login` or `Authorization Code Flow`." — [Player README](https://github.com/tidal-music/tidal-sdk-ios/blob/main/Sources/Player/README.md)
- [doc] The repo is Apache-2.0, created 2024-05-28, with release 0.15.3 committed on 2026-11-24 and a push on 2026-11-25, so it is actively maintained. The package supports iOS 15, macOS 12 and tvOS 15. Source folders: Auth, Common, EventProducer, Offliner, Player, TidalAPI — [tidal-sdk-ios](https://github.com/tidal-music/tidal-sdk-ios)
- [doc] Read from the source on 2026-11-25 (main branch):
  - Playback goes through `PlaybackEngine/Internal/AVQueuePlayer/AVQueuePlayerWrapper.swift`, with a `CrossfadingPlayerWrapper.swift` beside it.
  - `Common/DRM/` holds `FairPlayLicenseFetcher.swift`, `StreamingLicenseLoader.swift` and `StoredLicenseLoader.swift`, which use `AVContentKeySession`.
  - `OfflineEngine/` holds a downloader, a licence downloader and a GRDB store; `PlaybackEngine/Internal/Cache/` is a play cache.
  - Nothing under `Sources/Player` references `MPNowPlayingInfoCenter` or `MPRemoteCommandCenter`, and nothing calls `setCategory` or `setActive`. The player reads the shared `AVAudioSession` for route information, sets the preferred sample rate, and monitors interruptions, route changes and media-services resets.
  - The `Player` class exposes `load`, `setNext`, `skipToNext`, `play`, `pause(fadeDuration:)`, `seek`, `offline(mediaProduct:)` and `deleteOffline`.
  - `ProductType` has three cases: `TRACK`, `VIDEO` and `UC(url: URL)`.
  - — [tidal-sdk-ios source](https://github.com/tidal-music/tidal-sdk-ios/tree/main/Sources/Player)
- [doc] The developer portal's embed generator says "Playback is limited to 30 seconds." — [TIDAL Developer Portal](https://developer.tidal.com/)
- [doc] TIDAL staff (stefanmoro, Maintainer), 20 September 2023: "Media playback is one of the features we expect to be most requested by devs building on TIDAL Developer Platform"; the team was "investigating and working on" it, to be opened "in stages", working with label partners — [discussion 8](https://github.com/orgs/tidal-music/discussions/8)
- [doc] TIDAL staff, 21 September 2023, on integrating TIDAL into a third-party client: "Unfortunately we are currently not planning for such a solution." On 17 October 2023: "As of today, TIDAL connect integrations goes through a separate process." — [discussion 9](https://github.com/orgs/tidal-music/discussions/9)
- [doc] The web SDK rollout (cross-posted 23 January 2024) introduced "the possibility for web apps built on TIDAL Developer Platform to do playback of TIDAL preview tracks" (search snippet) — [discussion 40](https://github.com/orgs/tidal-music/discussions/40)

What developers report:

- [dev] 1 October 2026, a private iOS app for one subscriber: "We successfully integrated the TIDAL iOS SDK, including authentication, catalog search and the Player module. However, playback is limited to previews and returns: FULL_REQUIRES_HIGHER_ACCESS_TIER". No replies — [discussion 403](https://github.com/orgs/tidal-music/discussions/403)
- [dev] 9 October 2026, a macOS player on tidal-sdk-ios: 30-second previews with `FULL_REQUIRES_HIGHER_ACCESS_TIER` despite a valid login and subscription; asks how to request a higher tier. No replies — [discussion 413](https://github.com/orgs/tidal-music/discussions/413)
- [dev] 2 October 2026: "the dashboard does not appear to provide a submission button or application form" for Production Mode. Two other developers (8 October and 15 November 2026) report the tier shown as "Third party" and `trackPresentation: PREVIEW` for an active subscription. No TIDAL reply — [discussion 404](https://github.com/orgs/tidal-music/discussions/404)
- [dev] 3 November 2026, on the 2023 media playback thread: "I've waited two years and have now given up. I also cancelled my TIDAL subscription which I was hoping to use for testing." — [discussion 8](https://github.com/orgs/tidal-music/discussions/8)
- [dev] The same 3 November 2026 comment quotes a statement attributed to TIDAL: "We aim to open up for full-length playback through the SDK at the same time as we open up for "production mode requests"", with the API and SDK leaving beta first and a target of "the end of this year". The original author and date are not visible on the page — [discussion 8](https://github.com/orgs/tidal-music/discussions/8)
- [dev] A third-party iOS TIDAL client built in April 2026 reports "development credentials return `PENotAllowed` for streaming operations", that production "requires formal review by Tidal including source code review", and that the app is "parked pending access to the Tidal developer programme for production credentials" — [developer write-up](https://t0lkim-dev.pages.dev/projects/teentidal/)
- [secondary] An API catalogue states that "audio bytes flow exclusively through the official TIDAL Player SDK; the Playback API only issues signed manifests". This is not TIDAL's own wording — [API Evangelist profile](https://github.com/api-evangelist/tidal)
- [dev] An open-source desktop player says TIDAL works only with "a client ID (API key) from an official Tidal Application which uses unencrypted streams", and that shared keys get revoked (search snippet). This is the unofficial route and is ruled out — [Strawberry forum](https://forum.strawberrymusicplayer.org/post/3317)

### Inferences
- The Player runs in the host process and under the host's audio session. That removes the cross-process problems the Apple Music spike hit (two sessions fighting, remote commands routed to another process, the background takeover refusal, the car reading the wrong player), because there would be one now-playing app and one session. It is still TIDAL's player object, not the app's own AVPlayer: a mixed queue would be two players in one process, which is a far easier handoff than two processes.
- The two developer accounts differ (April 2026: `PENotAllowed`; October 2026: previews with a stated reason). The likely explanation is that the manifest endpoint started serving previews to third-party clients during 2026, but that is not confirmed.
- TIDAL previews are available today to any registered app, in process, without a user login. That makes TIDAL the cleanest preview source if previews are wanted at all.
- Whether an app may fetch the manifest itself and hand an unprotected HLS URL to its own AVPlayer is not stated anywhere I could read. The SDK's event reporting (EventProducer) is a required dependency of the Player, which suggests TIDAL expects playback through its player.
- `ProductType.UC(url:)` suggests the TIDAL player can play user-uploaded content from a URL. Whether it would play an arbitrary non-TIDAL URL is untested, and it would invert the design (TIDAL's player as the one engine).

### Gaps
- TIDAL's Developer Terms could not be read: the portal is a single-page app that loads the terms from the API after sign-in. Whether they allow combining TIDAL playback with other content in one queue, caching, or commercial distribution is unknown.
- The approval process and criteria for the higher tier are not documented anywhere public, and TIDAL has not answered the public requests.
- The origin and date of the "end of this year" statement are unverified.
- Whether full-length manifests for a higher-tier client are always FairPlay-protected is unknown.

## Qobuz: is there an API for independent developers?

### Takeaway
No. Qobuz gives API credentials to commercial partners only and has told an individual developer so directly; its public documentation is gone. Partners such as Roon and Audirvana get access through a partnership, and nothing about the stream format or terms is published.

### Cited Findings
- [dev] 3 January 2022: a developer who applied was asked "Is this a commercial application?" and told "We are not able to provide API credentials to individual users." Another poster notes Qobuz "pulled the public docs a while back" — [Roon community](https://community.roonlabs.com/t/is-there-a-qobuz-rest-api/183752)
- [doc] The repository that used to hold Qobuz's API documentation returned HTTP 404 on 2026-11-25 — [github.com/Qobuz/api-documentation](https://github.com/Qobuz/api-documentation)
- [secondary] "API access requires contacting Qobuz directly at api@qobuz.com to obtain an app_id and app_secret"; the API is described as partner-only, aimed at hardware makers and streaming integrators (search snippet of API catalogue pages for Qobuz; not Qobuz's own wording, and the address was not confirmed on a Qobuz page) — [apis.io Qobuz profile](https://apis.io/providers/qobuz/)
- [secondary] A commercial music-API vendor states "Qobuz API access is partner-only" — [MusicAPI docs](https://musicapi.com/docs/user-authentication/configuring-qobuz)
- [dev] "Qobuz can not be made to work as they will not give individual API tokens for users anymore" (search snippet) — [Strawberry forum](https://forum.strawberrymusicplayer.org/post/3317)
- [dev] A Volumio forum post describes the route as contacting Qobuz to start a partnership, after which Qobuz provides its SDK and integration guidelines (search snippet, secondhand; the exact post was not confirmed) — [Volumio community](https://community.volumio.com/t/qobuz-connect-feature/12065/65)
- [doc] Qobuz Connect launched in May 2025 and had "over 100 partners" by December 2025 — [Qobuz press release](https://community.qobuz.com/press-en/qobuz-connect-celebrates-over-100-partners)
- [doc] StreamUnlimited integrated Qobuz Connect into StreamSDK 25.02 — [StreamUnlimited](https://www.streamunlimited.com/qobuz-connect-now-available-via-streamsdk/)
- [dev] Open-source libraries get credentials by scraping them from the Qobuz web player. This is the reverse-engineered route and is ruled out — [QobuzApiSharp](https://github.com/DJDoubleD/QobuzApiSharp)

### Inferences
- Qobuz is the service that personal-library software most often merges in (Roon, Audirvana, Volumio, Lyrion), so it is the best fit in principle. In practice it is closed to a one-person app unless Qobuz agrees to a partnership, and its first question is whether the app is commercial.
- Qobuz Connect does not help: it makes a device a playback target for the Qobuz app, the opposite of bringing Qobuz audio into another app's queue.

### Gaps
- Whether Qobuz streams are plain FLAC or MP3 file URLs playable in AVPlayer was not verified from any primary source in this pass; the documentation page I tried for the unofficial API returned 404. Third-party players on many platforms decoding Qobuz with their own engines suggests unprotected files, but that is not confirmed here.
- Qobuz's partner terms (caching, mixing with other content, fees) are not public.
- No report from 2025 or 2026 of an individual developer being granted or refused access was found; the direct refusal is from January 2022.

## Deezer, Spotify, SoundCloud, YouTube Music, Amazon Music, Napster, Bandcamp, Audius, Internet Archive, Free Music Archive, Jamendo

### Takeaway
None of the commercial services permits a third-party iOS app to play full tracks in process beside other content: Spotify and SoundCloud forbid the mixing by name, Deezer and YouTube forbid the playback itself, Amazon is partner-only and Napster has stopped streaming. Audius, Jamendo and the Internet Archive do allow it, with attribution, for catalogues of independent and public-domain music.

### Cited Findings

Deezer:

- [doc] "Except for 30s. extracts mp3s, full-length tracks URLs must never be accessible to the end-user from your application." — [Deezer guidelines](https://developers.deezer.com/guidelines)
- [doc] API use gives "Full data access, but no audio streaming available except 30s extracts", and "Local Storage/Offline Storage of audio data is strictly forbidden." — [Deezer guidelines](https://developers.deezer.com/guidelines)
- [secondary] Deezer's developer FAQ says the Native SDK "has been deprecated" and is no longer supported, and that "for legal reasons" Deezer can't provide the audio file directly from its API (search snippet; the page redirected to a login when fetched) — [Deezer FAQ for developers](https://support.deezer.com/hc/en-gb/articles/360011538897-Deezer-FAQs-For-Developers)
- [doc] The iOS SDK page now shows only "You have to login to accept the terms and conditions of the simple API." — [Deezer iOS SDK page](https://developers.deezer.com/sdk/ios)
- [dev] October 2025: with API access unavailable to users, a Deezer community manager said the company is building new ways to ensure proper use and will reconsider access conditions (search snippet) — [Deezer community](https://en.deezercommunity.com/features-feedback-44/api-auth-impossible-80857)

Spotify:

- [doc] Developer Policy, "Effective as of 15 May, 2025", section III.5: "Do not create any product or service which is integrated with streams or content from another service." — [Spotify Developer Policy](https://developer.spotify.com/policy)
- [doc] Section III.7 bars developers to "segue, mix, re-mix, or overlap any Spotify Content with any other audio content". Section IV.1: streaming "shall only be made available to subscribers to the Premium Spotify Service". Section IV.2: "commercial uses are not permitted for SDAs" — [Spotify Developer Policy](https://developer.spotify.com/policy)
- [doc] The iOS SDK lets an app "offload complexity to the main Spotify application such as: playback, authentication, networking, and offline caching", with "Always-in-sync Playback (via the Spotify main application)" and interaction with "the Spotify app running in the background as a service" — [Spotify iOS SDK](https://developer.spotify.com/documentation/ios)
- [doc] "The Spotify Platform can not be used to develop commercial streaming integrations." (search snippet) — [Spotify iOS SDK reference](https://developer.spotify.com/documentation/ios/reference)
- [doc] 6 February 2026: "Development Mode use will require a Spotify Premium account", "Developers will be limited to one Development Mode Client ID", "Each Client ID will be limited to up to five authorized users", applied to new client IDs from 11 February 2026 — [Spotify developer blog](https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security)
- [dev] The Spotify plugin for Lyrion Music Server runs on librespot, and its README says the approach is "probably forbidden by Spotify" (search snippet). Ruled out — [Spotty plugin](https://github.com/michaelherger/Spotty-Plugin)

SoundCloud:

- [doc] API Terms of Use, "Effective Date: 30 March 2024", prohibit "any playback experience which aggregates and streams User Content with content from other services" — [SoundCloud API terms](https://developers.soundcloud.com/docs/api/terms-of-use)
- [doc] An app "must not offer offline access to any User Content"; caching is allowed only "to the extent reasonably necessary" for a session. Apps must credit the uploader and SoundCloud with backlinks, and must not access "content that is available only to SoundCloud Go subscribers" — [SoundCloud API terms](https://developers.soundcloud.com/docs/api/terms-of-use)
- [doc] 15 September 2025: the streams endpoint added `hls_aac_160_url` and `hls_aac_96_url`. "We plan to remove Progressive HTTP, HLS MP3 and HLS Opus transcodings from our APIs on December 31, 2025." `preview_mp3_128_url` stays — [SoundCloud developer blog](https://developers.soundcloud.com/blog/api-streaming-urls)

YouTube and YouTube Music:

- [doc] YouTube's Developer Policies list "Allowing background play of the YouTube video player" among prohibited uses, and bar using the API to modify the standard playback function of the player (search snippet) — [YouTube Developer Policies](https://developers.google.com/youtube/terms/developer-policies)
- [secondary] August 2024: reporting that YouTube "may be cracking down on API wrapper apps like Musi", an iOS background-listening app described as operating in a grey area — [Digital Music News](https://www.digitalmusicnews.com/2024/08/11/is-youtube-cracking-down-on-api-wrapper-apps-like-musi/)

Amazon Music:

- [doc] "The Web API is currently in Beta and subject to changes. Use the "Contact us" links to request access." "Access to the APIs will be limited until the implementation is validated and approved by amazon music." — [Amazon Music program overview](https://developer.amazon.com/docs/music/get_started_program-overview.html)
- [doc] The older Device API is deprecated: "we are no longer onboarding or certifying application of this API." There is no public iOS SDK; interested parties are asked to contact Amazon — [Amazon Music program overview](https://developer.amazon.com/docs/music/get_started_program-overview.html)
- [doc] The Web API's playback section describes "full audio playback capabilities for users of all subscription tiers" behind a `music::playback` scope, for approved developers (search snippet) — [Amazon Music playback overview](https://developer.amazon.com/docs/music/API_playback_overview.html)

Napster:

- [secondary] January 2026: Napster stopped operating as a music streaming service and pivoted to AI; one report dated 5 January 2026 says streaming halted abruptly (search snippets) — [Vice](https://www.vice.com/en/article/napster-abruptly-pivots-to-ai-as-its-streaming-service-goes-down), [American Songwriter](https://americansongwriter.com/napster-is-no-longer-a-music-streaming-service-in-surprising-rebrand)
- [secondary] An API directory listed the Napster API as dead on 1 April 2026 — [API Bouncer](https://www.apibouncer.com/apis/1306/napster)

Bandcamp:

- [doc] "Labels and merchandise fulfillment partners can interact with their accounts via the Bandcamp API"; the APIs are Account, Sales Report and Merch Orders, with registration by email. There is no catalogue, streaming or fan-collection API — [Bandcamp developer page](https://bandcamp.com/developer)

Audius:

- [doc] "The Audius API is entirely free to use. We ask that you adhere to the guidelines in this doc and always credit artists." (search snippet) — [Audius REST API guide](https://docs.audius.org/developers/guides/rest-api)
- [doc] The stream endpoint is `GET /tracks/:track_id/stream`: "Stream an mp3 track. This endpoint accepts the Range header for streaming." An optional `api_key` "is required for tracks that only allow specific API keys" (search snippet) — [Audius stream endpoint](https://docs.audius.org/developers/api/stream-track)
- [doc] Since July 2025 the terms reference separate API Terms and an "Open Music License: A new custom Audius license that governs the use of your tracks by third parties accessing the Audius API" — [Audius blog](https://blog.audius.co/posts/audius-terms-of-service-update)

Jamendo:

- [doc] "The API may be used freely for non-commercial uses." Commercial use, including advertising or affiliate revenue, needs an agreement with Jamendo — [Jamendo API terms](https://devportal.jamendo.com/api_terms_of_use)
- [doc] "Applications must not be specifically designed to cache the content nor offering an offline access to the content." Apps must credit the artist and Jamendo and "provide a direct backlink". The terms were "last modified on September 17, 2013" — [Jamendo API terms](https://devportal.jamendo.com/api_terms_of_use)

Internet Archive and Free Music Archive:

- [doc] Files are served from permalinks of the form `archive.org/download/<identifier>/<filename>`, described as suited to "high performance downloads"; the Metadata API lists each item's files (search snippet) — [archive.org developer notes](https://gist.github.com/jjjake/e929a84535a5fc433aec)
- [doc] Audio items commonly carry VBR MP3, Ogg Vorbis and FLAC derivatives (search snippet) — [Internet Archive help](https://help.archive.org/?p=896)
- [secondary] The Free Music Archive's API is reported as shut down because of server load (a third-party page dated 8 October 2026; FMA's own statement was not found). FMA was acquired by Tribe of Noise — [Freedom251](https://freedom251.com/apps/free-music-archive/), [Wikipedia](https://en.wikipedia.org/wiki/Free_Music_Archive)

### Inferences
- Spotify and SoundCloud are excluded twice over: once by how the audio is delivered or licensed, and again by an explicit clause against the product this app wants to be (one queue mixing their content with another source).
- SoundCloud's AAC HLS would play in AVPlayer if it is unencrypted, which the blog post does not say. It does not matter while the aggregation clause stands.
- Audius is the only service here that is both free of DRM and positively inviting to third-party players. Its catalogue is independent and electronic-leaning uploads, so it would behave as a separate discovery source, not as a way to complete a known artist's discography.
- The Internet Archive's Live Music Archive is a real gap-filler for one genre of library (taper-friendly live recordings), as direct FLAC and MP3 files with no account.

### Gaps
- Whether SoundCloud removed progressive MP3 on 31 December 2025 as planned, and whether its AAC HLS is encrypted, were not confirmed.
- No public YouTube Music API was found, but I did not find a statement from Google saying so, and the clause on separating audio from video was not verified in this pass.
- Audius API Terms and the Open Music License text were not read; whether every track may be played by a third-party app, and the catalogue size, are unknown.
- The Internet Archive's terms for third-party streaming apps were not found; rights are per item.
- Jamendo's catalogue size and current rate limit were not found on its own pages (third-party sites cite about 35,000 requests a month).
- KKBOX and nugs.net (both integrated by Roon) were not researched.

## Plex's own ecosystem

### Takeaway
Plex had exactly this feature, TIDAL merged into the music library and Plexamp, and it ended on 28 October 2024 with no replacement announced in the two years since. Nothing in Plex today streams music the library lacks, and no evidence was found that a Plex server can present an outside catalogue as ordinary tracks.

### Cited Findings
- [doc] Plex, 19 August 2024: "TIDAL functionality will be turned off for Plex users on October 28, 2024." Plex stopped renewing TIDAL subscriptions billed through Plex from 26 September 2024. The announcement gives no reason beyond TIDAL ending the integration — [Plex forum announcement](https://forums.plex.tv/t/tidal-integration-with-plex-ending-october-28-2024/885728)
- [doc] Items added from TIDAL with "Add to library" stay listed but cannot be played after that date; Plex announced no replacement service — [Plex forum announcement](https://forums.plex.tv/t/tidal-integration-with-plex-ending-october-28-2024/885728)
- [dev] Plexamp users said they relied on the integration to fill in the blanks on songs they didn't own and for discovery; Plex staff said the change "only affects the Plex integration" (search snippet) — [Plex forum](https://forums.plex.tv/t/plex-ends-tidal-support-will-this-affect-plexamp/886469)
- [dev] 13 August 2025, a year on: "Any update?" answered by another user with "I'm sorry there is no update on that." In November 2025 users were still asking for TIDAL back or for Qobuz. No Plex staff reply — [Plex forum](https://forums.plex.tv/t/one-year-ago-we-found-out-tidal-was-being-removed/929127)
- [dev] 16 February 2026: a user asks for a way to find albums missing from artists' discographies and to hear of new releases; the only reply points to a third-party tool, "Totality" — [Plex forum](https://forums.plex.tv/t/finding-gaps-and-new-releases-in-plexamp/936409)
- [dev] While the integration existed, Plex showed missing albums on each artist page and a "New releases on TIDAL" hub (older thread, search snippet) — [Plex forum](https://forums.plex.tv/t/new-section-from-plexamp/876071)
- [doc] Plex Pass features named in the announcement as continuing without TIDAL: downloads for personal music, Sonic Sage and Guest DJ — [Plex forum announcement](https://forums.plex.tv/t/tidal-integration-with-plex-ending-october-28-2024/885728)

### Inferences
- The closest precedent for this product, built by a company with a commercial TIDAL deal, was withdrawn by TIDAL's decision. A partner-level integration is therefore not a stable foundation even when granted.
- Plex's TIDAL shelf on the artist page ("missing albums") is the same surface the prototype uses for its "More on Apple Music" shelf, so Plexamp users already know the pattern and miss it.
- A Plex server serves what is in its library folders. The only way an outside album becomes an "ordinary track" is for its files to be added, which is the acquisition route below.

### Gaps
- Why TIDAL ended the integration is not stated by either company in what I read.
- One forum user claimed a replacement "is being worked on" that uses libraries shared with the user; no Plex source confirms it.
- I found no Plex documentation on whether the server can proxy or expose an external catalogue (the old plugin system was not researched). Treat "it cannot" as unverified.
- Plexamp's current release notes were not read, so a feature added in late 2026 could have been missed.

## How other personal-library players handle "not in your library"

### Takeaway
Every player that merges a streaming catalogue into a personal library does it with TIDAL or Qobuz under a commercial partnership, usually inside a paid product (Roon, Audirvana, Volumio Premium). Players without such deals (Symfonium, Plexamp since 2024) simply do not offer it.

### Cited Findings
- [doc] Roon: "Experience a truly unified music collection"; when a streaming service is added, "Roon interleaves your local media with millions of streaming tracks". Services listed: TIDAL, Qobuz, KKBOX and nugs — [Roon compatibility page](https://roon.app/compatibility/music)
- [doc] Roon says it ingests the streaming catalogues daily and links them to the user's library; browsing KKBOX shows Roon's own database of it, so new albums can appear with a delay (search snippet) — [Roon KKBOX help](https://help.roonlabs.com/portal/en/kb/articles/kkbox)
- [dev] Roon playlists can combine local files with TIDAL and Qobuz tracks in one list (search summary of Roon community results; the specific post was not identified, so the link is the nearest thread returned) — [Roon community](https://community.roonlabs.com/t/how-does-roon-integrate-with-tidal-under-the-hood/241980)
- [doc] Audirvana lists TIDAL, Qobuz and Presto Music as integrated streaming services beside local files (search snippet) — [Audirvana](https://audirvana.com/music-server-streamer/)
- [secondary] Volumio's TIDAL and Qobuz integration requires its paid Premium subscription (search snippet) — [review](https://hometheaterhifi.com/reviews/audio-player/media-streamer/volumio-rivo-plus-streamer-review/)
- [doc] Volumio's October 2024 certification sheet lists TIDAL Connect and Qobuz as available and certified (search snippet) — [Volumio PDF](https://volumio.com/wp-content/uploads/2024/10/Features-streaming-services-certifications.pdf)
- [doc] Lyrion Music Server's plugin directory lists Qobuz, "TIDAL local", "Deezer local", Spotify (via librespot), SoundCloud, Bandcamp, YouTube and Archive.org plugins (search snippet) — [Lyrion plugin directory](https://lyrion.org/plugins/directory)
- [doc] Symfonium describes itself as "a premium Android music player for local files, media servers and cloud libraries". Its sources are local files, Plex, Emby, Jellyfin, Audiobookshelf, Subsonic, OpenSubsonic, Navidrome, Kodi, SMB, WebDAV and cloud drives, with no commercial streaming service — [Symfonium](https://symfonium.app/)
- [dev] 7 May 2026: a Symfonium user reports "I cannot see how to add TIDAL as a music source" — [Symfonium support forum](https://support.symfonium.app/t/integrate-tidal-with-symfonium/13781)
- [doc] Plexamp: TIDAL until 28 October 2024, nothing since — [Plex forum announcement](https://forums.plex.tv/t/tidal-integration-with-plex-ending-october-28-2024/885728)

### Inferences
- The merged experience users praise has three parts: streaming albums sit beside owned ones on the artist page, a streaming album can be "added" so it behaves like a library album, and playlists and radio mix both. The prototype's shelf and search group cover the first; the second and third are what the Plex features (hearts, playlists, mixes) could not do for a non-library track.
- The services chosen are always TIDAL and Qobuz, never Spotify or Apple Music, because those two are the ones that license in-app playback to partners. That is also why they are the only names worth an approach.
- Lyrion's plugins are a mix of partner-keyed and reverse-engineered integrations, tolerated on a self-hosted server; that tolerance does not transfer to an App Store app.

### Gaps
- Sonos was not researched beyond a forum remark; how its content partners integrate, and whether universal search merges a local library with services, is not covered here.
- No statement from Symfonium's developer explaining the absence of streaming services was found.
- The commercial terms Roon, Audirvana and Volumio have with TIDAL and Qobuz are not public.
- Roon's own mechanism is disputed in its forum (a daily catalogue dump versus live API calls); neither claim is official.

## Acquisition instead of streaming

### Takeaway
Buying or requesting the missing album is the only route that satisfies every constraint at once: the audio ends up as an ordinary library file, so the cache, pins, hearts, mixes, CarPlay and Siri all work unchanged. An iOS client can lawfully offer store links and a wanted list; the automation that fetches files belongs on the owner's server, not in the app.

### Cited Findings
- [secondary] The iTunes Store still sells music in 2026; on iPhone and iPad the iTunes Store app is the way to buy, and on the Mac it is inside the Music app (search snippet) — [Engadget](https://engadget.com/2246423/apple-itunes-still-exists-how-different-from-past)
- [doc] Apple still documents buying music from the iTunes Store on iPhone and iPad — [Apple Support](https://support.apple.com/en-afri/109338)
- [doc] Qobuz's download store: purchased files are DRM-free, in WAV, AIFF, ALAC and FLAC up to 24-bit/192 kHz, plus lossy formats (search snippet) — [Qobuz help](https://help.qobuz.com/en/articles/10167-what-are-the-different-audio-formats-available-for-download)
- [secondary] Bandcamp sells DRM-free downloads in FLAC, ALAC, WAV, AIFF, AAC, Ogg Vorbis and MP3 (search snippet of a buying guide) — [iTechGuides](https://www.itechguides.com/the-best-sites-to-buy-flac-music-in-2026/)
- [secondary] 7digital's catalogue and media-delivery APIs were reported operational by status trackers through mid-2026; it is a business-to-business platform — [status tracker](https://isdown.app/status/7digital/api)
- [doc] Lidarr's Wanted view has two tabs, Missing and Cutoff Unmet (search snippet) — [Servarr wiki](https://wiki.servarr.com/lidarr/wanted)
- [doc] Lidarr publishes v1.0 API documentation — [Lidarr API docs](https://lidarr.audio/docs/api/)
- [dev] "Overseerr and Ombi do not support music requests"; music requests go through Lidarr's own wanted list (search snippet) — [spotify-to-plex docs](https://jjdenhertog.github.io/spotify-to-plex/integrations/lidarr)
- [dev] MusicSeerr is an alpha fork of Overseerr "specifically tailored for Lidarr and MusicBrainz", targeting Navidrome, Jellyfin, Plex and Emby (search snippet) — [MusicSeerr](https://github.com/clarkemedia/musicseerr)
- [doc] App Store Review Guideline 3.1.1(a): developers may apply for entitlements to link to other purchase methods, and "These entitlements are not required for developers to include buttons, external links, or other calls to action in their United States storefront apps." — [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- [doc] Guideline 3.1.3(a): reader apps "may allow a user to access previously purchased content or content subscriptions (specifically: magazines, newspapers, books, audio, music, and video)" — [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)

### Inferences
- What the client can offer without touching anything doubtful:
  - On a gap item, links out: "Buy on iTunes Store", "Find on Bandcamp", "Buy on Qobuz". A link to Apple's own store raises no external-purchase question; links to other stores fall under guideline 3.1.1(a), which is permissive in the US storefront and entitlement-based elsewhere.
  - A wishlist kept by the app (per account and library, like its other saved state), listing albums the user wants.
  - An optional export or push of that wishlist to a server the user runs. Posting an album to the user's own Lidarr instance is an API call to the user's own software; what Lidarr then does is the owner's configuration and responsibility.
- The app should not ship or configure download sources. Several Lidarr companions found in the search fetch from peer-to-peer networks; the client naming or wiring those up would cross the line the brief draws.
- Acquisition pairs well with previews: hear 30 seconds, then buy or add to the wanted list. It also matches the product rule most literally, since the gap is closed by making the library bigger.
- Once the album is in the library, the app's existing matching (folded names) would hide the gap entry on its own.

### Gaps
- Whether the Apple Music API or MusicKit exposes an iTunes Store purchase link for an album, and the current state of Apple's affiliate programme for music, were not verified.
- The exact Lidarr endpoints and authentication for adding an artist or album were not read (the docs page fetched showed only the title and a link).
- Bandcamp's own format and DRM statement was not fetched.
- Regional rules for external purchase links outside the US storefront were not researched in detail.
- No example of an App Store music client that sends requests to Lidarr was looked for.

## Apple Music 30-second preview URLs

### Takeaway
The preview URLs are plain audio AVPlayer can play, but Apple's agreement does not clearly license them for a "preview in the queue" feature: MusicKit playback must offer full songs and be rendered by MusicKit, and Apple's promotional-preview terms forbid caching and "independent entertainment value". Developers have asked Apple twice in public (June 2025, July 2026) and received no answer.

### Cited Findings
- [doc] Apple Developer Program License Agreement (page footer marked LYL262, October 29, 2026), section 3.3.6 D: "You agree not to call the MusicKit APIs or use MusicKit JS ... for purposes unrelated to facilitating access to Your end users' Apple Music subscriptions." — [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)
- [doc] Same section: "If You choose to offer music playback through the MusicKit APIs or MusicKit JS, full songs must be enabled for playback, and users must initiate playback and be able to navigate playback using standard media controls" — [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)
- [doc] Same section: "You may not, and You may not permit Your end users to, download, upload, or modify any MusicKit Content and MusicKit Content cannot be synchronized with any other content, unless otherwise permitted by Apple in the Documentation" — [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)
- [doc] Same section: "You may play MusicKit Content only as rendered by the MusicKit APIs or MusicKit JS and only as permitted in the Documentation" — [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)
- [doc] Same section: "You agree not to require payment for or indirectly monetize access to the Apple Music service (e.g. in-app purchase, advertising, requesting user info)" — [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)
- [doc] Section 3.3.6 F, for previews delivered by the Apple Music Feed API: content must be on screens that promote it, "proximate to a badge for Apple Music that acts as a link directly to pages within Apple Music or iTunes", attributed as "provided courtesy of Apple Music", "streamed only, and not downloaded, saved, cached, or synchronized with video", and "not used for independent entertainment value apart from its promotional purpose" — [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)
- [doc] The iTunes Search API's terms set the same six conditions for its previews: promotional placement only, near a store badge that links to purchase, credited "provided courtesy of iTunes", streamed and not cached, no entertainment value beyond promotion, and not used to promote other goods. The API is limited to "approximately 20 calls per minute" — [iTunes Search API terms](https://performance-partners.apple.com/search-api)
- [doc] App Store Review Guideline 4.5.2: "Users must initiate the playback of an Apple Music stream and be able to navigate using standard media controls"; "Do not download, upload, or enable sharing of music files sourced from the MusicKit APIs"; "Using the MusicKit APIs is not a replacement for securing the licenses you might need for a deeper or more complex music integration." — [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- [dev] June 2025: a developer whose App Store app plays preview URLs asks about the legal risk: "while the apple team let my app (that currently plays preview urls) on the app store I know that doesn't necessarily legally cover me." Zero replies — [Apple Developer Forums](https://developer.apple.com/forums/thread/789162)
- [dev] July 2026: a developer asks whether preview-only playback through a plain audio element complies, noting the terms describe the API's purpose as facilitating access to users' Apple Music subscriptions. Zero replies, 950 views — [Apple Developer Forums](https://developer.apple.com/forums/thread/836910)
- [dev] Another thread asks about iTunes Search API previews in an ear-training app and quotes the promotional-only terms (search snippet; the page returned 403 when fetched) — [Apple Developer Forums](https://developer.apple.com/forums/thread/857472)
- [doc] Other services also expose previews: TIDAL plays "30-second tracks previews" through its SDK with client credentials alone ([Player README](https://github.com/tidal-music/tidal-sdk-ios/blob/main/Sources/Player/README.md)); Deezer allows "30s. extracts mp3s" ([Deezer guidelines](https://developers.deezer.com/guidelines)); SoundCloud keeps `preview_mp3_128_url` ([SoundCloud developer blog](https://developers.soundcloud.com/blog/api-streaming-urls))

### Inferences
- "Preview in the queue, Open in Music for the full song" is in tension with three clauses at once: full songs must be enabled when playback is offered through MusicKit, MusicKit content may be played only as rendered by MusicKit (an AVPlayer playing the preview URL is not that), and promotional previews may not have entertainment value of their own. A preview that auto-plays between library tracks in a queue looks like entertainment use; a preview the user taps on a gap item's page, beside an Apple Music badge, looks like the promotional use the terms describe.
- App Review has approved at least one app that plays preview URLs, so enforcement is not at review. The exposure is contractual, and Apple has declined to clarify it publicly.
- The defensible shape is narrow: a tap-to-audition control on the gap album's page (not in the queue, not cached, with the Apple Music badge and attribution), next to "Open in Music" and the acquisition links. Because the app already holds a subscriber's MusicKit authorization, offering the full song through MusicKit beside it also answers the "full songs must be enabled" clause.
- A 30-second clip would also sit badly in this app's queue mechanics (history, On Rotation scoring, timeline reports), so keeping previews out of the queue is the simpler design as well as the safer one.

### Gaps
- Apple has given no public reading of whether catalogue preview URLs obtained through MusicKit count as "MusicKit Content" that must be rendered by MusicKit, or fall under the promotional-preview conditions. Only Apple can settle this.
- I did not verify in Apple's documentation how MusicKit for Swift exposes preview URLs, or whether the documentation itself grants any permission for playing them.
- No survey of shipping apps that use the "preview, then open in Music" pattern was done; the single approved app above is the only example found.
- The Apple Music Identity Guidelines (badge and attribution rules) were not read.
