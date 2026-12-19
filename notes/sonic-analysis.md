# Sonic analysis: what the server knows, and what the phone works out

Status: v1 built 2026-12-18. The phone reads tempo, key, loudness and how each track
starts and ends off the files it already holds; the track menu shows tempo and key and
the playlist editor a flow badge. Instruments, mood, a similarity embedding and fetching
audio just to analyse it are not built. Measured against the real server (PMS 1.43.6)
and 161 tracks from it; the audio and the reference numbers stay under `build/sonic/`
and are not checked in.

## The goal

Use Plex's sonic data where a server has it, and work out our own on the phone where it
doesn't: readable things per track (BPM, key, how a song starts and ends, later
instruments and mood) for filters, a smarter radio and key-aware transitions. It has to
work with no Plex Pass.

## What the server offers (measured)

The server has Plex Pass (`myPlexSubscription: true`, the root's `musicAnalysis: 2`) and
**sonic analysis is still off on every library**: it is a per-library setting,
`/library/sections/{key}/prefs` → `musicAnalysis=false` on Music, Audio Books and Demo
Music. With it off:

| Ask | Answer |
|---|---|
| a track's `musicAnalysisVersion` | absent from every track record |
| `GET /library/metadata/{rk}/nearest?limit=50&maxDistance=0.25` | 200, `{"MediaContainer":{"size":0,…}}` |
| `GET /library/sections/{key}/stations` | 404 |
| `all?type=10&track.musicAnalysisVersion=1` | the filter is ignored: every track comes back |
| a track's `guid` | on every track list (album children, playlist items, favorites, search, an artist's tracks): `plex://track/…` for 1,097 of 1,262, `local://…` for the other 165 |

So nothing here has shown what an analysed track or a `/nearest` answer looks like.
`PlexTrack.musicAnalysisVersion` is a `LooseInt` (a number or a numeric string, anything
else nil) and `hasSonicAnalysis` is any version above 0, looser than the plan's `== 1`
so a later analysis version doesn't hide the feature. The `nearest` test answers with an
album's track list by assumption. **Play Similar in the track menu is the one thing in
this build that has never run against real data**: it is hidden unless the server marks
the track analysed, which this one never does. Turning analysis on for Demo Music (76
tracks) would settle it: capture a track record and a `/nearest` answer as fixtures.

Raw vectors aren't exposed either way, so "similar" on a server without analysis has to
be ours (see What's next).

One more thing the fetching turned up: **two part downloads at once from one client get
cut short** (`IncompleteRead`, sometimes a 503) over the remote address, often enough
that four parallel workers left most albums partial. One at a time completes. The cause
isn't isolated; the scripts fetch sequentially with retries, as `TrackCache` already does.

## SonicKit

A second library in the package, Accelerate and AVFAudio only, so `swift test` covers it
in a second and a half and the `sonic` command line runs it over files:

```
swift run -c release sonic <file>…        # one JSON line a track
swift run -c release sonic tags <file>…   # SoundAnalysis labels
```

`SonicAnalyzer.analyze(url)` decodes the whole file to 16 kHz mono (`AVAudioConverter`;
loudness is measured on the way, at the file's own rate) and returns a `TrackFeatures`.
**0.9s a track on one Mac core in Release; 6–13s in a Debug build in the simulator.** A
track over 20 minutes is refused.

| Feature | How | Against essentia, 161 tracks |
|---|---|---|
| Tempo | 40-band mel spectral flux at 100 fps, autocorrelation, a comb over 1–4 periods, a log-normal prior at 115 BPM, 50–210 | 140 within 4%, 14 more at double, half or triple time, 7 unrelated (all low confidence) |
| Key | peak-picked chroma (FFT 8192, 60–3500 Hz, tuning estimated first), Krumhansl–Kessler profiles with a third-harmonic term | the same key on 137 (krumhansl), 134 (shaath), 130 (bgate, edma); essentia's own profiles agree with each other on 145–148. Where three of them agree, ours matches 122 of 139 |
| Loudness | BS.1770-4, K-weighting designed for the file's rate, both gates | mean difference +0.04 LU, 153 of 155 within 0.5 |
| Brightness, activity | spectral centroid; onsets a second | no reference |
| Start, end | a 50 ms level envelope against the track's body level | by ear on known tracks, below |

Two corrections that mattered:

- **Key leaned to the dominant** (109 of 130 right where essentia agrees with itself):
  a note's third harmonic lands a fifth up, so every tonic feeds its dominant. Each
  profile now expects it, `profile[i] + 0.25 · profile[i + 5]`, which took that to 121
  of 130 and fixed every spot check (Airbag A major, Exit Music B minor, No Surprises F
  major, Last Nite C major, Come Together D minor, Here Comes the Sun A major).
- **A fade was first told by the level alone**, which called every long ring-out a fade
  (No Surprises, The Tourist). A fade still has the band playing under it, so it is now
  a ramp of 3s or more **with strong onsets in the tail**, 1.5 a second or more. Come
  Together, Let Down and I'm Looking Through You fade; Lucky and Here Comes the Sun ring
  out; Paranoid Android, Karma Police and Last Nite stop cold.

Tempo's misses are the usual octave ones (a 174 BPM track read as 87) and there is no
beat tracker, only a tempo: no downbeats, nothing to line two tracks up by. essentia
returns impossible positive LUFS for six 24-bit FLACs, which `compare.py` leaves out. A
mono file reads 3 LU hotter than essentia's by the dual-mono convention.

`TrackEnd.chroma` is the chord still sounding: the last 2s of a cold stop, the ring-out
from where the level leaves full, nothing for a fade. `TrackStart.chroma` is the first 3s.

## Transitions

`TrackTransition.score` is the ending chroma against the next track's key: the tonic 1,
the fifth 0.8, the third 0.6, the rest of the scale 0.25, anything outside it -1, so -1
to 1. A fade, or an end with no chord, falls back to the tonic chord of its own key.
Between two major tonic chords, by how far up the next key is:

| Same | 4th | 5th | ♭6 | ♭3 | ♭7 | 2nd | ♭2 | 3rd | 6th | 7th | Tritone |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 0.85 | 0.53 | 0.44 | 0.11 | 0.03 | -0.06 | -0.38 | -0.38 | -0.50 | -0.55 | -0.69 | -1.00 |

### Does it know a sequenced album from a shuffled one? No.

Step 3 of the plan was to test this against Laura's hand-built playlists. **Those aren't
visible to the dev token**: the only regular playlists in Music are two Laura Stevenson
ones (7 and 6 tracks, one artist) and "Test playlist". So the stand-in was album order:
if artists sequence for key, the pairs they put back to back should outscore the album's
other pairs. `scripts/sonic/transitions.py` over 24 whole albums (296 tracks, 272
back-to-back pairs; stopped there to spare the server's uplink, and resumable):

| Measure | Back to back | Same album, not adjacent | Across albums | Adjacent wins |
|---|---|---|---|---|
| ending → key (the app's) | mean -0.07 | -0.07 | -0.10 | 50% |
| key → key | -0.04 | -0.04 | -0.08 | 50% |
| ending → next start, cosine | 0.52 | 0.51 | 0.50 | 51% |
| tempo gap, octaves folded | 0.24 | 0.23 | 0.24 | 49% |
| loudness gap, LU | 1.8 | 1.8 | 3.6 | 50% |
| brightness gap, octaves | 0.43 | 0.42 | 0.57 | 49% |

A coin flip on every row. An album keeps its tracks close in loudness and brightness
compared with the rest of the library (that is mastering), and does nothing measurable
to keep neighbours closer than non-neighbours, in key or anything else here. The mean
key score is near what random keys give (-0.13); tracks on one album share keys a
little more than that. Either artists don't sequence for key, or
with a second of silence between tracks it doesn't matter, or the measure misses what
they do; album order can't tell those apart. **So the score is a description of key
distance, not a validated judgment of what sounds good**, and it wants real hand-built
playlists or a listening test before it orders anything on its own.

### The badge

`TrackTransition.flow`: smooth from 0.3, a clash under -0.5, neutral between. That is
the same key, a fourth or fifth and the relative key as green; a tritone, a semitone
down or a drop of a major third as red. On the back-to-back pairs it is 25% green, 56%
amber, 19% red. The first cut (clash under 0) made 54% of real album transitions red,
three of the first four on Is This It.

## In the app

`SonicLibrary` (`model.sonic`) owns the features, in memory by key and in
`Application Support/ctunes/Sonic.sqlite` (`FeatureStore`: one JSON record a track,
about 1 KB, with a version so a change to the analysis re-reads the track).

- **The key is the Plex GUID**, so two servers with the same recording share it, and
  the server and rating key for a `local://` track. **And an alias from the server and
  rating key to that**: a track list saved by a build that read no GUID carries none,
  so the same track had two keys before and after its list refreshed and was analysed
  twice. Lookups try the GUID, the server key, then the alias.
- **The alias row carries the track's album** (`server/albumKey`, the `grouping`
  column, added to the first build's file by an `ALTER TABLE`), so the records can be
  counted against one library: a GUID says nothing of where a track lives. A record
  the first build wrote has none until its track is seen again (`note`), and until
  then it counts as outside the library.
- **Nothing is fetched for it.** The queue's window (the playing track and the next
  three, which the cache keeps on disk) is offered whenever the queue moves or a file
  lands, and analysed one at a time at utility priority. The downloads are queued
  whatever the power, so the page can say how many are waiting, and worked through
  only on power, out of Low Power Mode, with the phone cool; one of them that starts
  playing jumps the wait.
- A track with no file has no features. Every reader takes nil.

What shows:

- **The track menu** ends with "118 BPM · E minor", a disabled item, once the track has
  been read. A tempo with confidence under 0.1 is left out: 12 of the 161 fell under it
  and half of those were wrong, four of the seven unrelated ones among them.
- **The playlist editor**: in edit mode the ···'s slot is a `FlowBadge`, how that row
  hands over to the one under it, and entering edit mode asks for every row with a file
  at once. Rows with no file have no badge, so a playlist never played or downloaded
  shows none. That is the main limit of v1.
- **Settings → Sound Analysis** (`SoundAnalysisView.swift`), the row under Storage.
  It answers three things in order:
  - *How far along is it.* The Storage page's card with the library for a whole:
    "319 of 1,262", the bar (full amber read, soft amber waiting), and one line under
    it only while there is work: "Analyzing · 8 waiting", or "412 downloads waiting
    for power". A legend of one entry only said the count twice.
  - *What did it find.* One takeaway over one small picture each. Tempo: "102–138
    BPM, where half of the tracks sit" (the quartiles) over a histogram in 10 BPM
    bins, the middle half full amber and the tails soft. Key: the commonest key and
    the next two over the circle of fifths, majors outside and relative minors
    inside, each wedge lit in proportion to its tracks. Linear, not a square root:
    the root evened ten keys into one tint and the commonest no longer stood out.
    Starts and endings: two thin bars, the harder the edge the fuller the amber.
  - *What is it for.* The flow badges' legend, which the editor has no room for, and
    where the tempo and key of one track are.
  - Reset Sound Analysis at the foot forgets every record.

  One amber throughout (the first pass had ink for a cold start and the bright amber
  on the circle, three voices on one page); the badges alone bring green and red. The
  circle is a `Canvas` at a fixed 236pt, since a row whose height follows its width
  recurses in a `List` on the Mac. Counted per library through the album on each
  record's alias row; tracks read from another library are a line in the footer.
- **Play Similar** in the track menu, only for a track the server has analysed: the
  track, then `/nearest`, under every veto.

Not gated by the purchase yet; that is a decision to make.

Verified in the simulator: an album played (`CTUNES_DEV_AUTOPLAY`) had each track read
as the prefetch landed it, matching the command line (Subterranean Homesick Alien 101
BPM, G major, rings out); a pinned playlist opened in edit mode
(`CTUNES_DEV_PLAYLIST_EDIT=1`, `CTUNES_DEV_PIN=playlist`) drew its badges; a relaunch
opened the saved records and read only what was new. The menu line is unseen: nothing
opens a context menu from the terminal. The Sound Analysis page was checked light and
dark with the 296 tracks the Mac had read seeded into the simulator's store
(`CTUNES_DEV_SETTINGS=sound`, `CTUNES_DEV_SCROLL=key`), and its "Analyzing" line by
forgetting one album and playing it; "waiting for power" is unseen, the simulator
having no battery.

## Shuffles and Mix Albums

The analysis as a signal in every shuffle: not an order of its own, a repair of the
one the spread shuffle makes. A "smoothest path" order was ruled out first: it clumps
the queue by key, undoes the spread by artist, and rests on a score that sequenced
albums don't bear out (above).

**A seam is rough** (`Seam.isRough`) when the key clashes, the flow badge's red, or the
loudness jumps more than 6 LU. Tempo is left out: folded to an octave every pair is
within a factor of 1.4 and the octave errors are still there.

**The repair** (`Array.seamsRepaired` in `Seams.swift`) is one pass, front to back. At
a rough seam the incoming track is swapped with one of the next four when the swap
leaves fewer rough seams among the four it touches, mends this one, and puts no more
of one artist's tracks side by side than there were. Every swap removes at least one
rough seam, so the count only falls. Nothing ends more than six places from where the
shuffle put it, and the first track is never moved (it is the one playing, or the one
a shuffle was started from). A track not analysed is never rough and never moved for
it: with nothing analysed the result is the plain shuffle.

**Mix Albums** has only the seams between albums, a closer into an opener. It takes
the best of 200 spread orders of the albums and repairs that.

`scripts/sonic/shuffle-seams.py`, over the 296 tracks, 200 shuffles each:

| | rough seams |
|---|---|
| spread shuffle | 35.1% (21% clash, 18.5% loudness) |
| repaired, reach 2 | 16.0% |
| **repaired, reach 4, drift 6** | **10.5%** |
| reach 4, no drift cap | 10.2%, and one track moved 20 places |
| reach 6, drift 6 | 8.7% |
| Mix Albums, one order | 44.7% |
| Mix Albums, best of 200 | 21.3% |
| **Mix Albums, best of 200, repaired** | **13.0%** (one order repaired: 16.0%) |

- **The cap is nearly free** (10.5% against 10.2%) and without it swaps cascade.
- **Picking the best of many track shuffles isn't worth it**: 35% to 30% over 32
  shuffles, and nothing once repaired. For albums the repair does most of it too.
- **It only sees a seam when both tracks are analysed.** Half analysed, 9% of seams
  are known to be rough and the repair leaves 1%; a quarter, 2%. On a phone that has
  read a quarter of the library a shuffle is nearly the plain one. The work below
  assumes a library that is analysed; getting there is its own piece.
- **Reordering can't take the loudness jumps out**, only place them: the quiet and
  the loud tracks all still play next to something. Levelling would.

In the app (`SonicShuffle.swift`): `AppModel.shuffled(_:leading:)`, `albumShuffled`
and `ordered(_:as:)` are the one way to a shuffle, for the pages, the menus, the mix
cards, CarPlay, Siri and the widgets; the Now Playing toggle goes through
`AudioPlayer.shuffleRefinement`, which answers with indices since a queue can hold a
track twice (`PlayQueue.shuffle(groupedBy:refining:)`). Tracks are filtered before
they are ordered. Settings' Tester section has **Smooth Shuffles** (on by default)
to hear the two side by side, and each shuffle logs its counts under `Sonic`.

Seen in the simulator, with 319 tracks seeded: Shuffle Favorites (156 tracks, 36
analysed) 3 rough to 0; a mix of the 18 analysed artists (589 tracks, 319 analysed)
59 to 8; the same as Mix Albums (47 albums) 4 to 7 rough, 0 after. **Nobody has
listened to it yet**: the numbers say fewer seams the score calls rough, not that it
sounds better, and the switch is there to find out.

## SoundAnalysis for instruments (step 4)

`SNClassifySoundRequest(.version1)` over the same 161 tracks, `sonic tags`: 1.0s a track.

- Instrument families are right where the instrument leads: fiddle on 11 of 12 fiddle
  tracks, glockenspiel on No Surprises, speech on Fitter Happier, rapping, acoustic
  against electric guitar, a cappella singing.
- It misses what sits inside a mix: an electric viola reads as guitar, the horns on one
  Ripe track don't register.
- **Vocals are under-reported in dense rock**: of 149 tracks with singing, the voice
  labels average 0.35 or more on 73, 0.20–0.35 on 59, 0.10–0.20 on 15 and under 0.10 on
  2 (The Strokes, Motion City Soundtrack, Television at the bottom). But 11 of 12
  instrumentals score exactly 0.00, so a threshold near 0.05 splits vocal from
  instrumental on this sample. Not tried on dense instrumentals, which is where it
  would break.

Good enough for a coarse "has fiddle" or "instrumental" filter, not for a full
instrument list. Not in the app yet.

## What's next

1. **Laura's playlists**, wherever they live, to test the transition score against
   something sequenced by ear. Until then nothing reorders a playlist by it.
2. **Turn sonic analysis on for one library** and capture a real analysed track and a
   `/nearest` answer; check Play Similar against it.
3. **Analyse without a whole file**: the plan's clips (2–3 from the middle plus the
   first and last 10s) over range requests or the transcoder, so a playlist that was
   never played gets its badges. Needs a container that decodes from the middle.
4. **`BGProcessingTask`** for the backfill, rather than only while the app is alive.
5. Instruments and vocal/instrumental from SoundAnalysis; mood and an embedding
   (Essentia's models, OpenL3 or CLAP converted to Core ML), then brute-force cosine in
   Accelerate as `/nearest`'s stand-in.
6. A beat tracker, and tempo's octave errors.
7. Filters and radio weighting over the features; ordering a playlist for flow once
   (1) says the score means something.
8. **Loudness levelling**: the jumps are half of a shuffle's rough seams and no order
   removes them. The server has `loudness`, `gain` and `albumGain` for every track on
   the audio stream of `/library/metadata/{rk}` (not in any list), whatever the device
   has read: -8.86 LUFS and a -10.76 gain for Airbag.
9. Listen with Smooth Shuffles on and off; if the ear can't tell, log skips against
   the seam they followed.

## Scripts

All under `scripts/sonic/`, writing to `build/sonic/` (ignored):

- `fetch-tracks.py` — a seeded sample of 160 tracks: the playlists' tracks, six whole
  albums, two an album from the rest.
- `reference.py` — essentia's tempo, key (five profiles) and loudness; needs a venv
  with essentia (`build/sonic/venv`, Python 3.12).
- `compare.py` — runs `sonic` over the sample and prints the agreement above.
- `library-features.py --albums N` — a whole album at a time: download, analyse, delete.
- `transitions.py [--playlists]` — the album-order test and the badge's shares.
- `shuffle-seams.py` — rough seams in a shuffle and in Mix Albums, before and after
  the repair.
