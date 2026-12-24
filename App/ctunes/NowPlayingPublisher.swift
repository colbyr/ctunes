import Foundation
import NowPlaying
import Observation
import PlexKit
import UIKit
import os

/// SPIKE (COL-117): Now Playing through iOS 27's NowPlaying framework
/// instead of `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
///
/// Through MediaPlayer an iOS app can't say it is playing: the system
/// infers it from the app's own audio, and during an Apple Music song the
/// audio is RemotePlayerService's, so the car drew our entry paused and
/// the lock screen talked to MusicKit. A `MediaSession` takes a declared
/// state, isn't tied to `AVPlayer`, and can ask to be the system's
/// primary session, so one session describes both engines.
///
/// What is unknown, and what the logs are for (category `AppleMusic`,
/// lines starting `session`): whether a declared `.playing` stands while
/// our process is silent, where the lock screen's and the car's presses
/// go, whether primacy survives locking the phone and MusicKit starting
/// the next song, and whether holding it lets `AVPlayer` take the audio
/// back in the background.
///
/// Apple documents mixing this framework with MediaPlayer's two centers
/// as undefined behaviour, so the choice is read once per launch and
/// `AudioPlayer` goes through one or the other, never both.
@MainActor
@Observable
final class NowPlayingPublisher: MediaSessionRepresentable {
    private static let key = "amSpike.mediaSession"

    /// Whether a release build shows the spike's page, so the session can
    /// be tried from TestFlight. Nothing on screen says so: opening
    /// `ctunes://spikes` sets it (`ctunes://spikes/off` clears it), and so
    /// does holding "How it works" on the Apple Music settings page.
    nonisolated static let unlockKey = "amSpike.unlocked"

    /// Whether this launch publishes through the session. In a release
    /// build only once the page is unlocked, so the switch a debug build
    /// left on doesn't carry into a build with no way to turn it off.
    /// **Before any of this reaches the App Store the unlock has to go.**
    static let isOn: Bool = {
        #if DEBUG
        UserDefaults.standard.bool(forKey: key)
        #else
        UserDefaults.standard.bool(forKey: unlockKey) && UserDefaults.standard.bool(forKey: key)
        #endif
    }()

    /// The stored choice, which the next launch reads.
    static var isOnNextLaunch: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Whether to ask for the system's primary session when playback
    /// starts, at each handoff between engines and when the app comes to
    /// the front. Off, the session is only ever the app's primary one,
    /// which shows what a declared state does by itself.
    static var asksForSystemPrimary: Bool {
        get { UserDefaults.standard.object(forKey: "amSpike.systemPrimary") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "amSpike.systemPrimary") }
    }

    /// Whether the app's active player is bounced at each handoff between
    /// engines (`bounce`), which is what makes the car pick its player
    /// again. Read when a session is created.
    static var bouncesAtHandoffs: Bool {
        get { UserDefaults.standard.object(forKey: "amSpike.bounce") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "amSpike.bounce") }
    }

    nonisolated let id = "player"

    /// The state, the position and when it was true, changed together so
    /// the framework sees one change.
    private struct Clock {
        var state: MediaPlaybackSnapshot.PlaybackState = .paused
        var elapsed: TimeInterval = 0
        var stamp = Date.now

        /// Where the system has extrapolated the position to by `date`.
        func projected(at date: Date) -> TimeInterval {
            guard case .playing(let rate) = state else { return elapsed }
            return elapsed + date.timeIntervalSince(stamp) * Double(rate)
        }
    }

    private var track: PlexTrack?
    private var artworkURL: URL?
    private var clock = Clock()
    private var isShuffled = false
    private var repeatMode: RepeatMode = .off
    /// Off while there is no queue, as the remote commands were.
    var commandsEnabled = false

    private(set) var session: MediaSession<NowPlayingPublisher>?
    /// A second player of ours over the same state, there only to be
    /// made the app's active one and given up again (`bounce`).
    private(set) var mirror: MediaSession<NowPlayingMirror>?
    @ObservationIgnored weak var player: AudioPlayer?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var bouncing: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AppleMusic"
    )

    init() {
        // The one moment a request for the system's primary session is
        // allowed: the app in front. A song MusicKit started while the
        // phone was locked is taken back here.
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.sceneActivated() }
        }
    }

    // MARK: - What the system reads

    var content: (any MediaContentRepresentable)? {
        guard let track else { return nil }
        // Keyed by the thumb path, not the URL, which carries the token.
        let artwork = artworkURL.map { url in
            NowPlaying.Artwork(id: track.thumb ?? track.ratingKey) { _ in
                guard let image = await ImageLoader.shared.image(for: url), let cgImage = image.cgImage else {
                    throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
                }
                return try ArtworkRepresentation(cgImage: cgImage)
            }
        }
        return MusicContent(
            id: track.ratingKey,
            songTitle: track.title,
            artistName: track.grandparentTitle ?? "",
            albumName: track.parentTitle ?? "",
            type: .audio,
            duration: track.durationSeconds.map { MediaDuration.finite($0) },
            artwork: artwork
        )
    }

    var playbackSnapshot: MediaPlaybackSnapshot? {
        guard track != nil else { return nil }
        return MediaPlaybackSnapshot(state: clock.state, elapsedTime: clock.elapsed, timestamp: clock.stamp)
    }

    /// The same nine the remote command center had, handler for handler.
    var commands: [MediaCommand] {
        let on = commandsEnabled
        let shuffle: MediaCommand.ShuffleMode = isShuffled ? .items : .off
        let repeating: MediaCommand.RepeatMode = switch repeatMode {
        case .off: .off
        case .one: .one
        case .all: .all
        }
        return [
            MediaCommand.play { [weak self] in self?.received("play")?.resume() },
            // Some head units and AirPlay receivers send stop, not pause.
            MediaCommand.pause { [weak self] in self?.received("pause")?.pause() },
            MediaCommand.stop { [weak self] in self?.received("stop")?.pause() },
            MediaCommand.togglePlayPause { [weak self] in self?.received("toggle")?.togglePlayPause() },
            MediaCommand.next { [weak self] in self?.received("next")?.next() },
            MediaCommand.previous { [weak self] in self?.received("previous")?.previous() },
            MediaCommand.seekToPosition { [weak self] time in self?.received("seek")?.seek(to: time) },
            MediaCommand.changeShuffleMode(current: shuffle, supported: [.off, .items]) { [weak self] mode in
                guard let player = self?.received("shuffle"), player.isShuffled != (mode != .off) else { return }
                player.toggleShuffle()
            },
            MediaCommand.changeRepeatMode(current: repeating) { [weak self] mode in
                // Through `setRepeat`, so the prefetch window follows.
                switch mode {
                case .off: self?.received("repeat")?.setRepeat(.off)
                case .one: self?.received("repeat")?.setRepeat(.one)
                case .all: self?.received("repeat")?.setRepeat(.all)
                @unknown default: break
                }
            },
        ].map { $0.enabled(on) }
    }

    /// Every press that reaches us is a line in the log: during an Apple
    /// Music song it is the answer to where the system sends them.
    private func received(_ name: String) -> AudioPlayer? {
        log.notice("session command \(name, privacy: .public) (MusicKit active=\(self.player?.appleMusic.isActive ?? false), \(self.primacy, privacy: .public))")
        return player
    }

    // MARK: - What the player tells it

    /// Creates the session. Called at the start of every queue, with a
    /// `claim` after it; a session already there is kept.
    func start() {
        guard session == nil else { return }
        let session = MediaSession(self)
        self.session = session
        log.notice("session created")
        watcher?.cancel()
        watcher = Task { [weak self] in
            let changes = Observations { [session.isApplicationPrimary, session.canBecomeApplicationPrimary, session.isSystemPrimary] }
            for await flags in changes {
                guard let self else { return }
                self.log.notice("session flags: applicationPrimary=\(flags[0]) canBecomeApplicationPrimary=\(flags[1]) systemPrimary=\(flags[2]) appState=\(UIApplication.shared.applicationState.rawValue)")
            }
        }
        if Self.bouncesAtHandoffs {
            mirror = MediaSession(NowPlayingMirror(self))
            log.notice("session mirror created")
        }
        #if DEBUG
        // Nothing can be tapped in a simulator: `CTUNES_DEV_BOUNCE=8`
        // bounces that many seconds after the session is created.
        if let seconds = ProcessInfo.processInfo.environment["CTUNES_DEV_BOUNCE"].flatMap(Double.init) {
            bounce("CTUNES_DEV_BOUNCE", after: .seconds(seconds))
        }
        #endif
    }

    /// Nothing left to show: the session goes, which is how the framework
    /// is told playback is over.
    func stop() {
        guard session != nil else { return }
        log.notice("session dropped")
        watcher?.cancel()
        watcher = nil
        bouncing?.cancel()
        bouncing = nil
        mirror = nil
        session = nil
        track = nil
        artworkURL = nil
        clock = Clock()
    }

    /// A new entry under the cursor.
    func show(_ track: PlexTrack, artworkURL: URL?, running: Bool, wanted: Bool, elapsed: TimeInterval) {
        self.track = track
        self.artworkURL = artworkURL
        clock = Clock(state: Self.state(running: running, wanted: wanted), elapsed: elapsed, stamp: .now)
    }

    /// A change of rate or position. The system extrapolates from the
    /// last snapshot, so one that says what it already believes is
    /// dropped: the time-control observer repeats itself.
    func update(running: Bool, wanted: Bool, elapsed: TimeInterval) {
        let state = Self.state(running: running, wanted: wanted)
        let now = Date.now
        if state == clock.state, abs(clock.projected(at: now) - elapsed) < 0.3 { return }
        clock = Clock(state: state, elapsed: elapsed, stamp: now)
    }

    func setModes(shuffled: Bool, repeatMode: RepeatMode) {
        if isShuffled != shuffled { isShuffled = shuffled }
        if self.repeatMode != repeatMode { self.repeatMode = repeatMode }
    }

    /// Wanted and not yet running is a track loading, a stall, or
    /// MusicKit preparing: buffering, where MediaPlayer could only say
    /// rate 0 and the car read it as paused.
    private static func state(running: Bool, wanted: Bool) -> MediaPlaybackSnapshot.PlaybackState {
        if running { return .playing(rate: 1) }
        return wanted ? .buffering : .paused
    }

    // MARK: - Primacy

    private var isWanted: Bool {
        switch clock.state {
        case .playing, .buffering: true
        default: false
        }
    }

    /// For the log, here and at the player's handoffs.
    var primacy: String {
        guard let session else { return "no session" }
        return "applicationPrimary=\(session.isApplicationPrimary) systemPrimary=\(session.isSystemPrimary)"
    }

    /// Makes the session the app's primary one again if something moved
    /// it, and asks for the system's. The second only takes effect with
    /// the app in front, so the app's state is logged beside the outcome;
    /// with a car connected and the phone locked, which of the two that
    /// is has not been seen.
    func claim(_ reason: String) {
        guard let session else { return }
        let appState = UIApplication.shared.applicationState.rawValue
        let asksSystem = Self.asksForSystemPrimary
        Task {
            var asked: [String] = []
            if !session.isApplicationPrimary {
                do {
                    try await session.requestToBecomeApplicationPrimary()
                    asked.append("application")
                } catch {
                    asked.append("application threw \(error)")
                }
            }
            if asksSystem, !session.isSystemPrimary {
                do {
                    try await session.requestToBecomeSystemPrimary()
                    asked.append("system")
                } catch {
                    asked.append("system threw \(error)")
                }
            }
            log.notice("session claim (\(reason, privacy: .public)) asked=[\(asked.joined(separator: ", "), privacy: .public)] appState=\(appState) → \(self.primacy, privacy: .public)")
        }
    }

    // MARK: - The car's player

    /// Makes the mirror the app's active player and then this session
    /// again, so the app's active player changes twice and ends where it
    /// was.
    ///
    /// The car's Now Playing asks MediaRemote for the app's bundle id with
    /// no player named, gets the system's active player when its client is
    /// ours or the one RemotePlayerService runs for us, and keeps the
    /// answer. A change of the active client between those two never
    /// invalidates it (read in CarPlayUI and MediaRemote, and seen nine
    /// times in the 12-05 drive). An active player changing inside either
    /// client does, and this is the one way an app can cause that. So:
    /// bounced once MusicKit's client is the active one, the car resolves
    /// to MusicKit's player and reads the song as playing; bounced once
    /// ours is active again and playing, it resolves back to this session.
    ///
    /// It has to come after the system's election has moved, since the
    /// car resolves at the moment it is told. In `mediaremoted` each half
    /// is a `setting activePlayerClient from` line, and the car hearing it
    /// is `Calling PlayerPathInvalidationHandler`.
    ///
    /// **The second ask waits for the session to read as no longer
    /// primary.** Asked back to back, it still read primary, the
    /// framework sent nothing, and the mirror was left as the active
    /// player (measured in a simulator: the flag follows 5–7ms later).
    /// It ends on this session and not the mirror because a change of
    /// active player re-runs nothing: this one's playing state is the one
    /// the system worked out while it was active.
    func bounce(_ reason: String, after delay: Duration = .zero) {
        guard let session, let mirror else { return }
        bouncing?.cancel()
        bouncing = Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            var steps: [String] = []
            do {
                try await mirror.requestToBecomeApplicationPrimary()
                steps.append("mirror")
            } catch {
                steps.append("mirror threw \(error)")
            }
            let asked = ContinuousClock.now
            while session.isApplicationPrimary, !Task.isCancelled, ContinuousClock.now - asked < .milliseconds(500) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            // A later bounce took over, and ends on this session itself.
            guard !Task.isCancelled else { return }
            steps.append(session.isApplicationPrimary ? "still primary after \(ContinuousClock.now - asked)" : "waited \(ContinuousClock.now - asked)")
            do {
                try await session.requestToBecomeApplicationPrimary()
                steps.append("player")
            } catch {
                steps.append("player threw \(error)")
            }
            log.notice("session bounce (\(reason, privacy: .public)) steps=[\(steps.joined(separator: ", "), privacy: .public)] MusicKit active=\(self.player?.appleMusic.isActive ?? false) → \(self.primacy, privacy: .public) mirrorPrimary=\(mirror.isApplicationPrimary)")
        }
    }

    /// Not when paused with nothing of ours playing: another app's music
    /// may hold the lock screen, and opening this one shouldn't take it.
    private func sceneActivated() {
        guard session != nil, isWanted || player?.appleMusic.isActive == true else { return }
        claim("scene activated")
    }
}

/// SPIKE: the publisher's state under a second player id. Whatever reads
/// it while it is the app's active player sees the same track, clock and
/// commands, so a bounce shows nothing.
@MainActor
final class NowPlayingMirror: MediaSessionRepresentable {
    nonisolated let id = "mirror"
    private unowned let source: NowPlayingPublisher

    init(_ source: NowPlayingPublisher) {
        self.source = source
    }

    var content: (any MediaContentRepresentable)? { source.content }
    var playbackSnapshot: MediaPlaybackSnapshot? { source.playbackSnapshot }
    var commands: [MediaCommand] { source.commands }
}
