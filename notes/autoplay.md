# Autoplay: keep playing on-theme music when the queue runs out

Status: built 2026-12-19 on `colbyr/sonic-analysis`, and run in the simulator against
the real server: an album into an album, a single into ten tracks, and four tracks from
disk with the server unreachable. Not yet heard on a phone or in the car. The Plex findings
below were measured against the real server (PMS 1.43.3) on 2026-09-10; the probe
responses are not checked in. This replaces the September plan, which predates the
unified library, SonicKit and the Apple Music spike (whose `Autoplay` driver and Up Next
divider this borrows; its picker ranked by Apple Music's similar artists and is not used).

## What it does

When a queue is about to run out, the app appends music that fits what was queued, and
goes on doing so. Up Next shows where the listener's picks end and Autoplay's begin.

Decided with Colby:

- **Tags pick, SonicKit orders.** Which artists are close comes from Plex's `Similar`,
  `Style` and `Mood` tags. SonicKit's seam check chooses the handover out of the queue
  and orders a batch. A server with sonic analysis on could put `/nearest` ahead of the
  tags later; nothing here needs it.
- **It follows the queue.** A queue that ends on an album played in order is continued
  with whole albums, one at a time; anything else with single tracks, ten at a time.
  The rule is read off the queue (below), so Siri, CarPlay and the widgets need nothing.
- **It leans to the neglected.** Among close artists it prefers the tracks and albums
  played least: Autoplay is how a big library gets heard. A heart counts for a little.
- **It works offline**, from what is on disk.
- **On by default, part of the full app** (`Access.Feature.autoplay`). A free copy's
  queue ends as it always did.

Not in this: a radio entry point on the main screen, an embedding, any change to what
shuffle and repeat mean.

## What Plex actually offers (measured)

The library is small enough to read whole: 54 artists, 108 albums, 1,200 tracks.

| Endpoint | Result | Use |
|---|---|---|
| `GET /library/metadata/{track}/nearest` | 200, `size: 0` | Sonic analysis is off (`/library/sections/3/prefs` → `musicAnalysis=false`). Plexamp's "sonically similar" is unavailable until it is enabled and run. |
| `GET /library/sections/3/stations` | 404 | Same reason. Plexamp's radios are gone with it. |
| `POST /playQueues?type=music&uri=…&continuous=1` | 200, one item | `continuous` does nothing for music. No server-side "keep going". |
| `GET /library/metadata/{artist}` | full record | `Genre`, `Style`, `Mood`, `Similar` (30 names from the metadata agent), `Country`. **The list endpoint `all?type=8` omits Style/Mood/Similar** and `includeFields` does not bring them back. |
| `GET /library/metadata/{album}` | full record | `Genre`, `Style`, `Mood` (Abbey Road carries 7 styles and 60 moods). `/albums` omits them too. |
| `GET /library/metadata/{k1},{k2},…` | one response | **Batching works.** All 54 artists in one 570 KB request, all 108 albums in one 377 KB request. |
| `GET /library/metadata/{artist}/related` | hubs | A `Similar Artists` hub (`artist.similar`) already narrowed to artists in the library: 2 for Antarctigo Vespucci. Album and track `related` are empty. |
| `all?type=10&artist.similar=A,B` | tracks | Tracks by library artists whose `Similar` list names A or B. Comma is OR; repeating the parameter is AND and returns nothing. |
| `all?type=10&artist.style=19`, `album.style=`, `album.mood=`, `mood=` | tracks | Tag filters work at track level through the parent. `sort=random` works. |
| Track records | | `ratingCount` (popularity, on 1,037 of 1,200 tracks), `skipCount`, `viewCount`, `lastViewedAt`, `userRating`. Tracks carry no `Mood` of their own despite `mood?type=10` listing 186. |

Coverage in this library: every artist has `Similar`, 51/54 have `Style` (105 distinct),
50/54 have `Mood`; 76/108 albums have `Style`, 73 have `Mood`. Genre is useless as a
signal: six values, 80% of the library is "Pop/Rock".

The `Similar` graph is sparse inside the library: 29 of 54 artists name at least one other
library artist, mean 0.9 edges per artist. Similar alone would run dry after two or three
artists, so style and mood overlap have to carry the rest.

Paging gotcha: `X-Plex-Container-Size` is ignored unless `X-Plex-Container-Start` is also
sent (a `sort=random` query "limited" to 5 returned all 1,200).

## Tags

`LibraryKey.artistTags` and `.albumTags`: the section's artists and albums as
`[ItemTags]` (rating key, genres, styles, moods, similar names), one saved file each
like every other key. The fetch lists the section's artists or albums and asks
`/library/metadata/{a,b,c}` in chunks of 100 keys. **These two keys go stale after a day,
not 60s**: a megabyte per top-up is not worth what changes in the tags.

`TagIndex` (PlexKit, pure) is built from the artists, the albums and both tag lists:
similar names resolved to library artists by folded title, and the style, mood and genre
sets. With no tags saved (first run offline) the index is empty, every artist scores the
same and Autoplay is a neglect-weighted shuffle of what can play.

## Picking (`AutoplayPicker`, PlexKit, pure, generator-injected)

**Albums or tracks** (`AutoplayPicker.unit`): albums when the listener's own entries end
with at least three tracks of one album in disc and track order and the queue isn't
shuffled; tracks otherwise. Autoplay's own entries are not looked at, so the answer
holds as it appends.

**Seeds**: the artists of the listener's own entries by how many tracks each has, the
last five counted twice, the heaviest five kept.

**Artists** are scored against the seeds, each seed's contribution scaled by its weight:
a `Similar` edge either way 1.0, style overlap (Jaccard) 0.6, mood overlap 0.2, a shared
genre 0.05. A seed artist is allowed at half score, so an evening of one artist doesn't
stay that artist. An artist Autoplay has already used in this queue is left out until
the others have had a turn. Artists are then drawn without replacement, weighted by
the score squared plus a small floor, so a library with thin tags still moves. Squared
because the plain score was too flat on the real library (113 albums): six in ten albums
after a Jeff Rosenstock record came from artists nothing like him, against one in four
squared, with PUP, The Beths and Antarctigo Vespucci taking most of the rest.

**Tracks** (two an artist, five artists a batch): any track not in the queue, not
vetoed, playable now, not played in the last day and not skipped more than played,
drawn with weight `1 / (1 + plays)`, half again for a heart. The batch is dealt round
by artist, then put through the shuffles' seam repair with the queue's last track
leading.

**Albums**: every album by a drawn artist that isn't in the queue, vetoed or played in
the last day, weighted by the artist's score squared, the album's style overlap with the
seeds' albums and `1 / sqrt(1 + plays per track)`. Up to three are drawn and the first whose
opener isn't a rough seam after the queue's last track is taken (the first drawn when
all are rough or nothing is analysed). The whole album is appended in order. **An album
of fewer than four tracks is never one**, by its `leafCount` and again by what is left
after the vetoes. **The album's list is checked against `leafCount`**: the saved copy of
an album never browsed is only its pinned tracks and favorites, so the first build
appended one or two hearted tracks as "the album" with the server right there; a short
list is fetched again and waited on.

`PlexTrack` gains `viewCount`, `skipCount` and `lastViewedAt` for this; a list saved
before reads as never played until it refreshes.

## Offline

With no connection the candidates are the pinned tracks that have a file
(`availability(of:)` is `.local`), grouped by artist and album; an album needs four of
its tracks on disk to count. The tags, artists and albums come from their saved copies.
Nothing found is the queue ending as before.

## The player

- `autoplayEntries: Set<Entry.ID>` marks what Autoplay appended; `queueSerial` counts
  `play` calls so a batch fetched for one queue never lands on the next.
- `appendAutoplay(_:serial:)` appends, and plays on if the queue ran out while the batch
  was being fetched (within 30s; later it appends quietly for the play button).
- `dropAutoplay()` takes back what hasn't played. It runs when Autoplay is switched off,
  when the full app locks, **before Add to Queue** (the listener's addition belongs
  before Autoplay's, and the refill is seeded by it) **and before the shuffle toggle**
  (a shuffle is of the listener's queue; Autoplay refills behind it as tracks).
- The saved queue keeps which entries were Autoplay's (`QueueSnapshot.autoplayed`), so
  the divider survives a relaunch.

## The driver (`Autoplay`, app target)

Owned by `AppRuntime`, following the player through `Observations`, never a view: a car
plays with no window. It fills when Autoplay is on, the full app is open, the queue
isn't restored-and-unplayed, repeat is off and at most two entries are left. Repeat All
wins (a looping queue never runs out); Repeat One is unaffected. A queue that gave
nothing isn't asked again for two minutes. It logs under category `Autoplay`.

## UI

- Up Next: an "Autoplay" divider before the first appended entry, and an infinity
  toggle in the header beside shuffle and repeat. Locked, the toggle raises the offer.
- Settings → Playback: the same switch.
- Lock screen and CarPlay need nothing: the queue keeps having a next track.

## Verification

1. `make test`: unit, seeds, ranking, the neglect weighting, vetoes and the tag decoding.
2. Simulator with `CTUNES_DEV_AUTOPLAY=last` and `CTUNES_DEV_NOWPLAYING=1`: an album
   rolls into another album, a shuffle into ten tracks; the divider shows; switching
   Autoplay off empties its section and the queue ends at the last track.
3. On the phone: an album played past its end with the phone locked, then the same in
   Airplane Mode with downloads.
