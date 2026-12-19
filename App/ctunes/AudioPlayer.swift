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
/// The one exception is the gapless handover (`armNextIfDue`,
/// `notes/gapless.md`): near the end of a track whose successor is a file
/// on disk, that file is queued behind it and the player runs on into it
/// with no pause, after which the cursor is moved to match. The index
/// bookkeeping itself lives in `PlayQueue` so it is tested natively on macOS.
@MainActor
@Observable
final class AudioPlayer {
    private(set) var queue = PlayQueue<PlexTrack>() {
        didSet {
            scheduleQueueSave()
            disarmIfStale()
        }
    }
    /// Whether playback is wanted: what the transport buttons show. The
    /// player can lag behind it while a track buffers or a Bluetooth route
    /// comes up, which is what `playerIsRunning` tracks.
    private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { watchProgress() } }
    }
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
    /// The entries Autoplay appended (`Autoplay.swift`), by entry id: Up
    /// Next draws its divider before the first, and switching Autoplay
    /// off takes back the ones not yet played.
    private(set) var autoplayEntries: Set<Int> = []
    /// Counts the queues started, so a batch Autoplay fetched for one
    /// never lands on the next.
    private(set) var queueSerial = 0
    /// When the queue last ran out, for a batch that arrives just after.
    @ObservationIgnored private var endedAt: Date?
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
    /// Reorders the shuffle the Now Playing toggle makes: handed the
    /// tracks, the playing one first, it answers with their indices in
    /// the order to play them. The runtime sets it to the model's
    /// `seamOrder`, since the player knows nothing of the analysis.
    @ObservationIgnored var shuffleRefinement: (([PlexTrack]) -> [Int])?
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

    /// Replaced only by `rebuildPlayer`, after a media services reset. A
    /// queue player only for the gapless handover: it holds the current
    /// item and, near its end, at most the one after.
    @ObservationIgnored private nonisolated(unsafe) var player = AVQueuePlayer()
    /// The item this class made current, by `loadItem` or a handover. Ends,
    /// failures and clock ticks are checked against it, not
    /// `player.currentItem`, which runs on into the armed item a moment
    /// before the handover is recorded.
    @ObservationIgnored private var playingItem: AVPlayerItem?
    /// The next entry's file, queued behind the current item so the player
    /// plays into it with no gap. Only ever the entry a natural end would
    /// move to: any change to the queue or the repeat mode that makes it
    /// another takes the item back out (`disarmIfStale`).
    private struct Armed {
        let entry: Int
        let item: AVPlayerItem
        let url: URL
    }
    @ObservationIgnored private var armed: Armed?
    @ObservationIgnored private nonisolated(unsafe) var armedStatusObserver: NSKeyValueObservation?
    /// How long before the end the next file is queued. Early enough to be
    /// loaded and prerolled, late enough that a file the window fetched
    /// during the track is there to find.
    private let armLead: Double = 20
    /// And how close to the end is too late to queue it.
    private let armFloor: Double = 1
    /// Watches a queued handover happen, and the item it lands on start.
    @ObservationIgnored private var handoverWatch: Task<Void, Never>?
    /// The entry whose file failed to load when it was queued, so it
    /// isn't queued again on the next tick (`armNextIfDue`).
    @ObservationIgnored private var unqueueable: Int?
    /// Looks at the clock while playback is wanted (`watchProgress`), and
    /// how many times running it has stepped in with nothing moving since.
    @ObservationIgnored private var progressWatch: Task<Void, Never>?
    @ObservationIgnored private var progressRecoveries = 0
    /// Counts seeks, so one overtaken by the next doesn't report its
    /// position when it is called off.
    @ObservationIgnored private var seekSerial = 0
    /// A seek this close to the end is the end (`seek`).
    private let endZone: Double = 0.5
    /// Set by a seek that lands inside the last `seekRunway` seconds: the
    /// track then ends by hand, as every track did before the handover.
    /// The player moving on by itself straight after a seek to the end of
    /// an item is what the phone has been heard to get wrong, and nobody
    /// hears a tenth of a second after scrubbing to a track's last notes.
    @ObservationIgnored private var endsByHand = false
    private let seekRunway: Double = 5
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

    /// The same for one track: a file the player can't read is never
    /// asked for as the original (`transcodeOnly`). Not part of the
    /// setting, so the lock doesn't reach it.
    private func quality(for track: PlexTrack) -> StreamQuality {
        let asked = effectiveStreamQuality
        return asked == .original && isTranscodeOnly(track) ? Self.fallbackQuality : asked
    }

    /// What the current item's transcode was asked for at, for the log:
    /// the setting's cap, or the fallback's for a file that needed one.
    private var transcodeBitrate: Int {
        effectiveStreamQuality.bitrate ?? Self.fallbackQuality.bitrate ?? 0
    }

    private func isTranscodeOnly(_ track: PlexTrack) -> Bool {
        guard let library, let path = track.part?.cachePath(server: library.serverIdentifier) else { return false }
        return transcodeOnly.contains(path)
    }

    private func markTranscodeOnly(_ track: PlexTrack) {
        guard let library, let path = track.part?.cachePath(server: library.serverIdentifier) else { return }
        transcodeOnly.insert(path)
    }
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
    /// Set when the current entry has failed in a way no network explains:
    /// its file on disk wouldn't load, or the stream arrived and couldn't
    /// be read. Such a track is never a reason to ask where the server
    /// is. Asked twice inside the probe's throttle the app goes offline,
    /// and one file the player can't read (an M4A named `.mp3` under an
    /// ID3 tag) did that every time it came up: ten seconds of silence
    /// under a playing button, then every track not on disk skipped.
    private var unreadable = false
    /// The last thing to try for the current entry: its original file,
    /// fetched whole and played from disk (`playFromFile`). Once an entry.
    private enum FileFallback { case untried, fetching, tried }
    private var fileFallback = FileFallback.untried
    /// The server couldn't transcode the current entry, so a file of it
    /// that won't play has no stream to go back to.
    private var transcodeRefused = false
    /// The item whose error log last carried an HTTP status: the server
    /// answering, and saying no, for a piece of the stream.
    @ObservationIgnored private weak var refusedItem: AVPlayerItem?
    /// Whether the current item has played at all. A transcode that
    /// stalls on refusals after playing lost its session and wants a new
    /// one; one that never played is one the server can't make.
    private var itemHasPlayed = false
    /// Where the last seek landed, and until when a tick far from it is
    /// one cut before it landed.
    private var settling: (target: Double, until: ContinuousClock.Instant)?
    /// Callers waiting to hear their seek has landed. A seek another
    /// overtook hasn't: the player calls it finished at once, with the
    /// head still where it was, and the scrubber let its thumb go on
    /// that and showed the old position until the later seek came in.
    /// They all hear from the last one.
    @ObservationIgnored private var seekWaiters: [@MainActor () -> Void] = []
    /// Parts whose file this device can't play and the server can: a
    /// library somebody keeps at home has files named for one format and
    /// holding another, and codecs the phone never had. Each streams
    /// through the server's transcoder from then on (`quality(for:)`) and
    /// is left out of the prefetch window. By `cachePath`, which carries
    /// the file's date, so one mended on the server is the original
    /// again; kept across launches, and forgotten at sign-out.
    private var transcodeOnly: Set<String> = Set(UserDefaults.standard.stringArray(forKey: AudioPlayer.transcodeOnlyKey) ?? []) {
        didSet { UserDefaults.standard.set(transcodeOnly.sorted(), forKey: Self.transcodeOnlyKey) }
    }
    private static let transcodeOnlyKey = "transcodeOnlyParts"
    /// What such a part is asked for at when the setting is the original.
    private static let fallbackQuality = StreamQuality.kbps320
    private var commandsConfigured = false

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
        armedStatusObserver?.invalidate()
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
        autoplayEntries = []
        queueSerial += 1
        queue = PlayQueue(tracks, startingAt: index)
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
        guard currentTrack != nil else { return }
        resumeAfterInterruption = false
        resumeOnReconnect = false
        // Nothing left to resume: a lock-screen play after the end starts over.
        if hasEnded {
            restart()
            return
        }
        activateSession()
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
        isPlaying = false
        updateNowPlayingPlaybackState()
        hasEnded = true
        endedAt = .now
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
            seek(to: 0)
            player.play()
            reportTimeline(.playing)
            return
        }
        advance(wrapping: repeatMode == .all)
    }

    // MARK: - Modes

    /// A shuffle is of the listener's own queue: what Autoplay appended
    /// goes first, and it fills again behind the new order.
    func toggleShuffle() {
        dropAutoplay()
        if queue.isShuffled {
            queue.unshuffle()
        } else {
            queue.shuffle(groupedBy: PlexTrack.shuffleGrouping, refining: shuffleRefinement)
        }
        updateNowPlayingModes()
        prefetch()
    }

    func cycleRepeat() {
        setRepeat(repeatMode.next)
    }

    /// Siri's "repeat" sets a mode outright rather than cycling.
    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        disarmIfStale()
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
    ///
    /// A seek belongs to the track that was playing when it was asked
    /// for, and is made on that item, never on whatever the player holds
    /// by then: the player runs on into a queued file a moment before the
    /// handover is recorded, and a seek sent to the player in that moment
    /// landed on the next track, past its end when that one was shorter.
    /// Nor does a seek that lands after its track has gone report its
    /// position, which put the last track's time on the new one, where
    /// any reload started it.
    func seek(to seconds: Double, landed: (@MainActor () -> Void)? = nil) {
        // The player is already on the queued file: the track this seek
        // was for is over. Record that; the seek goes with the track.
        if let armed, player.currentItem === armed.item {
            log.notice("seek dropped, the player has moved on to the queued file")
            handOver(to: armed)
            landed?()
            return
        }
        guard let item = playingItem else {
            // Nothing loaded (a restored queue, an entry waiting for its
            // server): this is where the load will start.
            currentTime = max(0, seconds)
            scheduleQueueSave()
            landed?()
            return
        }
        // Into the last moments is the end of the track, taken by hand:
        // whether the player announces the end of an item it was seeked
        // to the end of has never been reliable, and nothing else would.
        // Paused, the head stops just short and the end waits for play.
        let length = item.duration.seconds
        let end = length.isFinite && length > 0 ? length : duration
        let atEnd = end > endZone && seconds >= end - endZone
        if atEnd, isPlaying, !hasEnded {
            log.info("seek to the end of the track, moving on")
            itemEndHandled = false
            currentItemEnded()
            landed?()
            return
        }
        let target = atEnd ? end - endZone : max(0, seconds)
        // Moving the head is a fresh run at the end of the item, and at
        // the handover: the queued file comes out, and goes back in on a
        // tick with the item playing where it was put.
        itemEndHandled = false
        disarm()
        endsByHand = end > 0 && end - target < seekRunway
        seekSerial += 1
        let serial = seekSerial
        log.info("seek to \(target, format: .fixed(precision: 1))s")
        if let landed { seekWaiters.append(landed) }
        item.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekSerial == serial else { return }
                let waiters = self.seekWaiters
                self.seekWaiters = []
                defer { waiters.forEach { $0() } }
                guard self.playingItem === item else { return }
                self.currentTime = target
                self.settling = (target, .now + .seconds(1))
                self.updateNowPlayingPlaybackState()
                self.scheduleQueueSave()
            }
        }
    }

    // MARK: - Queue

    func playNext(_ tracks: [PlexTrack], library: any LibrarySource) {
        enqueue(tracks, library: library) { $0.playNext(tracks) }
    }

    /// The listener's addition belongs before anything Autoplay
    /// appended, so that goes, and the refill is seeded by the addition.
    func addToQueue(_ tracks: [PlexTrack], library: any LibrarySource) {
        dropAutoplay()
        enqueue(tracks, library: library) { $0.append(tracks) }
    }

    /// Autoplay's batch, at the end of the queue it was fetched for. A
    /// queue that ran out while the batch was being fetched plays on
    /// into it; one that ended a while ago moves to it and waits.
    func appendAutoplay(_ tracks: [PlexTrack], serial: Int) {
        guard serial == queueSerial, !queue.isEmpty, !tracks.isEmpty else { return }
        let known = Set(queue.entries.map(\.id))
        queue.append(tracks)
        autoplayEntries.formUnion(queue.entries.map(\.id).filter { !known.contains($0) })
        log.notice("autoplay appended \(tracks.count), \(self.queue.upcoming.count) up next")
        guard hasEnded else {
            prefetch()
            return
        }
        let recent = endedAt.map { Date.now.timeIntervalSince($0) < 30 } ?? false
        if queue.advance() { loadCurrentItem(autoPlay: recent) }
    }

    /// Takes back what Autoplay appended and hasn't played.
    func dropAutoplay() {
        let doomed = Set(queue.upcoming.map(\.id)).intersection(autoplayEntries)
        guard !doomed.isEmpty else { return }
        for id in doomed {
            if let index = queue.index(of: id) { queue.remove(at: index) }
        }
        autoplayEntries.subtract(doomed)
        prefetch()
    }

    /// A drag in Up Next, in the list's terms (`PlayQueue.moveUpcoming`).
    /// What the listener placed is theirs, and so is everything ahead of
    /// it: Autoplay's part of the queue starts after the last track they
    /// put down.
    func moveUpcoming(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let before = queue.upcoming.map(\.id)
        queue.moveUpcoming(fromOffsets: offsets, toOffset: destination)
        let after = queue.upcoming.map(\.id)
        guard after != before else { return }
        let moved = Set(offsets.map { before[$0] })
        if let last = after.lastIndex(where: moved.contains) { autoplayEntries.subtract(after[...last]) }
        prefetch()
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
            emptyPlayer()
            pause()
            hasEnded = false
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
        autoplayEntries = snapshot.autoplayedEntries
        queueSerial += 1
        queue = restored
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
        autoplayEntries = []
        queueSerial += 1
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
                                     savedAt: isRestored ? (restoredSavedAt ?? .now) : .now,
                                     autoplayed: autoplayEntries)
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
        guard let library else { return }
        var tracks = Array(queue.upcoming.prefix(prefetchDepth).map(\.item))
        if repeatMode == .all, tracks.count < prefetchDepth {
            tracks += queue.entries.prefix(prefetchDepth - tracks.count).map(\.item)
        }
        if let currentTrack { tracks.append(currentTrack) }
        // Offline there are no sources; an empty window is fine, since
        // `retain` leaves pins alone. At the streaming quality: a copy as
        // good as the stream, never an original behind a cap.
        // A file the player can't read is not fetched again; it streams
        // through the transcoder when its turn comes (`transcodeOnly`).
        let quality = effectiveStreamQuality
        let sources = tracks.filter { !isTranscodeOnly($0) }
            .compactMap { library.trackSource(for: $0, quality: quality) }
        Task { await cache.retain(window: sources) }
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
        emptyPlayer()
        isPlaying = false
        hasEnded = false
        autoplayEntries = []
        queueSerial += 1
        queue = PlayQueue()
        library = nil
        transcodeOnly = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
            // The library's one answer: a file on disk as good as the
            // streaming quality asks (a pinned one as it is, and anything
            // on disk with no server), else the stream, else nothing.
            if let part = track.part {
                switch library.availability(of: track, quality: quality(for: track)) {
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
        currentItemIsLocal = local != nil
        currentItemIsTranscode = local == nil && quality(for: track).bitrate != nil
        if currentItemIsLocal {
            Task { await cache.touch(server: server, part: part) }
        }

        itemLoadRetries = 0
        stallRebuilds = 0
        unreadable = false
        fileFallback = .untried
        transcodeRefused = false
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
        library?.streamURL(for: track, quality: quality(for: track), sessionIdentifier: UUID().uuidString)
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
            : currentItemIsTranscode ? "stream(\(self.transcodeBitrate)k)" : "stream"
        log.info("load item \(source, privacy: .public) autoPlay=\(autoPlay) retry=\(self.itemLoadRetries)")
        let item = currentItemIsLocal ? Self.localItem(url: url) : AVPlayerItem(url: url)
        itemBaseURL = currentItemIsLocal ? nil : library?.serverURL
        observeStatus(of: item, url: url)
        if startAt > 0 {
            item.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), completionHandler: nil)
        }
        // `replaceCurrentItem` is asynchronous, and at rate 1 the outgoing
        // item keeps rendering until the swap lands. A new `start.m3u8`
        // makes the server tear down the client's previous transcode, so a
        // skipped HLS item played a truncated segment in that gap: a burst
        // of garbled audio before the next track. Stop the clock first.
        player.pause()
        // Before the swap: replacing the current item leaves a queued one
        // queued, to play after this one whatever the cursor says.
        disarm()
        player.replaceCurrentItem(with: item)
        playingItem = item
        unqueueable = nil
        endsByHand = false
        itemHasPlayed = false
        settling = nil
        // An item loaded paused starts its transcode session all the same,
        // and the server's idle clock with it.
        pausedAt = autoPlay ? nil : Date()
        if autoPlay {
            player.play()
            isPlaying = true
        }
    }

    /// An item for a file on disk. A FLAC is told its exact end: the
    /// player takes its length rounded up to a whole packet, and after any
    /// seek never notices the audio ending at all, running the clock on
    /// past it with no end announced and nothing queued behind it started
    /// (`FLACStreamInfo`). A streamed FLAC still has only the clock
    /// fallback, `finishIfRunPastEnd`.
    private static func localItem(url: URL) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        if url.pathExtension.lowercased() == "flac", let info = FLACStreamInfo(fileAt: url) {
            item.forwardPlaybackEndTime = CMTime(value: info.totalSamples, timescale: info.sampleRate)
        }
        return item
    }

    /// Watches the current item fail, whether `loadItem` built it or a
    /// handover made it current.
    private func observeStatus(of item: AVPlayerItem, url: URL) {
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
    }

    // MARK: - Gapless handover

    /// The entry a natural end of the current one moves to, when that is
    /// another entry: none under repeat-one, which plays the same item
    /// again, or at the end of a queue that doesn't wrap.
    private var entryAfterCurrent: PlayQueue<PlexTrack>.Entry? {
        switch repeatMode {
        case .one: nil
        case .off: queue.upcoming.first
        case .all: queue.upcoming.first ?? (queue.entries.count > 1 ? queue.entries.first : nil)
        }
    }

    /// Called on the clock's tick. Inside the last `armLead` seconds of a
    /// track whose successor is a file on disk, queues that file behind
    /// the current item and lets the player advance by itself: built and
    /// started only after the end, as `loadCurrentItem` does, the next
    /// track came in 90 to 135ms late even from disk, and by the player's
    /// clock a queued one starts on the sample the last one ended on. A
    /// successor that would stream is left to `loadCurrentItem`, with
    /// every retry and the stall watchdog that path has.
    private func armNextIfDue() {
        guard armed == nil, isPlaying, !hasEnded, let library,
              let item = playingItem, item.status == .readyToPlay,
              player.currentItem === item,
              // Running, and not in its last second: a file queued behind
              // an item that has already stopped at its end (a seek into
              // the last moments of an MP3, or a download landing right
              // then) is moved to by the player and left there paused.
              player.timeControlStatus == .playing,
              duration > 0, duration - currentTime <= armLead, duration - currentTime >= armFloor,
              !endsByHand, let entry = entryAfterCurrent, entry.id != unqueueable,
              case .local(let url) = library.availability(of: entry.item, quality: quality(for: entry.item))
        else { return }
        let next = Self.localItem(url: url)
        guard player.canInsert(next, after: item) else { return }
        player.insert(next, after: item)
        player.actionAtItemEnd = .advance
        armed = Armed(entry: entry.id, item: next, url: url)
        // A file that won't load is taken back out, so the end of this
        // track goes through `loadCurrentItem`, which evicts and streams.
        // And it stays out: queued again on the next tick it failed
        // again, twenty-five times a second, and each round held the
        // playing track back (its last second and a half took five).
        let entryID = entry.id
        armedStatusObserver = next.observe(\.status, options: [.new]) { [weak self] next, _ in
            guard next.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.armed?.item === next, self.playingItem !== next else { return }
                self.log.error("the queued next file failed to load, leaving it to the end of the track")
                self.unqueueable = entryID
                self.disarm()
                // Mended where it lies, it can be queued after all.
                guard await Task.detached(operation: { LeadingID3Tag.strip(fileAt: url) }).value,
                      self.unqueueable == entryID
                else { return }
                self.log.notice("the queued file had a tag in front of its audio, removed it")
                self.unqueueable = nil
            }
        }
        log.notice("queued the next file \(self.duration - self.currentTime, format: .fixed(precision: 1))s before the end")
        watchArmedEnd(of: item, next: next)
    }

    /// What the player says of itself, for the log when a handover goes
    /// wrong: the phone is where it has, and nothing else records it.
    private var playerState: String {
        let on = player.currentItem == nil ? "no item"
            : player.currentItem === playingItem ? "playing item"
            : player.currentItem === armed?.item ? "queued item" : "another item"
        let clock = String(format: "%.2f", player.currentTime().seconds)
        let length = String(format: "%.2f", playingItem?.duration.seconds ?? 0)
        return "status=\(player.timeControlStatus.label) rate=\(player.rate) on=\(on) clock=\(clock) of \(length) "
            + "waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "-") queued=\(player.items().count)"
    }

    /// The handover is the player's to make, and on a phone it has been
    /// heard not to: a blip, then silence, with no end announced and no
    /// tick to notice by. So once the track should be over, a handover
    /// still owed is made by hand. A seek back or a pause moves the end,
    /// and the wait with it.
    private func watchArmedEnd(of item: AVPlayerItem, next: AVPlayerItem) {
        handoverWatch?.cancel()
        handoverWatch = Task { [weak self] in
            while let self, !Task.isCancelled, self.armed?.item === next, self.playingItem === item {
                guard self.isPlaying else {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                let left = self.duration - self.player.currentTime().seconds
                let over = self.player.currentItem !== item || !left.isFinite || left <= 0.25
                    || (self.player.timeControlStatus == .paused && left <= self.armFloor)
                guard over else {
                    try? await Task.sleep(for: .seconds(max(left, 0.5) + 1))
                    continue
                }
                // Time for the end's own notification, and its wait.
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, let armed = self.armed, armed.item === next,
                      self.playingItem === item, self.isPlaying
                else { return }
                self.log.error("the handover never came, making it by hand: \(self.playerState, privacy: .public)")
                if self.player.currentItem === next {
                    self.handOver(to: armed)
                } else {
                    self.itemEndHandled = false
                    self.currentItemEnded()
                }
                return
            }
        }
    }

    /// And the other half: the item handed over to has to be running a
    /// moment later. One that isn't is loaded again the long way round,
    /// before the silent-pause check takes the player at its word.
    private func watchHandedOverStart(of item: AVPlayerItem) {
        let startedAt = player.currentTime().seconds
        handoverWatch?.cancel()
        handoverWatch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self, self.playingItem === item, self.isPlaying else { return }
            let moved = self.player.currentTime().seconds - startedAt
            guard self.player.currentItem !== item || self.player.timeControlStatus != .playing || !(moved > 0.2)
            else { return }
            self.log.error("the file handed over to isn't running, loading it again: \(self.playerState, privacy: .public)")
            self.loadCurrentItem(autoPlay: true)
        }
    }

    /// Takes the queued item back out, so the end of the current one
    /// pauses and comes through `currentItemEnded` again.
    private func disarm() {
        guard let armed else { return }
        self.armed = nil
        armedStatusObserver?.invalidate()
        armedStatusObserver = nil
        player.actionAtItemEnd = .pause
        player.remove(armed.item)
    }

    /// After anything that can change which entry follows the current one.
    private func disarmIfStale() {
        guard let armed, armed.entry != entryAfterCurrent?.id else { return }
        log.info("the next entry changed, taking the queued file back out")
        disarm()
    }

    /// Nothing in the player, the queued item included: replacing the
    /// current item with none would leave that one to play.
    private func emptyPlayer() {
        disarm()
        player.removeAllItems()
        playingItem = nil
    }

    /// The player has run on into the queued item: move the cursor and
    /// everything hanging off it to match, touching the player only to
    /// put its end-of-item action back.
    private func handOver(to armed: Armed) {
        self.armed = nil
        armedStatusObserver?.invalidate()
        armedStatusObserver = nil
        player.actionAtItemEnd = .pause
        guard queue.advance(wrapping: repeatMode == .all), queue.currentEntry?.id == armed.entry,
              let track = currentTrack
        else {
            // Never seen; the queue and the player disagree, so the queue wins.
            log.error("handed over to an entry the queue doesn't have next, reloading")
            loadCurrentItem(autoPlay: isPlaying)
            return
        }
        log.notice("handed over to the queued file with no gap")
        playingItem = armed.item
        observeStatus(of: armed.item, url: armed.url)
        currentItemIsLocal = true
        currentItemIsTranscode = false
        itemBaseURL = nil
        if isPlaying { pausedAt = nil }
        itemLoadRetries = 0
        stallRebuilds = 0
        unreadable = false
        fileFallback = .untried
        transcodeRefused = false
        unqueueable = nil
        endsByHand = false
        settling = nil
        resumeOnReconnect = false
        let playerTime = player.currentTime().seconds
        currentTime = playerTime.isFinite ? playerTime : 0
        duration = track.durationSeconds ?? 0
        hasEnded = false
        itemEndHandled = false
        if let part = track.part, let server = library?.serverIdentifier {
            Task { await cache.touch(server: server, part: part) }
        }
        updateNowPlayingInfo(for: track)
        reportTimeline(isPlaying ? .playing : .paused)
        prefetch()
        if armed.item.status == .failed { itemFailedToLoad(armed.item, url: armed.url) }
        // The queued file went in as the last one stopped at its end: the
        // player has moved on to it but not started it (measured), and
        // nothing else would, since no status changes from here.
        if isPlaying, player.timeControlStatus == .paused {
            log.error("the queued file was left paused at the handover, starting it")
            player.play()
        }
        if armed.item.status != .failed { watchHandedOverStart(of: armed.item) }
    }

    /// An item reached its end. One the player has already left for the
    /// queued item is the handover; otherwise the queue advances by hand.
    private func itemPlayedToEnd(_ item: AVPlayerItem, waited: Int = 0) {
        // Only the item this class made current: by the time this hop
        // lands a skip may have replaced the one that ended and reset
        // `itemEndHandled`, and its end would advance the queue again.
        guard item === playingItem else { return }
        guard let armed else {
            currentItemEnded()
            return
        }
        if player.currentItem === armed.item {
            handOver(to: armed)
            return
        }
        // The end is announced a moment before the player moves on
        // (measured: not yet when the notification posts, done one hop
        // later). Loading the entry by hand now would start it a second
        // time over the queued copy, so give the player half a second.
        guard waited < 10 else {
            log.error("the player never moved to the queued file, loading it by hand")
            currentItemEnded()
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            itemPlayedToEnd(item, waited: waited + 1)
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
        // A stale observer from an item that was already replaced, or the
        // stream given up on while its file is on the way.
        guard playingItem === item, fileFallback != .fetching else { return }
        // Every reload below starts at `currentTime`: zero for an item that
        // never loaded, and where it got to for one that died mid-track,
        // which used to start the track over.
        // A cached file that won't play is a bad file: drop it and stream,
        // with the stream's own retries still to come. Offline there is no
        // stream, so a bad pinned file evicts and the queue moves on.
        if currentItemIsLocal, let track = currentTrack, library != nil {
            // Unless it is the one bad file that can be mended where it
            // lies (`LeadingID3Tag`), which then plays as any other does.
            // Whatever the error: nothing on disk fails for the network.
            let original = TrackCache.quality(ofFile: url) == .original
            if original, !unreadable {
                unreadable = true
                Task {
                    let mended = await Task.detached { LeadingID3Tag.strip(fileAt: url) }.value
                    guard playingItem === item else { return }
                    guard mended else {
                        itemFailedToLoad(item, url: url)
                        return
                    }
                    log.notice("the cached file had a tag in front of its audio, removed it and loading it again")
                    loadItem(url: url, autoPlay: isPlaying, startAt: currentTime)
                }
                return
            }
            log.error("cached file failed to load, evicting and streaming")
            unreadable = true
            // The cache checked every byte in, so an original it holds
            // that can't be read is one the stream of it won't mend
            // either: the server transcodes it from now on, if it can.
            if original, Self.isContentError(item.error), !transcodeRefused {
                log.notice("the file can't be read here, asking the server to transcode it from now on")
                markTranscodeOnly(track)
            }
            currentItemIsLocal = false
            currentItemIsTranscode = quality(for: track).bitrate != nil
            Task { await cache.evict(fileAt: url) }
            // The file was what was left when the transcode couldn't be had.
            guard !(transcodeRefused && currentItemIsTranscode), let streamURL = remoteURL(for: track) else {
                log.error("nothing left to play this track from, skipping it")
                advance(wrapping: false)
                return
            }
            loadItem(url: streamURL, autoPlay: isPlaying, startAt: currentTime)
            return
        }
        // The original arrived and the player can't read it. Once could
        // be a bad transfer; again and it is the file, and no retry or
        // probe will mend it. The cache can mend the one kind that can be
        // (`LeadingID3Tag`), so the file is fetched whole and played from
        // disk; what happens to that copy says the rest.
        if !currentItemIsTranscode, Self.isContentError(item.error) {
            if unreadable {
                playFromFile(insteadOf: item)
                return
            }
            unreadable = true
        }
        // The server answered, and said no. For a transcode that is most
        // often a start it hadn't decided on: it lets one through for a
        // track, then turns the next away for three minutes ("session
        // lacking decision" in its log, a 400 here) unless it is asked
        // for the decision first. So ask, then try the same URL again;
        // and still refused, there is no transcode to be had.
        let refused = Self.serverRefused(item.error)
        if refused, currentItemIsTranscode {
            guard itemLoadRetries < maxItemLoadRetries, let decision = PlexLibrary.decisionURL(forStream: url) else {
                playFromFile(insteadOf: item)
                return
            }
            itemLoadRetries += 1
            Task {
                _ = try? await URLSession.shared.data(from: decision)
                guard playingItem === item else { return }
                loadItem(url: url, autoPlay: isPlaying, startAt: currentTime)
            }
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
        // answers, or go offline, before giving up on the track. Not
        // when the server answered: an address that says no is the right
        // address, and a second ask inside the probe's throttle takes
        // the whole app offline over one track.
        if connectionLost != nil, !recovering, !unreadable, !refused {
            log.error("stream failed \(self.itemLoadRetries) times, asking for rediscovery")
            recoverConnection(for: item, stalled: false)
            return
        }
        log.error("giving up on track after \(self.itemLoadRetries) retries, advancing")
        // The track is unplayable: move on rather than stall the queue. No
        // wrapping, so a server that is down doesn't cycle the queue forever.
        advance(wrapping: false)
    }

    /// The last thing to try for a track the server answers for and no
    /// stream of it plays: the original file, whole, from disk. A file is
    /// all there is of a track the server's transcoder dies on, which is
    /// every stream under a quality cap, and the cache mends on the way in
    /// the one kind of file the player can't open as it comes
    /// (`LeadingID3Tag`). The stream it replaces stays in the player,
    /// silent, until the file is here. Once an entry: with nothing to
    /// show for it the queue moves on.
    private func playFromFile(insteadOf item: AVPlayerItem) {
        if currentItemIsTranscode { transcodeRefused = true }
        guard fileFallback == .untried, let track = currentTrack,
              let source = library?.trackSource(for: track, quality: .original)
        else {
            log.error("nothing left to play this track from, skipping it")
            advance(wrapping: false)
            return
        }
        log.notice("no stream of this track plays, fetching its file to play from disk")
        fileFallback = .fetching
        stallWatchdog?.cancel()
        stallWatchdog = nil
        Task {
            let file = try? await cache.download(source)
            guard playingItem === item, fileFallback == .fetching else { return }
            fileFallback = .tried
            guard let file else {
                log.error("the file didn't come either, skipping the track")
                advance(wrapping: false)
                return
            }
            currentItemIsLocal = true
            currentItemIsTranscode = false
            itemLoadRetries = 0
            // A new thing to play, with its own first failure to have.
            unreadable = false
            loadItem(url: file, autoPlay: isPlaying, startAt: currentTime)
        }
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
        if case .local = library.availability(of: next, quality: quality(for: next)) { return true }
        return false
    }

    /// An entry with no file and no server to stream it from: the player
    /// empties, the header and the lock screen show the track, paused, and
    /// `adopt` loads it once a server answers. `resume` reloads it too, so
    /// a press of play tries again.
    private func waitForServer(on track: PlexTrack, startAt: Double) {
        log.notice("no file and no server for the current entry, waiting")
        emptyPlayer()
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

    /// A failure that is about what arrived, not whether it did: the
    /// player read the bytes and couldn't make audio of them, with no
    /// transport error anywhere underneath.
    private static func isContentError(_ error: Error?) -> Bool {
        var underlying = error
        while let current = underlying {
            if current is URLError { return false }
            underlying = (current as NSError).userInfo[NSUnderlyingErrorKey] as? Error
        }
        guard let error = error as NSError?, error.domain == AVFoundationErrorDomain else { return false }
        let codes: [AVError.Code] = [
            .failedToLoadMediaData, .fileFormatNotRecognized, .fileFailedToParse, .decodeFailed, .decoderNotFound,
            .formatUnsupported, .undecodableMediaData,
        ]
        return codes.contains { $0.rawValue == error.code }
    }

    /// Whether the server answered and refused: an HTTP status somewhere
    /// under the error, which the player reports as a `URLError` like any
    /// lost connection.
    private static func serverRefused(_ error: Error?) -> Bool {
        var underlying = error as NSError?
        while let current = underlying {
            if current.domain == "CoreMediaErrorDomain",
               (current.userInfo["NSDescription"] as? String ?? current.localizedDescription).contains("HTTP ") {
                return true
            }
            underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // MARK: - Timeline

    /// Fire and forget: a slow server must never stall playback, and a lost
    /// report just means the next one carries the update.
    private func reportTimeline(_ state: PlaybackState) {
        guard let track = currentTrack, let library else { return }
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
                // The queued item ticking is the handover, should its
                // predecessor's end never have been announced.
                if let armed = self.armed, armed.item === item { self.handOver(to: armed) }
                guard item === self.playingItem else { return }
                // A tick cut before a seek landed gets here after it: the
                // tick hops twice to the seek's once. It carries the time
                // the head left, and put the scrubber's thumb back there
                // until the next tick.
                if let settling = self.settling {
                    if abs(seconds - settling.target) > 2, ContinuousClock.now < settling.until { return }
                    self.settling = nil
                }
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
                self.armNextIfDue()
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
                self.playerIsRunning = status == .playing
                self.updateNowPlayingPlaybackState()
                self.watchForStall(status)
                self.watchForSilentPause(status)
            }
        }
    }

    /// Playback that is wanted has to be happening. Every other watch in
    /// here waits on a sign from the player (a status, a notification, a
    /// tick), and playback has been lost in the states that give none: no
    /// item in the player, an item the queue isn't on, a file on disk
    /// left waiting, a clock stopped at the end of an item with no end
    /// announced. Each was a playing button over silence until something
    /// was pressed. So while `isPlaying` holds this looks at the clock
    /// itself, and when it has stood still it logs what the player says
    /// of itself and puts the entry back: its end taken if that is where
    /// it stopped, else loaded again where it was. Twice with nothing
    /// moving in between, and the button is put right instead. A clock
    /// that has run on past the end of its item counts as stopped.
    ///
    /// Not its business: a stream that is buffering (`watchForStall`), a
    /// failed item (its retries), a search for the server. A file left
    /// waiting gets longer than the rest, since a route that is slow to
    /// come up (AirPlay) looks the same from here.
    private func watchProgress() {
        progressWatch?.cancel()
        progressWatch = nil
        progressRecoveries = 0
        guard isPlaying else { return }
        progressWatch = Task { [weak self] in
            var seen: (playing: AVPlayerItem?, current: AVPlayerItem?, clock: Double)?
            var still = 0
            while true {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.isPlaying else { return }
                let playing = self.playingItem
                let current = self.player.currentItem
                let clock = self.player.currentTime().seconds
                let last = seen
                seen = (playing, current, clock)
                // A different picture from the last look is a track
                // change or a handover going through, not a stop.
                guard let last, last.playing === playing, last.current === current else {
                    still = 0
                    continue
                }
                let onItem = current != nil && current === playing
                // A clock that has run on past the end of its item is
                // no better than one that stopped there.
                let length = playing?.duration.seconds ?? .nan
                let pastEnd = onItem && length.isFinite && length > 0 && clock > length + 1
                if onItem, !pastEnd, abs(clock - last.clock) > 0.25 {
                    still = 0
                    self.progressRecoveries = 0
                    continue
                }
                let waiting = onItem && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                guard !self.hasEnded, !self.recovering, self.fileFallback != .fetching,
                      playing?.status != .failed, !(waiting && !self.currentItemIsLocal)
                else {
                    still = 0
                    continue
                }
                still += 1
                // The wrong item on two looks running needs no third.
                guard pastEnd || still >= (!onItem ? 1 : waiting ? 5 : 2) else { continue }
                still = 0
                self.recoverProgress()
            }
        }
    }

    private func recoverProgress() {
        log.error("playing, and the clock isn't where it should be: \(self.playerState, privacy: .public)")
        // The player moved on by itself and nothing recorded it.
        if let armed, player.currentItem === armed.item {
            handOver(to: armed)
            return
        }
        guard progressRecoveries < 2 else {
            log.error("still not moving, marking paused")
            pause()
            return
        }
        progressRecoveries += 1
        let length = playingItem?.duration.seconds ?? .nan
        let end = length.isFinite && length > 0 ? length : duration
        let clock = player.currentItem === playingItem ? player.currentTime().seconds : currentTime
        let position = clock.isFinite ? clock : currentTime
        if end > 0, position >= end - endZone {
            itemEndHandled = false
            currentItemEnded()
        } else {
            loadCurrentItem(autoPlay: true, startAt: max(0, position))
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
        if status == .playing {
            stallRebuilds = 0
            itemHasPlayed = true
        }
        guard status == .waitingToPlayAtSpecifiedRate, !currentItemIsLocal, fileFallback != .fetching else { return }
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
            // The server is answering, with a status for each piece asked
            // of it, and nothing has played: the address is right and
            // this stream is not coming. A transcode the server's own
            // transcoder dies on looks like this, every segment a 404,
            // and asking where the server is, twice inside the probe's
            // throttle, took the app offline over the one track.
            if self.refusedItem === item, !self.itemHasPlayed, self.playingItem === item {
                self.log.error("stream stalled with the server refusing it")
                self.playFromFile(insteadOf: item)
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
    /// of truth once it passes the end. Past it, not near it: a tick that
    /// landed in the last quarter second used to count, which cut the tail
    /// off one track in four before its last samples had played. With the
    /// next file queued the end is the player's to take, and the clock's
    /// last tick lands on the duration exactly, before the player has
    /// moved on: only a clock past the end counts then.
    private func finishIfRunPastEnd() {
        guard isPlaying, !itemEndHandled,
              let itemDuration = playingItem?.duration.seconds,
              itemDuration.isFinite, itemDuration > 0,
              currentTime >= itemDuration + (armed == nil ? 0 : 0.1)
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
            Task { @MainActor in self?.itemPlayedToEnd(item) }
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
                if event.errorComment?.contains("HTTP ") == true { self.refusedItem = item }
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
        guard let track = currentTrack, let library, library.isConnected, !hasEnded else { return }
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
        armedStatusObserver?.invalidate()
        armed = nil
        playingItem = nil
        player = AVQueuePlayer()
        player.actionAtItemEnd = .pause
        playerIsRunning = false
        observeTime()
        observeTimeControl()
        guard currentTrack != nil, !hasEnded else { return }
        activateSession()
        loadCurrentItem(autoPlay: isPlaying, startAt: currentTime)
    }

    private func handleInterruptionBegan() {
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

    // MARK: - Lock screen

    private func configureRemoteCommands() {
        guard !commandsConfigured else { return }
        commandsConfigured = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        // Some head units and AirPlay receivers send stop, not pause.
        center.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: event.positionTime) }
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
        let center = MPRemoteCommandCenter.shared()
        center.changeShuffleModeCommand.currentShuffleType = isShuffled ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = switch repeatMode {
        case .off: .off
        case .one: .one
        case .all: .all
        }
    }

    private func updateNowPlayingInfo(for track: PlexTrack) {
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
        guard let library, let url = library.artworkURL(track.thumb, size: 900) else { return }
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
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        let playerTime = player.currentTime().seconds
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
