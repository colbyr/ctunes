# Gapless playback

Asked in December 2026: can the app say it plays gapless? Before this
work, no. After it, between two tracks whose files are on the device,
yes by the player's clock; not yet confirmed by ear on a phone.

## What was wrong

`AudioPlayer` held one `AVPlayer`, and built the next track's item only
after the last one's end was announced: hop to the main actor, pause,
`replaceCurrentItem`, play. Measured on a Mac with a tone cut in two
(`AVQueuePlayer`, the gap read off the player's clock: when the second
item's zero falls against when the first one's last sample did):

| Files | Built after the end | Queued behind the track |
|---|---|---|
| FLAC | ~94ms | 0.0ms |
| AAC (M4A) | 124–135ms | 0.0ms |
| WAV | 125–136ms | 0.0ms |
| MP3 (LAME header) | ~124ms | 0.0ms, encoder padding trimmed |

That is the floor, with the next item already built; the app also built
it then, and a stream has its first request on top.

Two more things cut into a seam:

- **The clock fallback ended tracks early.** `finishIfRunPastEnd` took
  `currentTime >= duration - 0.25` as the end. The clock ticks once a
  second, so about one track in four had up to its last quarter second
  cut off. It now waits for the duration itself.
- **A FLAC that has been seeked never ends.** This is the bug CLAUDE.md
  recorded as "not reliable after a seek near the end". It is any seek,
  anywhere, in a FLAC: the clock runs past the audio (7s past and
  counting on a 66s track) and no end is announced, queued item or not.
  M4A and MP3 end on time after a seek. AVFoundation also reports a
  FLAC's duration rounded up to a whole packet, up to ~100ms long.
  Telling the item its exact end fixes both:
  `forwardPlaybackEndTime = totalSamples / sampleRate` from the file's
  STREAMINFO block (`FLACStreamInfo` in PlexKit). Seeked or not, the
  item then ends on that sample, announces it, and the queued item
  starts 0.0ms after (Mean Mr Mustard into Polythene Pam, the real
  files).

## The handover

The player is an `AVQueuePlayer` holding the current item and, near its
end, at most the one after. On the clock's tick, inside the last 20s
(`armLead`) of a track whose successor `availability` answers `.local`
for, `armNextIfDue` queues that file behind the current item and sets
`actionAtItemEnd = .advance`. The player runs into it by itself. The end
notification for the old item then finds the player on the queued one
and `handOver` moves the cursor, the now-playing info, the timeline
report and the prefetch window to match, without touching the player.

- **The queued item is only ever the entry a natural end moves to.**
  `queue`'s `didSet` and `setRepeat` call `disarmIfStale`; every
  `loadItem` and `emptyPlayer` disarms first. `replaceCurrentItem`
  leaves a queued item queued (measured), so it has to come out by
  hand.
- **`playingItem` is the item this class made current.** Ends,
  failures and ticks are checked against it, not `player.currentItem`,
  which is on the queued item a moment before the handover is recorded.
- **The end is announced before the player moves on**: not yet when
  the notification posts, done one hop later. `itemPlayedToEnd` waits
  up to half a second for it before loading by hand.
- A queued file that fails to load is taken back out, and the end of
  the track goes through `loadCurrentItem` as before (evict, stream).
- A tick from the queued item with no end announced is also taken as
  the handover.
- **Nothing is queued behind an item that has stopped.** A file
  inserted after the current item has already reached its end (a seek
  into the last moments of an MP3, whose audio ends ~30ms short of its
  duration, or a download landing right then) is moved to by the player
  and left paused at 0:00, with nothing to say so (measured on the bare
  player; reported from a phone on a 320k MP3 album as a blip, then
  silence under controls that said playing). So the file is queued only
  while the player is running and more than a second from the end, and
  a handover that finds the player paused starts it. Inside the last
  second the track ends by hand, as before.
- **The handover is watched from both sides.** That fix took the stop
  from most scrubs to about one in ten on the phone, by a path never
  reproduced off it. So a handover still owed 1.5s after the track
  should have ended is made by hand (`watchArmedEnd`), and an item
  handed over to that isn't running 0.8s later is loaded again the long
  way (`watchHandedOverStart`): a hiccup where there was a stop. Each
  logs what the player said of itself, as an error, which the phone
  keeps: `log collect --device` after one shows which it was.
- **A seek starts the handover over.** One in ten was still a stop,
  after a scrub towards the end, and the phone's log of one was never
  had. So `seek` takes the queued file back out, and the tick puts it
  in again once the item is playing where it was put; a seek that lands
  in the last five seconds (`seekRunway`) leaves the track to end by
  hand, as every track did before any of this, and one into the last
  half second (`endZone`) is the end, taken there and then. A seek is
  made on `playingItem`, not on the player: in the moment before a
  handover is recorded the player's item is the queued one, so a seek
  sent to the player then is a seek of the next track, past its end
  when that one is shorter. Found with the player already on the queued
  file, a seek records the handover and is dropped. Its completion
  reports a position only while its item is still the one playing: one
  that landed late wrote the old track's time over the new one's (seen
  in the simulator, 206.6s on a track just started), which is where
  every reload after a failure starts.
- **A queued file that failed stays out** (`unqueueable`). Queued again
  on the next tick it failed again, twenty-five times a second, and
  each round held the playing track back: its last second and a half
  took five.
- **And under all of it, the clock is watched** (`watchProgress`).
  Every check above waits on a sign from the player, and the stops that
  were left gave none. While `isPlaying` holds, the player's clock is
  looked at every two seconds; stood still for two looks on the item
  that should be playing (five for a file left `waiting`, which a slow
  route looks like too), or with the player on no item or another one,
  or run on a second past the end, the entry is put back: its end taken
  if that is where it stopped, else loaded again where it was. Twice
  with nothing moving in between and playback is marked paused, so the
  button at least says what is happening. It logs "playing, and the
  clock isn't where it should be" with the player's state, as an error.
  A buffering stream is `watchForStall`'s and a failed item its
  retries'.

## What is still not gapless

- **The next track isn't on disk when this one ends.** The prefetch
  window keeps the next three on disk, so this is the first seconds of
  a session on a slow link, downloads held off cellular, a full or
  failing cache. Those go through `loadCurrentItem` with a pause.
- **A capped streaming quality on the track's first listen**: the
  current track is the HLS transcode. It hands over to a prefetched MP3
  without a pause, but the server encoded each track on its own, so a
  segue across them is as good as its MP3 padding; not measured.
- **Tracks of different sample rates** (measured ~80ms between a 44.1
  and a 48kHz FLAC): the output is reconfigured.
- **Repeat one**, and repeat all on a queue of one: a seek to zero.
- **A track scrubbed into its last five seconds** ends by hand, the
  90 to 135ms above.
- **A streamed FLAC that was seeked** still ends by the clock fallback,
  up to a second late.
- AirPlay and Bluetooth are the route's business.

## Testing

`CTUNES_DEV_AUTOPLAY=handover` starts the first track 25s from its end.
The log (category `AudioPlayer`) should read "queued the next file" and
then "handed over to the queued file with no gap", with no `paused` or
`waiting` between. By ear: Abbey Road's side two, any live album.
