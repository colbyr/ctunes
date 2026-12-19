import Foundation
import Observation
import PlexKit
import os

/// Keeps a queue going when it is about to run out (`notes/autoplay.md`).
/// Two entries from the end it appends twenty tracks close to what the
/// listener queued, one to three an artist, whatever the queue was: an
/// album, a shuffle, a playlist. Up Next shows where the listener's picks end.
///
/// Who is close is `AutoplayPicker`'s, from the library's style, mood and
/// similar-artist tags; among their tracks it leans a little to the
/// hearted and the often played. The batch is ordered as any shuffle is (`AppModel.shuffled`),
/// the queue's last track leading. Every
/// listener veto applies. With no server it picks from the files on
/// disk. Repeat All wins over it: a looping queue never runs out.
///
/// Owned by `AppRuntime` and following the player through `Observations`,
/// never a view: a car plays with no window.
@MainActor @Observable
final class Autoplay {
    private static let enabledKey = "autoplay.enabled"
    /// How close to the end the queue gets before more is asked for.
    private static let threshold = 2
    /// Twenty, so an artist with three tracks in a batch comes back
    /// every seventh or so; at ten it was every third.
    private static let batch = 20
    /// With fewer artists than this left to draw, everyone goes round
    /// again: a batch should never be a handful of artists.
    private static let fewestArtists = 10

    /// Per device, on until switched off.
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
        }
    }
    /// Whether it is running: switched on, with the full app.
    var isOn: Bool { isEnabled && purchases.isFull }
    /// More is being fetched: Up Next says so under the last entry.
    private(set) var isFilling = false

    private let player: AudioPlayer
    private let model: AppModel
    private let purchases: Purchases
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "Autoplay")

    /// What this queue has already been given, so it moves on.
    @ObservationIgnored private var used: (serial: Int, artists: Set<String>) = (-1, [])
    /// A queue that gave nothing isn't asked again for a while, unless
    /// the server has come or gone since: nothing on disk in the seconds
    /// before launch finds the server says nothing of what it has.
    @ObservationIgnored private var cameUpEmpty: (serial: Int, connected: Bool, at: Date)?

    init(player: AudioPlayer, model: AppModel, purchases: Purchases) {
        self.player = player
        self.model = model
        self.purchases = purchases
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// The switch in Up Next and Settings. Without the full app it
    /// raises the offer and changes nothing.
    func toggle() {
        guard model.permitted(.autoplay) else { return }
        isEnabled.toggle()
    }

    /// Follows the player for as long as the process lives: every cursor
    /// move and queue edit, the switch, the full app locking, and the
    /// server coming or going (which changes what there is to pick from).
    func follow() {
        Task { @MainActor [self] in
            for await _ in Observations({ [self] in
                Moment(on: isOn, serial: player.queueSerial, index: player.queue.currentIndex,
                       count: player.queue.entries.count, repeatMode: player.repeatMode,
                       restored: player.isRestored, connected: model.library?.isConnected ?? false,
                       connection: model.connection)
            }) {
                if isOn { queueMoved() } else { player.dropAutoplay() }
            }
        }
        // The tags are good for a day: asked for behind a
        // connect, so the first queue to run out doesn't wait on them.
        Task { @MainActor [self] in
            for await connected in Observations({ [self] in isOn && model.library?.isConnected == true }) where connected {
                await (model.library as? CachedLibrary)?.refreshIfStale([.artistTags])
            }
        }
    }

    private struct Moment: Equatable {
        let on: Bool
        let serial: Int, index: Int, count: Int
        let repeatMode: RepeatMode
        let restored: Bool, connected: Bool
        let connection: ConnectionMonitor.Connection
    }

    /// Tops the queue up when it is nearly out.
    private func queueMoved() {
        guard isOn, !isFilling, !player.isRestored, player.repeatMode == .off,
              !player.queue.isEmpty, player.upcoming.count <= Self.threshold
        else { return }
        let serial = player.queueSerial
        let connected = model.library?.isConnected ?? false
        if let cameUpEmpty, cameUpEmpty.serial == serial, cameUpEmpty.connected == connected,
           Date.now.timeIntervalSince(cameUpEmpty.at) < 120 { return }
        isFilling = true
        Task {
            let tracks = await nextBatch(serial: serial)
            isFilling = false
            guard isOn, serial == player.queueSerial else { return }
            if tracks.isEmpty {
                cameUpEmpty = (serial, connected, .now)
                // The server may have answered while this looked on disk.
                if (model.library?.isConnected ?? false) != connected { queueMoved() }
                return
            }
            player.appendAutoplay(tracks, serial: serial)
        }
    }

    // MARK: - A batch

    private func nextBatch(serial: Int) async -> [PlexTrack] {
        guard let library = model.library, let section = model.selectedSection?.key else { return [] }
        let entries = player.queue.entries
        let listeners = entries.filter { !player.autoplayEntries.contains($0.id) }.map(\.item)
        let own = listeners.isEmpty ? entries.map(\.item) : listeners
        let seeds = AutoplayPicker.seeds(from: own)
        guard !seeds.isEmpty else { return [] }

        async let artistList = library.artists(inSection: section)
        async let artistTags = library.artistTags(inSection: section)
        let index = TagIndex(artists: (try? await artistList) ?? [], artistTags: (try? await artistTags) ?? [])
        guard !index.artists.isEmpty, serial == player.queueSerial else { return [] }
        let scores = AutoplayPicker.scores(seeds: seeds, index: index)

        // With no server, only what is on disk; grouped once.
        var onDisk: [PlexTrack]?
        if !library.isConnected {
            let quality = player.effectiveStreamQuality
            onDisk = ((try? await library.tracks(inSection: section)) ?? []).filter {
                if case .local = library.availability(of: $0, quality: quality) { return true }
                return false
            }
        }
        if used.serial != serial { used = (serial, []) }
        let context = Context(
            library: library, section: section, serial: serial, scores: scores,
            hidden: model.roster.hidden, queued: Set(entries.map(\.item.ratingKey)),
            last: entries.last?.item, onDisk: onDisk
        )
        let picked = await tracks(context)
        let source = onDisk == nil ? "" : ", from disk"
        log.notice("after \(seeds.count) seeds: \(picked.count) tracks by \(Set(picked.compactMap(\.grandparentTitle)).sorted().joined(separator: ", "), privacy: .public)\(source, privacy: .public)")
        return picked
    }

    private struct Context {
        let library: any LibrarySource
        let section: String
        let serial: Int
        let scores: [String: Double]
        let hidden: VetoSet
        let queued: Set<String>
        /// The queue's last track, which the batch follows.
        let last: PlexTrack?
        /// Every track with a file, with no server; nil with one.
        let onDisk: [PlexTrack]?

        func eligible(_ track: PlexTrack) -> Bool {
            !queued.contains(track.ratingKey) && !hidden.hides(track) && library.canPlay(track)
        }
    }

    /// Twenty tracks, one to three an artist, shuffled as the app shuffles
    /// anything: spread by artist and steered round rough handovers, the
    /// queue's last track leading.
    private func tracks(_ context: Context) async -> [PlexTrack] {
        var generator = SystemRandomNumberGenerator()
        let byArtist = context.onDisk.map { Dictionary(grouping: $0) { $0.grandparentRatingKey ?? "" } }
        let among = byArtist.map { Set($0.keys) }
        let vetoed = context.hidden.artists
        var artists = AutoplayPicker.artists(
            scores: context.scores, among: among, excluding: used.artists.union(vetoed),
            count: context.scores.count, using: &generator
        )
        if artists.count < Self.fewestArtists {
            // Everyone has had a turn: go round again with other songs.
            used.artists = []
            artists = AutoplayPicker.artists(
                scores: context.scores, among: among, excluding: vetoed, count: context.scores.count, using: &generator
            )
        }

        var batch: [PlexTrack] = []
        // A fetch an artist with a server: no more than a batch's worth
        // twice over, however many come back with nothing to give.
        for artist in artists.prefix(Self.batch * 2) where batch.count < Self.batch {
            guard context.serial == player.queueSerial else { return [] }
            var candidates = byArtist?[artist] ?? []
            if byArtist == nil {
                candidates = (try? await context.library.tracks(forArtist: artist, inSection: context.section)) ?? []
            }
            let chosen = AutoplayPicker.tracks(
                from: candidates.filter(context.eligible),
                count: min(AutoplayPicker.share(using: &generator), Self.batch - batch.count), using: &generator
            )
            guard !chosen.isEmpty else { continue }
            used.artists.insert(artist)
            batch += chosen
        }
        guard let last = context.last else { return model.shuffled(batch) }
        return Array(model.shuffled(batch, leading: last).dropFirst())
    }
}
