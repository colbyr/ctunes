# Drafts for Apple

Two drafts, both written from what the phone's own log shows. Anything in [brackets] is a blank to fill in.

## 1. Feedback Assistant

**Title:** CPNowPlayingTemplate stays on one player when an app plays through both AVPlayer and ApplicationMusicPlayer

**Area:** CarPlay

**Description**

My app plays one queue through 2 engines: AVPlayer for files from the person's own media server, and MusicKit's
ApplicationMusicPlayer for Apple Music songs. That gives the app 2 Now Playing players on the phone:

- its own: `com.colbyr.ctunes ❯ player`
- the one RemotePlayerService registers for it: `com.apple.MediaPlayer.RemotePlayerService/com.colbyr.ctunes ❯ com.colbyr.ctunes`

The Lock Screen, Control Center and the CarPlay Dashboard all follow whichever of the 2 is playing.
CPNowPlayingTemplate doesn't. It resolves to one of them when it first asks and stays there while the queue moves
back and forth between the engines.

What that looks like in the car:

- Template on my player, queue moves to an Apple Music song: the song's title and art show (I publish them), but
  the button shows play and the scrubber sits still for the whole song.
- Template on MusicKit's player, queue moves on to one of my tracks: the template keeps showing the Apple Music
  song, and pressing play starts that song again over the track that is already playing.

Which one you get depends on what was playing when the template first resolved.

**Steps to reproduce**

1. Build an app with the CarPlay audio entitlement that plays its own audio with AVPlayer and Apple Music with
   `ApplicationMusicPlayer.shared`, and publishes Now Playing info and remote commands for its own tracks.
2. Connect to CarPlay, play one of the app's own tracks and open Now Playing in the car.
3. Let the queue move to an Apple Music song. The app stops AVPlayer and calls `ApplicationMusicPlayer.shared.play()`.
4. Let the queue move back to one of the app's own tracks.

**Expected:** the template shows the player that is playing, the way the Dashboard and the Lock Screen do.

**Actual:** the template stays on the player it resolved first.

**What the log shows**

From a drive on 2026-12-05, [iOS version and build], [car or head unit]. Times are local.

- CarPlayTemplateUIHost asks for the app by bundle id with no player named:
  `MPCPlayerRequest … playerPath=<MPCPlayerPath: bundleID=com.colbyr.ctunes>`
- mediaremoted logged `Calling PlayerPathInvalidationHandler` for that path 7 times in the drive. Every one came
  1 to 10 ms after one of these: a client for the bundle registered or went away, a client set its active player,
  or the host's own connection to mediaremoted started or resumed.
- The phone's active Now Playing client switched directly between my 2 players 9 times while a template was up
  (18:01:06.316, 18:01:25.752, 18:01:32.371, 18:01:38.044, 18:01:42.268, 18:02:06.391, 19:07:31.068, 19:07:41.127,
  19:07:45.651). The handler wasn't called for any of them.
- The CarPlay app, which asks for `MPCPlayerPath: local active`, re-resolved at every one of those switches.
  At 19:07:31 it moved to my player while the template stayed on MusicKit's.

So I think the template only looks again when a client for the bundle comes or goes, and a switch of the active
client between 2 clients of the same bundle isn't one of the things that makes it look.

**Workaround for now:** a second NowPlaying `MediaSession` over the same state, and after each handoff I switch
the application's primary session to it and back. That changes the app's active player, the same handler fires
2 to 4 ms later, and the template resolves again and lands on the right player, about a second late. Tested
2026-12-23 on iOS 27.3.1 (24C101). It shows the template can follow, it just isn't told to.

A forum thread reports that this worked on iOS 26 (https://developer.apple.com/forums/thread/847151). I haven't
run this app on 26 myself, so I can't confirm that part. FB24840951 and FB25020681 from that thread look like the
same problem, and so does https://developer.apple.com/forums/thread/864278 (AVAudioEngine and MusicKit).

**Attached:** [the log archive from the drive, or the trimmed extract], [a video of the car screen], [sample project]

## 2. Code-level support request

**Subject:** Keeping CPNowPlayingTemplate on the right player in an app that uses AVPlayer and ApplicationMusicPlayer

I'm looking for the supported way to keep CarPlay's Now Playing template on the player that is actually playing,
in an app that plays through both AVPlayer and MusicKit.

The app plays a queue that mixes the person's own files (AVPlayer) with Apple Music songs
(`ApplicationMusicPlayer.shared`). On the phone that works: the Lock Screen, Control Center and the CarPlay
Dashboard follow whichever engine is playing. CPNowPlayingTemplate stays on whichever of the app's 2 Now Playing
players it resolved first, so during the other engine's tracks it shows a paused button and a still scrubber, or
it shows the last Apple Music song and its play button restarts that song over the current track. I filed
[FB number] with the log from a drive, and FB24840951 and FB25020681 describe the same thing.

What I've tried on a phone in a car:

1. MPNowPlayingInfoCenter and MPRemoteCommandCenter for my own tracks, leaving MusicKit to publish its songs.
   The template stays on the first player.
2. One NowPlaying `MediaSession` that describes both engines, with `.playing` in its snapshot during Apple Music
   songs. mediaremoted still infers my player's state from the audio session, so it reads paused while MusicKit's
   process is the one making sound.
3. `requestToBecomeSystemPrimary()` at the handoff. It threw `internalFailure` the one time it was asked, and
   mediaremoted's log says it was rejected because the app wasn't the now-playing client yet.

4. Two `MediaSession`s over the same state. After each handoff I ask the second one to become the application's
   primary and then the first one again, a few ms apart. That changes the app's active player, and the template
   resolves again and lands on the right player. I ran this on 2026-12-23 (iOS 27.3.1, 24C101, phone on USB with
   a CarPlay screen): mediaremoted logged `Calling PlayerPathInvalidationHandler` for the template's path 2 to
   4 ms after each change, and after all 6 handoffs the template ended on the player that was playing. It runs
   about a second behind each handoff, and it only works because switching the primary session happens to be one
   of the things that makes the template look again.

My questions:

(a) Is there a supported way to make CPNowPlayingTemplate resolve its player again, or to tell it which of the
app's players to show?

(b) Is switching the application's primary session like that something I can rely on, or is it an accident of
the current implementation?

(c) Is there a supported way for an iOS app to say it's playing while the audio comes from
ApplicationMusicPlayer? `MPNowPlayingInfoCenter.playbackState` is documented as macOS only.

I can send a sample project that shows it with 1 AVPlayer track and 1 Apple Music song, plus the log archive and
a video from the car.
