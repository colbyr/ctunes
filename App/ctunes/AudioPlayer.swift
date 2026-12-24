import AVFoundation
import MediaPlayer
import Observation
import PlexKit
import os
import SwiftUI

/// Plays a queue of Plex tracks and keeps the lock screen in sync.
///
/// The queue is managed here rather than with AVQueuePlayer: advancing by hand
/// on end-of-item keeps the current index, the now-playing metadata and the UI
/// in agreement, which AVQueuePlayer's implicit item advancement makes fiddly.
/// Gapless playback is explicitly out of scope and would need a different
/// design. The index bookkeeping itself lives in `PlayQueue` so it is tested
/// natively on macOS.
@MainActor
@Observable
final class AudioPlayer {
    private(set) var queue = PlayQueue<PlexTrack>() {
        didSet { scheduleQueueSave() }
    }
    /// The entries autoplay appended (`Autoplay.swift`), by entry id: Up
    /// Next draws where the listener's own picks end, and the next batch
    /// is seeded from the others. Not saved with the queue, so a queue
    /// restored at launch reads as all the listener's.
    private(set) var autoplayEntries: Set<Int> = []
    /// Counts `play` calls: a batch fetched for one queue is dropped when
    /// another has replaced it meanwhile.
    private(set) var queueSerial = 0
    /// Called after every cursor move and queue edit, for autoplay to
    /// top the queue up. Set by `AppRuntime`, not a view: a car plays
    /// with no window.
    @ObservationIgnored var queueMoved: (@MainActor () -> Void)?
    /// Whether playback is wanted: what the transport buttons show. The
    /// player can lag behind it while a track buffers or a Bluetooth route
    /// comes up, which is what `playerIsRunning` tracks.
    private(set) var isPlaying = false
    /// Whether AVPlayer's clock is actually running (`timeControlStatus ==
    /// .playing`). The lock screen and a car head unit extrapolate their own
    /// counter from the published rate, so the rate has to follow this, not
    /// `isPlaying`: publishing rate 1 the moment `play()` is called sent the
    /// car's timer ticking over silence while the first track loaded, then
    /// snapping back to zero once audio began.
    private(set) var playerIsRunning = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var repeatMode: RepeatMode = .off
    /// True once the last item has played out with nothing to follow it. The
    /// current track stays put so the header still has something to show;
    /// `resume` plays it again and `restart` goes back to the top.
    private(set) var hasEnded = false
    /// The last session's queue, restored paused at launch and not played
    /// since: what the column offers to resume rather than showing as
    /// Now Playing. Any load of an item ends it.
    private(set) var isRestored = false
    /// When the restored queue was saved, for the resume card's "Yesterday".
    private(set) var restoredSavedAt: Date?
    /// The key the queue saves under (`AppModel.storageKey`), asked when a
    /// queue starts: the tracks are that library's, and a queue carried
    /// across a library switch keeps saving where it began.
    @ObservationIgnored var queueKeyProvider: (@MainActor () -> String?)?
    @ObservationIgnored private var queueKey: String?
    @ObservationIgnored private var queueSave: Task<Void, Never>?
    @ObservationIgnored private var lastQueueSave = Date.distantPast
    private let queueSaveInterval: TimeInterval = 20
    @ObservationIgnored private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?
    nonisolated static let queueStore = QueueStore(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "ctunes/Queues")
    )

    var isShuffled: Bool { queue.isShuffled }
    var currentTrack: PlexTrack? { queue.current }
    var upcoming: ArraySlice<PlayQueue<PlexTrack>.Entry> { queue.upcoming }

    /// Replaced only by `rebuildPlayer`, after a media services reset.
    @ObservationIgnored private nonisolated(unsafe) var player = AVPlayer()
    /// The library the queue was started from, swapped by `adopt` when the
    /// app goes offline or comes back, so timeline reports resume in place.
    private var library: (any LibrarySource)?
    /// Played and upcoming tracks on disk, and the pinned root. Shared with
    /// the offline store, so built by the app and handed in.
    private nonisolated let cache: TrackCache
    /// How many upcoming entries `prefetch` keeps on disk.
    private let prefetchDepth = 3
    /// How streamed tracks leave the server. Per device, never synced: it
    /// is about the network this device is on. A change takes effect on
    /// the next item; rebuilding the current one would restart the track.
    /// The prefetch window follows it: under a cap the next tracks are
    /// fetched as MP3 at that cap through the server's download queue, so
    /// the cache never costs more than the stream it stands in for, and a
    /// second listen on cellular is local. A pinned file plays whatever its
    /// quality; a cached one only when it is as good as the setting asks.
    var streamQuality: StreamQuality {
        didSet {
            UserDefaults.standard.set(streamQuality.rawValue, forKey: Self.streamQualityKey)
            prefetch()
        }
    }
    private static let streamQualityKey = "streamQuality"
    /// The setting is part of the full app (`Access`, set by the runtime):
    /// locked, every stream and the prefetch window are the original
    /// whatever was chosen, and the choice is kept for the unlock. Like a
    /// change of the setting, it takes effect on the next item.
    var streamQualityLocked = false {
        didSet { if streamQualityLocked != oldValue { prefetch() } }
    }
    /// The quality streams are asked for at: the setting, or the original
    /// while it is locked. Everything but Settings reads this one.
    var effectiveStreamQuality: StreamQuality { streamQualityLocked ? .original : streamQuality }
    /// Bytes the cache root is trimmed to. Per device, kept in UserDefaults
    /// under `trackCacheLimit`; the cache is built with it at launch and
    /// told when it changes, which evicts at once.
    var cacheLimit: Int {
        didSet {
            UserDefaults.standard.set(cacheLimit, forKey: Self.cacheLimitKey)
            let cache = cache, limit = cacheLimit
            Task { await cache.setLimit(limit) }
        }
    }
    private nonisolated static let cacheLimitKey = "trackCacheLimit"
    /// The choices the Storage page offers, decimal so they read as the
    /// round figures shown.
    static let cacheLimitOptions = [500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000, 10_000_000_000]
    /// The stored limit, or 2 GB.
    nonisolated static var storedCacheLimit: Int {
        let stored = UserDefaults.standard.integer(forKey: cacheLimitKey)
        return stored > 0 ? stored : 2_000_000_000
    }
    /// Whether the current item was built from a cached file, so a failure
    /// can fall back to the stream instead of burning a retry.
    private var currentItemIsLocal = false
    /// Whether the current item streams through the transcoder, and when it
    /// was paused. The server reaps a paused transcode session after about
    /// four minutes; the item then 404s on its segments and sits in
    /// `waiting` with no status change, so play does nothing until the
    /// track changes. `resume` rebuilds it in place instead.
    private var currentItemIsTranscode = false
    private var pausedAt: Date?
    private let transcodeIdleLimit: TimeInterval = 180
    /// A streamed item that should be playing and has sat in `waiting`
    /// this long with nothing more buffered is not buffering, it is
    /// stuck: the address stopped answering (the phone left the server's
    /// Wi-Fi mid-track, and the item never fails, its range requests just
    /// hang) or a transcode session the server reaped. Either way the app
    /// is asked whether the server is somewhere else now, and the reload
    /// from whichever address answers is a fresh transcode session too.
    /// Rebuilding the transcode on the same address first cost 12s on a
    /// dead one; it is kept only for a stall inside the probe's throttle.
    private let streamStallLimit: Duration = .seconds(4)
    private var stallWatchdog: Task<Void, Never>?
    private var stallRebuilds = 0
    /// Set when the server went away under a stream and nothing on disk
    /// could follow it: the player sits paused on this track and `adopt`
    /// plays it again from here once a server answers.
    private var resumeOnReconnect = false
    /// The server address the current item was built from, so a failure
    /// on an address the app has already moved off is answered here with
    /// a reload, not another probe: the screen that failed first ran the
    /// rediscovery, and asking again inside its throttle read as nothing
    /// answering.
    private var itemBaseURL: URL?
    private var silentPauseCheck: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var timeObserver: Any?
    /// How many scrubbers are on screen. A counter, not a flag: when a Mac
    /// window crosses the compact/regular boundary the new host can appear
    /// before the old one disappears.
    @ObservationIgnored private var scrubbersShown = 0 {
        didSet {
            guard (scrubbersShown > 0) != (oldValue > 0) else { return }
            observeTime()
        }
    }
    @ObservationIgnored private nonisolated(unsafe) var endObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var errorLogObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var resumptionObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var mediaResetObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var terminationObserver: NSObjectProtocol?
    /// Set when an interruption (Siri, a call, a car's voice assistant) cut
    /// playback that was running, so the end of it can pick back up.
    private var resumeAfterInterruption = false
    @ObservationIgnored private nonisolated(unsafe) var itemStatusObserver: NSKeyValueObservation?
    @ObservationIgnored private nonisolated(unsafe) var timeControlObserver: NSKeyValueObservation?
    private nonisolated let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AudioPlayer"
    )
    /// How many times the current entry's item has been rebuilt after failing
    /// to load. Reset whenever the cursor moves.
    private var itemLoadRetries = 0
    private let maxItemLoadRetries = 2
    /// Asked, once a stream has failed every retry, whether the server is
    /// somewhere else now; set by the app, which owns discovery. Returns
    /// true when a fresh library is in place, and hands it over through
    /// `adopt` before returning, so the item reloads from the new address.
    var connectionLost: (@MainActor (Error) async -> Bool)?
    /// True while `connectionLost` is out, so a second failure waits.
    private var recovering = false
    private var commandsConfigured = false
    /// SPIKE (COL-117): the second engine, for `am:` entries.
    @ObservationIgnored let appleMusic = AppleMusicEngine()
    /// SPIKE: bumped by every load that reaches AVPlayer, so a handoff
    /// waiting on MusicKit to go quiet doesn't load over a later one.
    @ObservationIgnored private var handoffGeneration = 0
    @ObservationIgnored private var reclaim: Task<Void, Never>?
    /// SPIKE: the session was made exclusive before the Plex item loaded
    /// (`takeSessionFirst`), so the car is told as `AVPlayer` starts.
    @ObservationIgnored private var tookSessionFirst = false
    /// SPIKE: the load in hand moves the audio from `AVPlayer` to
    /// MusicKit, so the car's template has to be told to look. False from
    /// one Apple Music song to the next: it is on MusicKit's player
    /// already, and a bounce there only made it read again (0.2s of the
    /// play glyph once, 12-23 23:41:17).
    @ObservationIgnored private var carNeedsTelling = true
    /// SPIKE (COL-117): Now Playing through iOS 27's `MediaSession` in
    /// place of the two MediaPlayer centers, when the spike page's switch
    /// was on at launch. Nil is the MediaPlayer path, untouched. Apple
    /// calls mixing the two undefined, so every write below goes to one
    /// or the other.
    @ObservationIgnored let nowPlaying: NowPlayingPublisher? = NowPlayingPublisher.isOn ? NowPlayingPublisher() : nil
    /// SPIKE: set at a handoff back from MusicKit, so the session is
    /// claimed again once AVPlayer is audible.
    @ObservationIgnored private var claimsSessionOnStart = false
    /// SPIKE: whether we write now-playing info while MusicKit plays, or
    /// leave the lock screen to MusicKit. Toggled from the spike page.
    static var writesNowPlayingForAppleMusic: Bool {
        get { UserDefaults.standard.object(forKey: "amSpike.writeNowPlaying") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "amSpike.writeNowPlaying") }
    }
    private var leavesNowPlayingToMusicKit: Bool {
        appleMusic.isActive && !Self.writesNowPlayingForAppleMusic
    }

    /// One id per `play` call, so the server groups a listening session's
    /// timeline reports together.
    private var sessionIdentifier = UUID().uuidString
    private var lastReportedProgress: Double = 0
    /// Set once the current play-through has been handled as ended, so the
    /// notification and the clock fallback can't both advance the queue.
    private var itemEndHandled = false
    /// Plex counts a play from the periodic reports, so these have to keep
    /// flowing while a track plays; every 10s is what Plexamp does.
    private let reportInterval: Double = 10

    /// Restarting rather than stepping back is the platform convention once
    /// playback is a few seconds in.
    private let restartThreshold: Double = 3

    init(cache: TrackCache) {
        self.cache = cache
        streamQuality = UserDefaults.standard.string(forKey: Self.streamQualityKey)
            .flatMap(StreamQuality.init(rawValue:)) ?? .original
        cacheLimit = Self.storedCacheLimit
        player.actionAtItemEnd = .pause
        #if DEBUG
        if ProcessInfo.processInfo.environment["CTUNES_DEV_MUTE"] != nil { player.volume = 0 }
        #endif
        observeTime()
        observeTimeControl()
        observeItemEnd()
        observeInterruptions()
        wireAppleMusic()
        nowPlaying?.player = self
    }

    /// The session the track cache downloads through. One connection: the
    /// current track is streaming through AVPlayer's own pool at the same
    /// time and must not be starved. Fail fast rather than park the
    /// download queue waiting for a network.
    static func downloadSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 1
        config.waitsForConnectivity = false
        // Twenty seconds without a byte, not the default minute: a fetch on
        // an address the phone walked away from held the one download slot
        // for the whole minute before the cache gave up on it.
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }

    /// A scrubber on screen wants the clock at 0.5s; otherwise it ticks once
    /// a second. Balanced by `scrubberDisappeared`.
    func scrubberAppeared() { scrubbersShown += 1 }
    func scrubberDisappeared() { scrubbersShown = max(0, scrubbersShown - 1) }

    /// The library, again whenever its connection changes. With no server
    /// the queue keeps playing from files on disk; with one back it
    /// reports timelines again and the prefetch window refills.
    func adopt(_ library: (any LibrarySource)?) {
        self.library = library
        guard let library, library.isConnected else {
            prefetch()
            return
        }
        // A server that answers again deserves a fresh try at whatever
        // failed on the old address, not the cache's five-minute backoff.
        Task { await cache.retryFailed() }
        if resumeOnReconnect, currentTrack != nil, !hasEnded {
            resumeOnReconnect = false
            log.notice("server back, resuming at \(self.currentTime, format: .fixed(precision: 1))s")
            activateSession()
            loadCurrentItem(autoPlay: true, startAt: currentTime)
        } else {
            prefetch()
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeControlObserver?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let errorLogObserver { NotificationCenter.default.removeObserver(errorLogObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let resumptionObserver { NotificationCenter.default.removeObserver(resumptionObserver) }
        if let routeChangeObserver { NotificationCenter.default.removeObserver(routeChangeObserver) }
        if let mediaResetObserver { NotificationCenter.default.removeObserver(mediaResetObserver) }
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
    }

    // MARK: - Playback

    func play(_ tracks: [PlexTrack], startingAt index: Int, library: any LibrarySource) {
        self.library = library
        isRestored = false
        restoredSavedAt = nil
        queueKey = queueKeyProvider?()
        queue = PlayQueue(tracks, startingAt: index)
        autoplayEntries = []
        queueSerial += 1
        sessionIdentifier = UUID().uuidString
        activateSession()
        configureRemoteCommands()
        setRemoteCommandsEnabled(true)
        // Shuffle is a property of the queue, and this is a new one: without
        // this the lock screen and a car head unit keep showing the old
        // queue's shuffle as on.
        updateNowPlayingModes()
        loadCurrentItem(autoPlay: true)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        resume(afterMusicKit: false)
    }

    /// `afterMusicKit` (SPIKE): MusicKit's session interrupted ours and
    /// still holds the audio, paused. An exclusive session can't take it
    /// back from the background ("can't stop others…"), so the player
    /// starts under a mixable one and the session is reclaimed once it is
    /// audible, as at a handoff.
    private func resume(afterMusicKit: Bool) {
        guard currentTrack != nil else { return }
        nowPlaying?.claim("resume")
        resumeAfterInterruption = false
        resumeOnReconnect = false
        // Nothing left to resume: a lock-screen play after the end starts over.
        if hasEnded {
            restart()
            return
        }
        // SPIKE: before `activateSession`. Our non-mixable session going
        // active interrupts MusicKit's, which plays in RemotePlayerService.
        if appleMusic.isActive {
            appleMusic.play()
            pausedAt = nil
            isPlaying = true
            updateNowPlayingPlaybackState()
            return
        }
        if afterMusicKit, AppleMusicEngine.holdsMixableSession {
            AppleMusicEngine.holdMixableSession(log: appleMusic.log)
            claimsSessionOnStart = true
            reclaimExclusiveSession()
        } else {
            activateSession()
        }
        // Emptied while waiting for a server: try the entry again.
        guard player.currentItem != nil else {
            loadCurrentItem(autoPlay: true, startAt: currentTime)
            return
        }
        if currentItemIsTranscode, let pausedAt, Date().timeIntervalSince(pausedAt) > transcodeIdleLimit {
            reloadTranscode(reason: "idle past the server's limit")
        } else {
            player.play()
        }
        pausedAt = nil
        isPlaying = true
        updateNowPlayingPlaybackState()
        reportTimeline(.playing)
    }

    func pause() {
        resumeAfterInterruption = false
        resumeOnReconnect = false
        player.pause()
        if appleMusic.isActive { appleMusic.pause() }
        if isPlaying { pausedAt = Date() }
        isPlaying = false
        updateNowPlayingPlaybackState()
        reportTimeline(.paused)
        saveQueue()
    }

    /// A manual skip. Repeat-one is deliberately ignored here: skipping past
    /// a track you asked to hear again should still skip it.
    func next() {
        advance(wrapping: repeatMode == .all)
    }

    /// Plays the queue again from the top, whatever the repeat mode.
    func restart() {
        guard !queue.isEmpty else { return }
        queue.jump(to: 0)
        loadCurrentItem(autoPlay: true)
    }

    /// No `stopped` report for the track being left, here or in any other
    /// track-to-track move: the next track's `playing` report carries the
    /// session on. The server keys its transcode session by client, and a
    /// `stopped` that lands after the next track's transcode has started
    /// terminates it, after which every segment is a 200 with no body and
    /// the item fails a minute later with -1005. Fire-and-forget reports
    /// can't be ordered against the item load, so the stop is simply not
    /// sent. `finish` still sends it when the queue runs out.
    private func advance(wrapping: Bool) {
        guard queue.advance(wrapping: wrapping) else {
            finish()
            return
        }
        loadCurrentItem(autoPlay: true)
    }

    /// The end of the line: stop where we are and flag it so the UI can say
    /// so. The head stays at the end rather than rewinding.
    private func finish() {
        player.pause()
        if appleMusic.isActive { appleMusic.pause() }
        isPlaying = false
        updateNowPlayingPlaybackState()
        hasEnded = true
        // Not `pause()`: the session is over, so the last report is a stop.
        reportTimeline(.stopped)
        // Played out: nothing left to pick up at the next launch.
        queueSave?.cancel()
        if let queueKey { Self.queueStore.remove(key: queueKey) }
    }

    /// Reached from the end-of-item notification and from the clock fallback
    /// below, so it has to be safe to hit twice for one play-through.
    private func currentItemEnded() {
        guard !itemEndHandled else { return }
        itemEndHandled = true
        guard repeatMode != .one else {
            // MusicKit has moved off the song onto its padding: load it again.
            if appleMusic.isActive {
                loadCurrentItem(autoPlay: true)
                return
            }
            seek(to: 0)
            player.play()
            reportTimeline(.playing)
            return
        }
        advance(wrapping: repeatMode == .all)
    }

    // MARK: - Modes

    func toggleShuffle() {
        if queue.isShuffled { queue.unshuffle() } else { queue.shuffle(groupedBy: PlexTrack.shuffleGrouping) }
        updateNowPlayingModes()
        prefetch()
    }

    func cycleRepeat() {
        setRepeat(repeatMode.next)
    }

    /// Siri's "repeat" sets a mode outright rather than cycling.
    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        updateNowPlayingModes()
        prefetch()
        scheduleQueueSave()
    }

    func previous() {
        // Check the threshold before retreating: retreat() moves the cursor.
        if currentTime > restartThreshold {
            seek(to: 0)
            return
        }
        guard queue.currentIndex > 0 else {
            seek(to: 0)
            return
        }
        _ = queue.retreat()
        loadCurrentItem(autoPlay: true)
    }

    /// `landed` runs once `currentTime` reflects the seek, so a scrubber can
    /// hold its thumb until then rather than flash back to the old time.
    func seek(to seconds: Double, landed: (@MainActor () -> Void)? = nil) {
        // Moving the head is a fresh run at the end of the item.
        itemEndHandled = false
        log.info("seek to \(seconds, format: .fixed(precision: 1))s")
        if appleMusic.isActive {
            appleMusic.seek(to: seconds)
            currentTime = seconds
            updateNowPlayingPlaybackState()
            landed?()
            return
        }
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        player.seek(to: time) { [weak self] _ in
            Task { @MainActor in
                self?.currentTime = seconds
                self?.updateNowPlayingPlaybackState()
                self?.scheduleQueueSave()
                landed?()
            }
        }
    }

    // MARK: - Queue

    func playNext(_ tracks: [PlexTrack], library: any LibrarySource) {
        enqueue(tracks, library: library) { $0.playNext(tracks) }
    }

    func addToQueue(_ tracks: [PlexTrack], library: any LibrarySource) {
        enqueue(tracks, library: library) { $0.append(tracks) }
    }

    /// Autoplay's batch, at the end of the queue it was fetched for.
    /// `continuing` plays on when the queue ran out while the batch was
    /// being fetched.
    func appendAutoplay(_ tracks: [PlexTrack], serial: Int, continuing: Bool) {
        guard serial == queueSerial, !queue.isEmpty, !tracks.isEmpty else { return }
        let known = Set(queue.entries.map(\.id))
        queue.append(tracks)
        autoplayEntries.formUnion(queue.entries.map(\.id).filter { !known.contains($0) })
        log.notice("autoplay appended \(tracks.count), \(self.queue.upcoming.count) up next")
        if hasEnded, continuing {
            advance(wrapping: false)
        } else {
            prefetch()
        }
    }

    /// Takes back what autoplay appended and hasn't played: switching it
    /// off leaves the queue the listener built.
    func dropAutoplay() {
        let doomed = queue.upcoming.filter { autoplayEntries.contains($0.id) }.map(\.id)
        for id in doomed {
            if let index = queue.index(of: id) { queue.remove(at: index) }
        }
        autoplayEntries.subtract(doomed)
        if !doomed.isEmpty { prefetch() }
    }

    func jump(to entry: PlayQueue<PlexTrack>.Entry) {
        guard let index = queue.index(of: entry.id), index != queue.currentIndex else { return }
        queue.jump(to: index)
        loadCurrentItem(autoPlay: true)
    }

    func remove(_ entry: PlayQueue<PlexTrack>.Entry) {
        guard let index = queue.index(of: entry.id) else { return }
        // Only a real stop: removing the current entry with nothing left to
        // play. Otherwise the next track's report takes over (see `advance`).
        if index == queue.currentIndex, queue.entries.count == 1 { reportTimeline(.stopped) }
        guard queue.remove(at: index) else {
            prefetch()
            return
        }
        guard queue.current != nil else {
            appleMusic.stop()
            player.replaceCurrentItem(with: nil)
            pause()
            hasEnded = false
            clearNowPlaying()
            setRemoteCommandsEnabled(false)
            return
        }
        loadCurrentItem(autoPlay: isPlaying)
    }

    /// With nothing queued, enqueueing is just starting playback; `library`
    /// is only needed on that path, since `play` is what stores it.
    private func enqueue(
        _ tracks: [PlexTrack],
        library: any LibrarySource,
        _ mutate: (inout PlayQueue<PlexTrack>) -> Void
    ) {
        guard !queue.isEmpty else {
            play(tracks, startingAt: 0, library: library)
            return
        }
        mutate(&queue)
        prefetch()
    }

    // MARK: - Saved queue

    /// Puts the last session's queue back, paused where it was, without
    /// loading an item: nothing plays or claims the lock screen until it
    /// is resumed (`loadCurrentItem` wakes it). Only over an empty queue,
    /// or over another restored one when the library changes.
    func restore(_ snapshot: QueueSnapshot, key: String, library: any LibrarySource) {
        guard queue.isEmpty || isRestored else { return }
        let restored = snapshot.queue
        guard let track = restored.current else { return }
        self.library = library
        queueKey = key
        restoredSavedAt = snapshot.savedAt
        isRestored = true
        queue = restored
        autoplayEntries = []
        queueSerial += 1
        repeatMode = snapshot.repeatModeValue
        currentTime = snapshot.position
        duration = track.durationSeconds ?? 0
        isPlaying = false
        hasEnded = false
        log.notice("restored a queue of \(restored.entries.count) at \(restored.currentIndex), \(snapshot.position, format: .fixed(precision: 1))s")
    }

    /// Drops a restored queue nobody played, for a library with none saved.
    func forgetRestored() {
        guard isRestored else { return }
        isRestored = false
        restoredSavedAt = nil
        queueKey = nil
        queue = PlayQueue()
        currentTime = 0
        duration = 0
    }

    /// The first load of a restored queue: from here it is the session's.
    private func wakeRestored() {
        guard isRestored else { return }
        isRestored = false
        restoredSavedAt = nil
        sessionIdentifier = UUID().uuidString
        activateSession()
        configureRemoteCommands()
        setRemoteCommandsEnabled(true)
        updateNowPlayingModes()
    }

    /// Every queue change lands here; a second later the queue is written,
    /// so a burst of edits (a drag through Up Next) is one write.
    private func scheduleQueueSave() {
        queueSave?.cancel()
        queueSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveQueue()
        }
    }

    /// Writes the queue and the position now, encoded off the main actor,
    /// or on it and waited for when the process is about to exit. Not
    /// periodically while playing: every track change, pause, seek and
    /// trip to the background writes it, and a write every few seconds
    /// would cost battery for the seconds into one track.
    private func saveQueue(waiting: Bool = false) {
        queueSave?.cancel()
        queueSave = nil
        guard !queue.isEmpty, !hasEnded else { return }
        if queueKey == nil { queueKey = queueKeyProvider?() }
        guard let key = queueKey else { return }
        // A restored queue keeps its date until it plays.
        let snapshot = QueueSnapshot(queue, repeatMode: repeatMode, position: currentTime,
                                     savedAt: isRestored ? (restoredSavedAt ?? .now) : .now)
        lastQueueSave = .now
        log.info("saving the queue at \(snapshot.currentIndex), \(snapshot.position, format: .fixed(precision: 1))s")
        if waiting {
            try? Self.queueStore.save(snapshot, key: key)
        } else {
            Task.detached(priority: .utility) { try? Self.queueStore.save(snapshot, key: key) }
        }
    }

    // MARK: - Cache

    /// Keeps the next few entries on disk, and the current one last: it's
    /// already streaming, and a second copy of the same bytes competes with
    /// the stream when it needs the headroom most. It only helps the first
    /// track of a `play` call, since every later one was fetched before it
    /// started. Called from `loadCurrentItem` (every cursor move funnels
    /// there) and from the mutations that change the window without moving
    /// the cursor: `enqueue`, `toggleShuffle`, `remove` of another entry,
    /// `cycleRepeat`.
    private func prefetch() {
        queueMoved?()
        guard let library else { return }
        var tracks = Array(queue.upcoming.prefix(prefetchDepth).map(\.item))
        if repeatMode == .all, tracks.count < prefetchDepth {
            tracks += queue.entries.prefix(prefetchDepth - tracks.count).map(\.item)
        }
        if let currentTrack { tracks.append(currentTrack) }
        // Offline there are no sources; an empty window is fine, since
        // `retain` leaves pins alone. At the streaming quality: a copy as
        // good as the stream, never an original behind a cap.
        let quality = effectiveStreamQuality
        let sources = tracks.compactMap { library.trackSource(for: $0, quality: quality) }
        Task { await cache.retain(window: sources) }
        // Apple Music entries have no file to fetch; their songs are
        // looked up ahead instead, so the handoff waits on MusicKit alone.
        AppleMusic.shared.warm(tracks.filter(\.isAppleMusic))
    }

    /// Bytes of cached audio on disk.
    func cacheUsage() async -> Int {
        await cache.usage()
    }

    /// Drops every cached file except the one playing. Never the pinned root.
    func clearCache() async {
        let playing = currentTrack?.part.flatMap { part in
            library.map { part.cachePath(server: $0.serverIdentifier) } ?? nil
        }
        await cache.clear(keepingPath: playing)
    }

    /// Stops playback and forgets everything, cache included, so nothing of
    /// the account is left on the device.
    func signOut() async {
        reportTimeline(.stopped)
        queueSave?.cancel()
        queueKey = nil
        isRestored = false
        restoredSavedAt = nil
        appleMusic.stop()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        hasEnded = false
        queue = PlayQueue()
        library = nil
        clearNowPlaying()
        setRemoteCommandsEnabled(false)
        await cache.clear()
    }

    // MARK: - Item loading

    private func loadCurrentItem(autoPlay: Bool, startAt: Double = 0) {
        guard let library else { return }
        wakeRestored()
        // The cached or pinned file when there is one, else the stream. Both
        // resolve synchronously: an await here would let the cursor move
        // under us. Looked up by server and part, not by source, since an
        // offline library has no source to give.
        //
        // An entry with neither is skipped, not left under the cursor: a
        // queue built online and carried offline runs out of files past the
        // prefetch window, and returning here left the old item in the
        // player with `isPlaying` true and the new track's name over silence.
        // But when nothing from here on has a file and there is no server,
        // the cursor goes back to the entry asked for and waits there: an
        // album tapped in the seconds before launch finds the server, or a
        // queue that walked out of Wi-Fi, used to skip through every entry
        // in a burst and end.
        let server = library.serverIdentifier
        let asked = queue.currentIndex
        var playable: (track: PlexTrack, part: PlexPart, local: URL?, url: URL)?
        while let track = currentTrack {
            if track.isAppleMusic {
                loadAppleMusic(track, autoPlay: autoPlay, startAt: startAt)
                return
            }
            // The library's one answer: a file on disk as good as the
            // streaming quality asks (a pinned one as it is, and anything
            // on disk with no server), else the stream, else nothing.
            if let part = track.part {
                switch library.availability(of: track, quality: effectiveStreamQuality) {
                case .local(let url):
                    playable = (track, part, url, url)
                case .stream:
                    if let url = remoteURL(for: track) { playable = (track, part, nil, url) }
                case .none:
                    break
                }
                if playable != nil { break }
            }
            log.error("nothing to play for the current entry, skipping")
            guard queue.advance(wrapping: false) else {
                if !library.isConnected, queue.jump(to: asked), let track = currentTrack {
                    waitForServer(on: track, startAt: startAt)
                } else {
                    finish()
                }
                return
            }
        }
        guard let (track, part, local, url) = playable else { return }
        if appleMusic.isActive {
            let background = UIApplication.shared.applicationState != .active
            appleMusic.log.notice("handoff MusicKit → AVPlayer (background=\(background), mixable=\(AppleMusicEngine.holdsMixableSession), session \(self.nowPlaying?.primacy ?? "off", privacy: .public))")
            claimsSessionOnStart = true
            appleMusic.stop()
            // MusicKit's running, not AVPlayer's, which has yet to load:
            // left true, the Plex track was published as playing from 0
            // until the player's first status arrived.
            playerIsRunning = false
            // In the background our session can't interrupt MusicKit's, so
            // the item is loaded only once MusicKit has gone quiet.
            if AppleMusicEngine.holdsMixableSession {
                if !background, AppleMusicEngine.takesSessionFirst {
                    takeSessionFirst()
                } else {
                    reclaimExclusiveSession()
                }
            } else if background {
                handoffGeneration += 1
                let generation = handoffGeneration
                Task {
                    await appleMusic.quiesce()
                    guard generation == handoffGeneration, !appleMusic.isActive else { return }
                    loadCurrentItem(autoPlay: autoPlay, startAt: startAt)
                }
                return
            }
        }
        handoffGeneration += 1
        currentItemIsLocal = local != nil
        currentItemIsTranscode = local == nil && effectiveStreamQuality.bitrate != nil
        if currentItemIsLocal {
            Task { await cache.touch(server: server, part: part) }
        }

        itemLoadRetries = 0
        stallRebuilds = 0
        resumeOnReconnect = false
        currentTime = startAt
        duration = track.durationSeconds ?? 0
        hasEnded = false
        itemEndHandled = false
        loadItem(url: url, autoPlay: autoPlay, startAt: startAt)
        updateNowPlayingInfo(for: track)
        reportTimeline(isPlaying ? .playing : .paused)
        prefetch()
    }

    /// The stream for `track` at the current quality. Both the first load
    /// and the re-stream after a bad local file come through here.
    ///
    /// One transcode session per item, not the listening session's id:
    /// starting the next track under the key the previous one was still
    /// streaming from gave 30s of 404s on the new segments before AVPlayer
    /// found them. A fresh key per item sidesteps that, and the server
    /// tears down the client's previous transcode on its own either way.
    private func remoteURL(for track: PlexTrack) -> URL? {
        library?.streamURL(for: track, quality: effectiveStreamQuality, sessionIdentifier: UUID().uuidString)
    }

    /// Builds the player item for `url` and watches it fail. The first range
    /// request for a new track has been seen to die with `NSURLError -1005`
    /// when CFNetwork reuses a keep-alive connection the server has already
    /// dropped; AVPlayer then sits on the failed item forever, which looks
    /// like playback stopping after one track. A fresh item opens a fresh
    /// connection, so retry before giving up on the track.
    private func loadItem(url: URL, autoPlay: Bool, startAt: Double = 0) {
        // The URL itself carries the Plex token, so log only where it points.
        let source = currentItemIsLocal
            ? "local" + (TrackCache.quality(ofFile: url).bitrate.map { "(\($0)k)" } ?? "")
            : effectiveStreamQuality.bitrate.map { "stream(\($0)k)" } ?? "stream"
        log.info("load item \(source, privacy: .public) autoPlay=\(autoPlay) retry=\(self.itemLoadRetries)")
        let item = AVPlayerItem(url: url)
        itemBaseURL = currentItemIsLocal ? nil : library?.serverURL
        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            switch item.status {
            case .readyToPlay:
                self.log.info("item ready, duration \(item.duration.seconds, format: .fixed(precision: 1))s")
            case .failed:
                let error = item.error.map { "\($0)" } ?? "no error"
                self.log.error("item failed: \(error, privacy: .public)")
            default:
                break
            }
            guard item.status == .failed else { return }
            Task { @MainActor in self.itemFailedToLoad(item, url: url) }
        }
        if startAt > 0 {
            item.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), completionHandler: nil)
        }
        // `replaceCurrentItem` is asynchronous, and at rate 1 the outgoing
        // item keeps rendering until the swap lands. A new `start.m3u8`
        // makes the server tear down the client's previous transcode, so a
        // skipped HLS item played a truncated segment in that gap: a burst
        // of garbled audio before the next track. Stop the clock first.
        player.pause()
        player.replaceCurrentItem(with: item)
        // An item loaded paused starts its transcode session all the same,
        // and the server's idle clock with it.
        pausedAt = autoPlay ? nil : Date()
        if autoPlay {
            player.play()
            isPlaying = true
        }
    }

    /// A fresh transcode session for the current track, from where it was.
    private func reloadTranscode(reason: String) {
        guard let track = currentTrack, let url = remoteURL(for: track) else { return }
        log.info("transcode \(reason, privacy: .public), rebuilding at \(self.currentTime, format: .fixed(precision: 1))s")
        itemLoadRetries = 0
        itemEndHandled = false
        loadItem(url: url, autoPlay: true, startAt: currentTime)
    }

    private func itemFailedToLoad(_ item: AVPlayerItem, url: URL) {
        // A stale observer from an item that was already replaced.
        guard player.currentItem === item else { return }
        // Every reload below starts at `currentTime`: zero for an item that
        // never loaded, and where it got to for one that died mid-track,
        // which used to start the track over.
        // A cached file that won't play is a bad file: drop it and stream,
        // with the stream's own retries still to come. Offline there is no
        // stream, so a bad pinned file evicts and the queue moves on.
        if currentItemIsLocal, let track = currentTrack, library != nil {
            log.error("cached file failed to load, evicting and streaming")
            currentItemIsLocal = false
            currentItemIsTranscode = effectiveStreamQuality.bitrate != nil
            Task { await cache.evict(fileAt: url) }
            guard let streamURL = remoteURL(for: track) else {
                advance(wrapping: false)
                return
            }
            loadItem(url: streamURL, autoPlay: isPlaying, startAt: currentTime)
            return
        }
        if itemLoadRetries < maxItemLoadRetries {
            itemLoadRetries += 1
            loadItem(url: url, autoPlay: isPlaying, startAt: currentTime)
            return
        }
        // Every retry went to the same address. A phone that left the
        // server's Wi-Fi still streams from the LAN address discovery
        // picked; let the app probe again and reload from the one that
        // answers, or go offline, before giving up on the track.
        if connectionLost != nil, !recovering {
            log.error("stream failed \(self.itemLoadRetries) times, asking for rediscovery")
            recoverConnection(for: item, stalled: false)
            return
        }
        log.error("giving up on track after \(self.itemLoadRetries) retries, advancing")
        // The track is unplayable: move on rather than stall the queue. No
        // wrapping, so a server that is down doesn't cycle the queue forever.
        advance(wrapping: false)
    }

    /// A stream that failed every retry, or sat stalled past the limit:
    /// asks the app whether the server is somewhere else now. Recovered,
    /// the item reloads from the fresh address where it was. Not recovered
    /// and offline, the queue moves on when the next entry is on disk and
    /// otherwise pauses here to pick up on its own when the server is
    /// back; running the queue out over entries with no file and no
    /// stream was how a walk out of Wi-Fi ended in silence. Not recovered
    /// but still online (a probe too soon after the last), a stalled
    /// transcode is rebuilt on the same address, any other stalled item
    /// is left to its own retries with the watchdog re-armed, and a
    /// failed one is given up on.
    private func recoverConnection(for item: AVPlayerItem, stalled: Bool) {
        guard let connectionLost, !recovering else {
            if stalled { watchForStall(player.timeControlStatus) }
            return
        }
        if let current = library?.serverURL, current != itemBaseURL,
           let track = currentTrack, let url = remoteURL(for: track) {
            log.notice("library moved since the item loaded, reloading from it at \(self.currentTime, format: .fixed(precision: 1))s")
            itemLoadRetries = 0
            stallRebuilds = 0
            loadItem(url: url, autoPlay: isPlaying, startAt: currentTime)
            return
        }
        recovering = true
        Task {
            let recovered = await connectionLost(Self.connectionError(in: item))
            recovering = false
            guard player.currentItem === item else { return }
            if recovered, let track = currentTrack, let url = remoteURL(for: track) {
                log.notice("reloading from the address that answered at \(self.currentTime, format: .fixed(precision: 1))s")
                itemLoadRetries = 0
                stallRebuilds = 0
                loadItem(url: url, autoPlay: isPlaying, startAt: currentTime)
                return
            }
            if library?.isConnected == false {
                if nextEntryIsOnDisk {
                    advance(wrapping: false)
                } else {
                    pauseForReconnect()
                }
                return
            }
            if !stalled {
                advance(wrapping: false)
            } else if currentItemIsTranscode, stallRebuilds < 2 {
                // Inside the probe's throttle, a reaped session on an
                // address that just answered still wants a fresh one.
                stallRebuilds += 1
                reloadTranscode(reason: "stalled in waiting")
            } else {
                watchForStall(player.timeControlStatus)
            }
        }
    }

    private var nextEntryIsOnDisk: Bool {
        guard let library, let next = queue.upcoming.first?.item else { return false }
        if case .local = library.availability(of: next, quality: effectiveStreamQuality) { return true }
        return false
    }

    /// An entry with no file and no server to stream it from: the player
    /// empties, the header and the lock screen show the track, paused, and
    /// `adopt` loads it once a server answers. `resume` reloads it too, so
    /// a press of play tries again.
    private func waitForServer(on track: PlexTrack, startAt: Double) {
        log.notice("no file and no server for the current entry, waiting")
        player.replaceCurrentItem(with: nil)
        currentItemIsLocal = false
        currentItemIsTranscode = false
        itemBaseURL = nil
        itemLoadRetries = 0
        stallRebuilds = 0
        currentTime = startAt
        duration = track.durationSeconds ?? 0
        hasEnded = false
        itemEndHandled = false
        updateNowPlayingInfo(for: track)
        pauseForReconnect()
    }

    /// Offline with nothing on disk to move on to: stop here rather than
    /// run the queue out, and play again from this spot when `adopt`
    /// brings a server back. The lock screen reads paused meanwhile; a
    /// press of play or pause takes over.
    private func pauseForReconnect() {
        log.notice("offline mid-stream, pausing until a server answers")
        player.pause()
        pausedAt = Date()
        isPlaying = false
        resumeOnReconnect = true
        updateNowPlayingPlaybackState()
    }

    /// AVFoundation wraps the transport error; the app decides on the
    /// `URLError` underneath. A failure with none is read as the host not
    /// answering, which is what an item on a stale address looks like.
    private static func connectionError(in item: AVPlayerItem) -> Error {
        var error = item.error
        while let current = error {
            if current is URLError { return current }
            error = (current as NSError).userInfo[NSUnderlyingErrorKey] as? Error
        }
        return URLError(.cannotConnectToHost)
    }

    // MARK: - Timeline

    /// Fire and forget: a slow server must never stall playback, and a lost
    /// report just means the next one carries the update.
    private func reportTimeline(_ state: PlaybackState) {
        guard let track = currentTrack, let library, !track.isAppleMusic else { return }
        lastReportedProgress = currentTime
        let time = currentTime
        let session = sessionIdentifier
        Task {
            try? await library.reportTimeline(
                track, state: state, time: time, sessionIdentifier: session
            )
        }
    }

    private func reportProgressIfDue() {
        guard isPlaying else { return }
        // A seek can move the clock backwards, so compare on distance.
        guard abs(currentTime - lastReportedProgress) >= reportInterval else { return }
        reportTimeline(.playing)
        // The position too, now and then: a process ended in the
        // background without a word (jetsam, a crash) still resumes close
        // to where it was.
        if Date.now.timeIntervalSince(lastQueueSave) >= queueSaveInterval { saveQueue() }
    }

    /// Without an active `.playback` session, audio plays in the foreground and
    /// stops the moment the screen locks.
    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        // iOS 27 logs the synchronous call as a main-thread hang risk. The
        // player activates the session itself on play, so this can go
        // async without holding playback back.
        if #available(iOS 27, *) {
            Task {
                do { try await session.activate(options: []) } catch { activationFailed(error) }
            }
        } else {
            do { try session.setActive(true) } catch { activationFailed(error) }
        }
    }

    /// Something with priority holds the audio (a call, Siri mid-sentence)
    /// and play was pressed anyway. The player was told to play and won't,
    /// so say paused rather than show playing over silence, and leave the
    /// resume to the end of whatever has the session. A player that is
    /// running regardless activated the session itself; leave it be.
    /// On a Mac activation is unimplemented (`-4`) and nothing holds the
    /// audio, so the failure says nothing about whether the player can play.
    private func activationFailed(_ error: Error) {
        log.error("session activation failed: \(error, privacy: .public)")
        guard !ProcessInfo.processInfo.isiOSAppOnMac else { return }
        guard isPlaying, !playerIsRunning else { return }
        player.pause()
        handleInterruptionBegan()
    }

    /// Only a scrubber needs the clock at 0.5s; nothing else reads it more
    /// than once a second. Halving the tick halves the main-actor hops for
    /// the whole session, most of which plays with the screen off.
    private func observeTime() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        let seconds = scrubbersShown > 0 ? 0.5 : 1.0
        let interval = CMTime(seconds: seconds, preferredTimescale: 600)
        // Hop to the main actor rather than asserting isolation: the observer
        // block isn't guaranteed to satisfy the main-thread dispatch assertion
        // even when the queue is .main, and assuming it crashes the process.
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
            [weak self] time in
            let seconds = time.seconds
            let item = self?.player.currentItem
            Task { @MainActor in
                // A tick from an item since replaced would put its time on
                // the new track, and could read as that track's end.
                guard let self, self.player.currentItem === item else { return }
                self.currentTime = seconds
                if let itemDuration = self.player.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
                // Not `updateNowPlayingPlaybackState()`: the system
                // extrapolates elapsed time from the last rate it was given,
                // so the lock screen needs a write on state changes only.
                // Sending the dictionary every tick was an XPC round trip
                // twice a second for the whole session.
                self.reportProgressIfDue()
                self.finishIfRunPastEnd()
            }
        }
    }

    /// Follows the player's own account of whether it is running. `play()`
    /// only sets the rate; the clock starts once the item is ready and the
    /// route is up, and stalls silently when it can't keep up.
    private func observeTimeControl() {
        timeControlObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) {
            [weak self] player, _ in
            guard let self else { return }
            let status = player.timeControlStatus
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            self.log.info("timeControlStatus \(status.label, privacy: .public) waiting=\(reason, privacy: .public)")
            Task { @MainActor in
                // SPIKE: AVPlayer was emptied for MusicKit; its pause on the
                // handoff says nothing about whether audio is running.
                guard !self.appleMusic.isActive else { return }
                self.playerIsRunning = status == .playing
                self.updateNowPlayingPlaybackState()
                if status == .playing, self.claimsSessionOnStart {
                    self.claimsSessionOnStart = false
                    self.nowPlaying?.claim("AVPlayer running after MusicKit")
                    // Under the mixable hold ours isn't the active client
                    // until the session is exclusive again, and the bounce
                    // waits for that (`reclaimExclusiveSession`). With the
                    // session taken first it is exclusive already: the
                    // audio daemon had ours as playing 60ms before this
                    // status arrived (12-23), and the election follows it.
                    if self.tookSessionFirst, NowPlayingPublisher.bounceStyle == .turn {
                        self.nowPlaying?.bounce("AVPlayer running after MusicKit", after: .milliseconds(60), .milliseconds(500))
                    } else if self.tookSessionFirst || !AppleMusicEngine.holdsMixableSession {
                        self.nowPlaying?.bounce("AVPlayer running after MusicKit", after: .milliseconds(500))
                    }
                    self.tookSessionFirst = false
                }
                self.watchForStall(status)
                self.watchForSilentPause(status)
            }
        }
    }

    /// The system can pause the player and tell no one: no deactivation, no
    /// route change. `isPlaying` then stays true over silence, the first
    /// play/pause press "pauses" a stopped player, and the transcode idle
    /// clock never starts. So a player that sits paused while playback is
    /// wanted is taken at its word. After a beat, and on the live status:
    /// `loadItem` pauses across every item swap, the end of an item pauses
    /// until the queue advances, and an interruption's own notification
    /// should get there first, since it knows why.
    private func watchForSilentPause(_ status: AVPlayer.TimeControlStatus) {
        silentPauseCheck?.cancel()
        silentPauseCheck = nil
        guard status == .paused, isPlaying else { return }
        let item = player.currentItem
        silentPauseCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.isPlaying,
                  self.player.timeControlStatus == .paused,
                  let item, self.player.currentItem === item,
                  // A failed item belongs to the retry path.
                  item.status != .failed
            else { return }
            // Paused at the end with no end handled: the notification and
            // the clock fallback both missed it.
            let itemDuration = item.duration.seconds
            if itemDuration.isFinite, itemDuration > 0,
               self.player.currentTime().seconds >= itemDuration - 0.25 {
                self.currentItemEnded()
                return
            }
            self.log.info("player paused behind our back, marking paused")
            self.handleInterruptionBegan()
        }
    }

    private func watchForStall(_ status: AVPlayer.TimeControlStatus) {
        stallWatchdog?.cancel()
        stallWatchdog = nil
        if status == .playing { stallRebuilds = 0 }
        guard status == .waitingToPlayAtSpecifiedRate, !currentItemIsLocal else { return }
        let item = player.currentItem
        let buffered = item.map(Self.bufferedSeconds) ?? 0
        stallWatchdog = Task { [weak self] in
            guard let limit = self?.streamStallLimit else { return }
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, self.isPlaying, !self.playerIsRunning,
                  let item, self.player.currentItem === item
            else { return }
            // Bytes still arriving is a slow link, not a dead address: a
            // big file over cellular can take longer than this to start.
            // Watch another round rather than restart the fetch.
            if Self.bufferedSeconds(item) > buffered {
                self.log.info("still buffering in waiting, watching on")
                self.watchForStall(status)
                return
            }
            self.log.error("stream stalled in waiting, asking for rediscovery")
            self.recoverConnection(for: item, stalled: true)
        }
    }

    /// How much of the item is buffered, summed over its ranges; growth
    /// between two looks is the sign the address is still answering.
    private static func bufferedSeconds(_ item: AVPlayerItem) -> Double {
        item.loadedTimeRanges.reduce(0) { $0 + $1.timeRangeValue.duration.seconds }
    }

    /// After a seek close to the end of a track, AVPlayer was observed to keep
    /// running the clock past the item's duration at rate 1 without ever
    /// posting `AVPlayerItemDidPlayToEndTime`. Treat the clock as the source
    /// of truth once it passes the end.
    private func finishIfRunPastEnd() {
        guard isPlaying, !itemEndHandled,
              let itemDuration = player.currentItem?.duration.seconds,
              itemDuration.isFinite, itemDuration > 0,
              currentTime >= itemDuration - 0.25
        else { return }
        currentItemEnded()
    }

    private func observeItemEnd() {
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            // Only the item in the player: by the time this hop lands a
            // skip may have replaced the one that ended and reset
            // `itemEndHandled`, and its end would advance the queue again.
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.currentItemEnded()
            }
        }
        // An HLS item reports segment failures (404s, timeouts, bandwidth)
        // here and nowhere else: the status stays readyToPlay while it
        // retries, so this is the only record of what stalled a transcoded
        // track. The URI never carries the token; the master URL does, and
        // is logged only by path.
        errorLogObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.newErrorLogEntryNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard let self, let event = await item.errorLog?.events.last else { return }
                let uri = event.uri.flatMap(URL.init(string:))?.path ?? event.uri ?? "?"
                self.log.error("item error log: \(event.errorStatusCode) \(event.errorDomain, privacy: .public) \(event.errorComment ?? "", privacy: .public) uri=\(uri, privacy: .public)")
            }
        }
    }

    /// iOS stops the player and deactivates the session behind our back when
    /// something else takes the audio (Siri, a call, a car's voice assistant)
    /// and tells no one but this notification. Without tracking it
    /// `isPlaying` stays true over silence, the lock screen keeps saying
    /// "playing", and the first play/pause press "pauses" a stopped player,
    /// so it takes two presses to get sound back. Nor does anything resume
    /// when the interruption ends unless we do it here.
    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                as? AVAudioSession.DeactivationContext
            guard context?.source == .system else { return }
            Task { @MainActor in self?.handleInterruptionBegan() }
        }

        resumptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
                as? AVAudioSession.ResumptionContext
            guard let recommendation = context?.recommendation else { return }
            Task { @MainActor in self?.handleInterruptionEnded(recommendation) }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
            else { return }
            Task { @MainActor in self?.handleRouteChange(reason) }
        }

        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rebuildPlayer() }
        }

        // Swiped away while playing. UIKit posts this on the main thread
        // and the process exits when the handler returns, so there is no
        // hopping to the actor: the work has to finish inside the call.
        terminationObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reportStopBeforeExit()
                self?.saveQueue(waiting: true)
            }
        }

        // Where the process is likeliest to be ended without a word: the
        // queue and how far into the track, written down on the way out.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveQueue() }
        }
    }

    /// The one report that is waited for, briefly: without it the server
    /// shows the session as playing, and keeps its transcode alive, until
    /// it times the client out. Detached, since the main thread is the one
    /// blocked.
    private func reportStopBeforeExit() {
        guard let track = currentTrack, !track.isAppleMusic, let library, library.isConnected, !hasEnded else { return }
        let time = currentTime, session = sessionIdentifier
        let sent = DispatchSemaphore(value: 0)
        Task.detached {
            try? await library.reportTimeline(track, state: .stopped, time: time, sessionIdentifier: session)
            sent.signal()
        }
        _ = sent.wait(timeout: .now() + 1)
    }

    /// The media server died and came back. Every AVFoundation object made
    /// before it is dead, the player included: `play()` does nothing and no
    /// item fails. The session's category is gone with it. Start over with
    /// a fresh player on the same track, where it was.
    private func rebuildPlayer() {
        log.error("media services were reset, rebuilding the player")
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        timeControlObserver?.invalidate()
        itemStatusObserver?.invalidate()
        player = AVPlayer()
        player.actionAtItemEnd = .pause
        playerIsRunning = false
        observeTime()
        observeTimeControl()
        guard currentTrack != nil, !hasEnded else { return }
        activateSession()
        loadCurrentItem(autoPlay: isPlaying, startAt: currentTime)
    }

    private func handleInterruptionBegan() {
        if appleMusic.isActive {
            // SPIKE: does MusicKit starting take our session away? Logged,
            // and ignored so its playback isn't marked paused.
            appleMusic.log.notice("our audio session went inactive while MusicKit plays (isPlaying=\(self.isPlaying))")
            return
        }
        guard isPlaying else { return }
        // The player is already stopped; reflect it without touching it.
        resumeAfterInterruption = true
        pausedAt = Date()
        isPlaying = false
        updateNowPlayingPlaybackState()
        reportTimeline(.paused)
    }

    private func handleInterruptionEnded(_ recommendation: AVAudioSession.ResumptionRecommendation) {
        guard resumeAfterInterruption else { return }
        resumeAfterInterruption = false
        // No hint to resume means the other audio took over for good
        // (a phone call answered, say). Stay paused rather than barge in.
        guard recommendation == .shouldResume else { return }
        resume()
    }

    /// Unplugging from the car or pulling headphones out: the system pauses
    /// the player and the platform convention is to stay paused.
    private func handleRouteChange(_ reason: AVAudioSession.RouteChangeReason) {
        guard reason == .oldDeviceUnavailable else { return }
        // Even when an interruption already marked us paused: unplugging
        // while the car's assistant talks must not resume on the phone's
        // speaker once it finishes.
        resumeAfterInterruption = false
        guard isPlaying else { return }
        pause()
    }

    // MARK: - Apple Music (SPIKE, COL-117)

    /// Hands the audio to MusicKit: AVPlayer empties so its own watchers
    /// (stall, silent pause, end of item) have nothing to look at.
    private func loadAppleMusic(_ track: PlexTrack, autoPlay: Bool, startAt: Double) {
        appleMusic.log.notice("handoff → MusicKit (from \(self.player.currentItem == nil ? "nothing" : "AVPlayer", privacy: .public))")
        carNeedsTelling = !appleMusic.isActive
        reclaim?.cancel()
        tookSessionFirst = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        stallWatchdog?.cancel()
        silentPauseCheck?.cancel()
        currentItemIsLocal = false
        currentItemIsTranscode = false
        itemLoadRetries = 0
        stallRebuilds = 0
        resumeOnReconnect = false
        itemBaseURL = nil
        currentTime = startAt
        duration = track.durationSeconds ?? 0
        hasEnded = false
        itemEndHandled = false
        playerIsRunning = false
        pausedAt = autoPlay ? nil : Date()
        if autoPlay { isPlaying = true }
        appleMusic.load(track, autoPlay: autoPlay, startAt: startAt)
        updateNowPlayingInfo(for: track)
        prefetch()
    }

    /// SPIKE: handing back to a Plex track with the app in front, the
    /// session is made exclusive before the item loads. Going exclusive
    /// under an `AVPlayer` already playing (`reclaimExclusiveSession`)
    /// kept the car on the song, paused, for the half second it waited,
    /// and the audio daemon set our player's `IsPlayingOutput` to NO 54
    /// to 179ms after the change, at all seven handoffs (12-23), which
    /// may be the pause heard there.
    /// In the background iOS refuses this, without throwing, and the
    /// track never plays (3a): `AVPlayer` left paused is taken as that.
    private func takeSessionFirst() {
        reclaim?.cancel()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            tookSessionFirst = true
            appleMusic.log.notice("session exclusive before the item loads (app in front)")
        } catch {
            appleMusic.log.notice("taking the session first threw (\(error, privacy: .public)), back to the mixable path")
            AppleMusicEngine.holdMixableSession(log: appleMusic.log)
            reclaimExclusiveSession()
            return
        }
        reclaim = Task {
            // Before `watchForSilentPause` marks the player paused at 1s.
            // A stream still loading is waiting, not paused.
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, !appleMusic.isActive, isPlaying, player.timeControlStatus == .paused else { return }
            appleMusic.log.notice("session first: AVPlayer paused 0.8s after the handoff, back to the mixable path")
            tookSessionFirst = false
            AppleMusicEngine.holdMixableSession(log: appleMusic.log)
            player.play()
            reclaimExclusiveSession()
        }
    }

    /// SPIKE: after a handoff back from MusicKit AVPlayer plays under the
    /// mixable session held while MusicKit played. Mixable, we are not the
    /// now-playing app and the lock screen stays MusicKit's, so the session
    /// is made exclusive again as soon as iOS allows: at once in the
    /// foreground; in the background, to be measured.
    private func reclaimExclusiveSession() {
        reclaim?.cancel()
        reclaim = Task {
            let session = AVAudioSession.sharedInstance()
            for attempt in 1...3 {
                // Measured: asked before AVPlayer had started, iOS refused
                // in the background ("can't stop others…") without the
                // call throwing, and the track never played. Asked 16ms
                // after it had started under the mixable session, the same
                // request interrupted MusicKit. So: audio first.
                let asked = ContinuousClock.now
                while player.timeControlStatus != .playing, ContinuousClock.now - asked < .seconds(20) {
                    try? await Task.sleep(for: .milliseconds(10))
                    guard !Task.isCancelled, !appleMusic.isActive else { return }
                }
                // 300ms until 12-23: the car sat on the song, paused, for
                // all of it with the Plex track already audible. 16ms
                // after the start was enough when this was measured.
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, !appleMusic.isActive else { return }
                guard player.timeControlStatus == .playing else {
                    appleMusic.log.notice("reclaim: AVPlayer never started under the mixable session (status \(self.player.timeControlStatus.rawValue))")
                    return
                }
                let waited = ContinuousClock.now - asked
                do {
                    try session.setCategory(.playback, mode: .default, options: [])
                    try session.setActive(true)
                } catch {
                    appleMusic.log.notice("reclaim attempt \(attempt) threw: \(error, privacy: .public)")
                }
                // The audio daemon made ours the now-playing app in the
                // millisecond of this ask (`NewInterruptionStyle`) and
                // mediaremoted followed 9 to 17ms later (12-23, seven
                // handoffs), and the car sat on MusicKit's paused player
                // for the 700ms below. Turning, it is told to look now,
                // and again once the audio is known to have held.
                if NowPlayingPublisher.bounceStyle == .turn {
                    nowPlaying?.bounce("exclusive asked", after: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, !appleMusic.isActive else { return }
                if player.timeControlStatus == .playing {
                    appleMusic.log.notice("session exclusive again on attempt \(attempt), asked \(waited, privacy: .public) after the handoff, AVPlayer still playing")
                    // Ours is the active client again and reads playing:
                    // the car, still on MusicKit's player, is told to look.
                    nowPlaying?.bounce("exclusive again")
                    return
                }
                appleMusic.log.notice("reclaim attempt \(attempt) cost the audio (status \(self.player.timeControlStatus.rawValue)), back to mixable")
                try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try? session.setActive(true)
                if isPlaying { player.play() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func wireAppleMusic() {
        appleMusic.onTime = { [weak self] seconds in
            self?.currentTime = seconds
        }
        appleMusic.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .running(let running):
                playerIsRunning = running
                updateNowPlayingPlaybackState()
                // MusicKit's own player has just become the one making
                // sound, which is when the system moved to it.
                if running {
                    nowPlaying?.claim("MusicKit running")
                    // The active client followed this by 15ms at most on
                    // the phone (12-23) and 30ms on the 12-05 drive; the
                    // car is told to look after it. Turning, it was told
                    // already when the session was yielded and this is
                    // the second ask, which shows nothing with the car
                    // on MusicKit's player. A play after a pause asks
                    // too, in case the car left while it was paused.
                    if !carNeedsTelling {
                        carNeedsTelling = true
                    } else if NowPlayingPublisher.bounceStyle == .turn {
                        nowPlaying?.bounce("MusicKit running", after: .milliseconds(80))
                    } else {
                        nowPlaying?.bounce("MusicKit running", after: .milliseconds(300))
                    }
                }
            case .sessionYielded:
                // The election has just left our process, and MusicKit's
                // player is where it goes: 1 to 2ms later with its client
                // there already, or when the client registers, which
                // tells the car by itself. Told now, the car is on
                // MusicKit's player before it starts and draws its
                // playing as it happens; told at `running`, it drew the
                // play glyph for 0.15 to 0.2s after the song was audible.
                if carNeedsTelling, NowPlayingPublisher.bounceStyle == .turn {
                    nowPlaying?.bounce("session yielded", after: .milliseconds(60))
                }
            case .ended:
                appleMusic.log.notice("ended, advancing the queue")
                currentItemEnded()
            case .skippedNext:
                appleMusic.log.notice("next from MusicKit, advancing the queue")
                next()
            case .skippedPrevious:
                // MusicKit already judged it early enough in the song to
                // go back rather than restart, and sits on its padding
                // either way, so the entry is loaded afresh.
                appleMusic.log.notice("previous from MusicKit, going back in the queue")
                if queue.currentIndex > 0 { _ = queue.retreat() }
                loadCurrentItem(autoPlay: true)
            case .shuffleToggled:
                toggleShuffle()
            case .repeatCycled:
                cycleRepeat()
            case .pausedExternally:
                pausedAt = Date()
                isPlaying = false
                updateNowPlayingPlaybackState()
            case .resumedExternally:
                pausedAt = nil
                isPlaying = true
                updateNowPlayingPlaybackState()
            case .strayPlay:
                strayPlayPressed()
            case .failed(let error):
                appleMusic.log.error("entry failed (\(error, privacy: .public)), skipping")
                advance(wrapping: false)
            }
        }
    }

    /// SPIKE: MusicKit started playing after the queue had left it, and
    /// the engine has paused it again (`AppleMusicEngine.guardsStrayPlay`).
    /// It is the play button of a screen still on MusicKit's player, the
    /// car's Now Playing, so it is taken as a press on our transport. As a
    /// toggle: MusicKit's player reads paused on that screen whatever we
    /// are doing, so play is all it ever sends.
    private func strayPlayPressed() {
        guard currentTrack != nil, !appleMusic.isActive else { return }
        // MusicKit's session interrupts ours before its player starts
        // (0.8s before, in the car), so by now the interruption may have
        // marked us paused, and only its pending resume says we were
        // playing when the button was pressed.
        let wasPlaying = isPlaying || resumeAfterInterruption
        appleMusic.log.notice("guard: taken as play/pause on our player (isPlaying=\(self.isPlaying), interrupted=\(self.resumeAfterInterruption), AVPlayer status \(self.player.timeControlStatus.rawValue)) → \(wasPlaying ? "pause" : "play", privacy: .public)")
        if wasPlaying {
            pause()
        } else {
            resume(afterMusicKit: true)
        }
    }

    private func remote(_ name: String) {
        appleMusic.log.notice("remote command \(name, privacy: .public) (MusicKit active=\(self.appleMusic.isActive))")
    }

    // MARK: - Lock screen

    private func configureRemoteCommands() {
        if let nowPlaying {
            nowPlaying.start()
            nowPlaying.claim("queue started")
            return
        }
        guard !commandsConfigured else { return }
        commandsConfigured = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remote("play"); self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remote("pause"); self?.pause() }
            return .success
        }
        // Some head units and AirPlay receivers send stop, not pause.
        center.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remote("pause"); self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remote("toggle"); self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remote("next"); self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remote("previous"); self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.remote("seek"); self?.seek(to: event.positionTime) }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                guard let self, self.isShuffled != (event.shuffleType != .off) else { return }
                self.toggleShuffle()
            }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                guard let self else { return }
                // Through `setRepeat`, so the prefetch window follows.
                switch event.repeatType {
                case .off: self.setRepeat(.off)
                case .one: self.setRepeat(.one)
                case .all: self.setRepeat(.all)
                @unknown default: break
                }
            }
            return .success
        }
        updateNowPlayingModes()
    }

    /// Off while there is no queue (emptied, signed out): every handler
    /// answers `.success` without looking, which with nothing to play told
    /// a head unit its press had worked.
    private func setRemoteCommandsEnabled(_ enabled: Bool) {
        if let nowPlaying {
            nowPlaying.commandsEnabled = enabled
            return
        }
        guard commandsConfigured else { return }
        let center = MPRemoteCommandCenter.shared()
        let commands: [MPRemoteCommand] = [
            center.playCommand, center.pauseCommand, center.stopCommand,
            center.togglePlayPauseCommand, center.nextTrackCommand,
            center.previousTrackCommand, center.changePlaybackPositionCommand,
            center.changeShuffleModeCommand, center.changeRepeatModeCommand,
        ]
        for command in commands { command.isEnabled = enabled }
    }

    /// Mirrors shuffle and repeat onto the lock-screen buttons.
    private func updateNowPlayingModes() {
        if let nowPlaying {
            nowPlaying.setModes(shuffled: isShuffled, repeatMode: repeatMode)
            return
        }
        let center = MPRemoteCommandCenter.shared()
        center.changeShuffleModeCommand.currentShuffleType = isShuffled ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = switch repeatMode {
        case .off: .off
        case .one: .one
        case .all: .all
        }
    }

    /// SPIKE: with the session there is nothing to clear by hand; the
    /// session going is what tells the system.
    private func clearNowPlaying() {
        if let nowPlaying {
            nowPlaying.stop()
        } else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    private func updateNowPlayingInfo(for track: PlexTrack) {
        // SPIKE: one session for both engines, so an Apple Music song is
        // published like any other and the "we write" toggle is moot.
        if let nowPlaying {
            nowPlaying.show(
                track,
                artworkURL: library?.artworkURL(track.thumb, size: 900),
                running: playerIsRunning, wanted: isPlaying, elapsed: currentTime
            )
            return
        }
        guard !leavesNowPlayingToMusicKit else {
            // Ours would be the last Plex track's, and while our player
            // has info the car's Now Playing reads it and not MusicKit's.
            if MPNowPlayingInfoCenter.default().nowPlayingInfo != nil {
                appleMusic.log.notice("clearing our now-playing info, MusicKit's stands")
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            }
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.grandparentTitle ?? "",
            MPMediaItemPropertyAlbumTitle: track.parentTitle ?? "",
            MPNowPlayingInfoPropertyPlaybackRate: playerIsRunning ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let duration = track.durationSeconds {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        loadArtwork(for: track)
    }

    private func loadArtwork(for track: PlexTrack) {
        // An Apple Music cover is its own URL, which the library hands back.
        guard let url = library?.artworkURL(track.thumb, size: 900) else { return }
        let ratingKey = track.ratingKey

        Task {
            // Same URL the album and Now Playing views use, so this is
            // normally a cache hit.
            guard let image = await ImageLoader.shared.image(for: url) else { return }

            // Detached so the request handler below is built outside the main
            // actor. MediaPlayer invokes that handler on its own serial queue,
            // and a closure formed in a main-actor context traps the isolation
            // check when it does.
            Task.detached {
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                await MainActor.run { [weak self] in
                    // The queue may have moved on while this was in flight.
                    guard let self, self.currentTrack?.ratingKey == ratingKey else { return }
                    var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                    info[MPMediaItemPropertyArtwork] = artwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
                }
            }
        }
    }

    /// Called on every change of rate or position (play, pause, seek, stall,
    /// track change), never on the clock tick. The player's own time rather
    /// than `currentTime`, which can be most of a tick behind.
    private func updateNowPlayingPlaybackState() {
        let playerTime = appleMusic.isActive ? appleMusic.currentTime : player.currentTime().seconds
        if let nowPlaying {
            nowPlaying.update(
                running: playerIsRunning, wanted: isPlaying,
                elapsed: playerTime.isFinite ? playerTime : currentTime
            )
            return
        }
        guard !leavesNowPlayingToMusicKit else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = playerTime.isFinite ? playerTime : currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = playerIsRunning ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

private extension AVPlayer.TimeControlStatus {
    var label: String {
        switch self {
        case .paused: "paused"
        case .waitingToPlayAtSpecifiedRate: "waiting"
        case .playing: "playing"
        @unknown default: "unknown"
        }
    }
}
