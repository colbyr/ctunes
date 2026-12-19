import Foundation
import Observation
import PlexKit
import SonicKit
import os

/// Keeps a queue going when it is about to run out (`notes/autoplay.md`).
/// Two entries from the end it appends music close to what the listener
/// queued: whole albums, one at a time, after a queue that ends on an
/// album in order, and ten single tracks after anything else. Up Next
/// shows where the listener's picks end.
///
/// Who is close is `AutoplayPicker`'s, from the library's style, mood and
/// similar-artist tags; among them it leans to what has been played
/// least. SonicKit chooses the handover: an album whose opener follows
/// the queue's last track, a batch repaired like a shuffle. Every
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
    private static let batch = 10
    private static let perArtist = 2
    /// Albums drawn for one handover, and tried in turn for a smooth one.
    private static let albumChoices = 3
    /// An album with fewer tracks than this (or fewer of them on disk,
    /// with no server) isn't one to continue with: a single or an EP's
    /// worth is over before it has said anything.
    private static let albumFloor = 4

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
    @ObservationIgnored private var used: (serial: Int, artists: Set<String>, albums: Set<String>) = (-1, [], [])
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
        // The tags are a megabyte and good for a day: asked for behind a
        // connect, so the first queue to run out doesn't wait on them.
        Task { @MainActor [self] in
            for await connected in Observations({ [self] in isOn && model.library?.isConnected == true }) where connected {
                await (model.library as? CachedLibrary)?.refreshIfStale([.artistTags, .albumTags])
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
        let unit = AutoplayPicker.unit(ending: own, shuffled: player.isShuffled)

        async let artistList = library.artists(inSection: section)
        async let albumList = library.albums(inSection: section)
        async let artistTags = library.artistTags(inSection: section)
        async let albumTags = library.albumTags(inSection: section)
        let albums = (try? await albumList) ?? []
        let index = TagIndex(
            artists: (try? await artistList) ?? [], albums: albums,
            artistTags: (try? await artistTags) ?? [], albumTags: (try? await albumTags) ?? []
        )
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
        if used.serial != serial { used = (serial, [], []) }
        let context = Context(
            library: library, section: section, serial: serial, scores: scores, index: index,
            hidden: model.roster.hidden, queued: Set(entries.map(\.item.ratingKey)),
            last: entries.last?.item, onDisk: onDisk
        )
        let picked: [PlexTrack]
        switch unit {
        case .tracks: picked = await tracks(context)
        case .albums: picked = await album(context, from: albums, own: own)
        }
        let source = onDisk == nil ? "" : ", from disk"
        log.notice("\(String(describing: unit), privacy: .public) after \(seeds.count) seeds: \(picked.count) tracks by \(Set(picked.compactMap(\.grandparentTitle)).sorted().joined(separator: ", "), privacy: .public)\(source, privacy: .public)")
        return picked
    }

    private struct Context {
        let library: any LibrarySource
        let section: String
        let serial: Int
        let scores: [String: Double]
        let index: TagIndex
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

    /// Ten tracks, two an artist, dealt round and steered round rough
    /// handovers like any shuffle, the queue's last track leading.
    private func tracks(_ context: Context) async -> [PlexTrack] {
        var generator = SystemRandomNumberGenerator()
        let byArtist = context.onDisk.map { Dictionary(grouping: $0) { $0.grandparentRatingKey ?? "" } }
        let among = byArtist.map { Set($0.keys) }
        let vetoed = context.hidden.artists
        var artists = AutoplayPicker.artists(
            scores: context.scores, among: among, excluding: used.artists.union(vetoed),
            count: context.scores.count, using: &generator
        )
        if artists.count < Self.batch / Self.perArtist {
            // Everyone has had a turn: go round again with other songs.
            used.artists = []
            artists = AutoplayPicker.artists(
                scores: context.scores, among: among, excluding: vetoed, count: context.scores.count, using: &generator
            )
        }

        var groups: [[PlexTrack]] = []
        var count = 0
        // A fetch an artist with a server: no more than a batch's worth
        // twice over, however many come back with nothing to give.
        for artist in artists.prefix(Self.batch * 2) where count < Self.batch {
            guard context.serial == player.queueSerial else { return [] }
            var candidates = byArtist?[artist] ?? []
            if byArtist == nil {
                candidates = (try? await context.library.tracks(forArtist: artist, inSection: context.section)) ?? []
            }
            let chosen = AutoplayPicker.tracks(
                from: candidates.filter(context.eligible), count: min(Self.perArtist, Self.batch - count), using: &generator
            )
            guard !chosen.isEmpty else { continue }
            used.artists.insert(artist)
            groups.append(chosen)
            count += chosen.count
        }
        let batch = AutoplayPicker.interleaved(groups)
        guard let last = context.last, !batch.isEmpty else { return batch }
        let led = [last] + batch
        return model.seamOrder(led).dropFirst().map { led[$0] }
    }

    /// An album's tracks from a library with a server. **The saved copy
    /// of an album never browsed is only its pinned tracks and
    /// favorites** (`OfflineStore.tracks(inAlbum:)`, there so the album
    /// has a page offline), handed back at once with the real list
    /// fetched behind it: Autoplay took those one or two for the album.
    /// A list shorter than the album says it has is asked for again and
    /// waited on.
    private func wholeAlbum(_ album: PlexAlbum, from library: any LibrarySource) async -> [PlexTrack] {
        let listed = (try? await library.tracks(inAlbum: album.ratingKey)) ?? []
        guard listed.count < album.leafCount ?? .max, let cached = library as? CachedLibrary else { return listed }
        await cached.refreshNow([.albumTracks(album.ratingKey)])
        return (try? await library.tracks(inAlbum: album.ratingKey)) ?? listed
    }

    /// One album, whole and in order: of the few drawn, the first whose
    /// opener follows the queue's last track without a rough seam.
    private func album(_ context: Context, from albums: [PlexAlbum], own: [PlexTrack]) async -> [PlexTrack] {
        var generator = SystemRandomNumberGenerator()
        let byAlbum = context.onDisk.map { Dictionary(grouping: $0) { $0.parentRatingKey ?? "" } }
        let queuedAlbums = Set(player.queue.entries.compactMap(\.item.parentRatingKey))
        let candidates = albums.filter { album in
            guard !queuedAlbums.contains(album.ratingKey), !context.hidden.hides(album),
                  (album.leafCount ?? Self.albumFloor) >= Self.albumFloor
            else { return false }
            guard let byAlbum else { return true }
            return (byAlbum[album.ratingKey]?.count ?? 0) >= Self.albumFloor
        }
        func draw(excluding: Set<String>) -> [PlexAlbum] {
            AutoplayPicker.albums(
                from: candidates.filter { !excluding.contains($0.ratingKey) }, scores: context.scores, index: context.index,
                seedAlbums: Set(own.compactMap(\.parentRatingKey)), count: Self.albumChoices, using: &generator
            )
        }
        var drawn = draw(excluding: used.albums)
        if drawn.isEmpty, !used.albums.isEmpty {
            used.albums = []
            drawn = draw(excluding: [])
        }

        let server = context.library.serverIdentifier
        let closer = context.last.flatMap { model.sonic.features(for: $0, server: server) }
        var fallback: [PlexTrack]?
        for album in drawn {
            guard context.serial == player.queueSerial else { return [] }
            var listed = byAlbum?[album.ratingKey] ?? []
            if byAlbum == nil { listed = await wholeAlbum(album, from: context.library) }
            let tracks = listed.filter(context.eligible)
                .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
            guard tracks.count >= Self.albumFloor, let opener = tracks.first else { continue }
            let rough = model.sonic.steers
                && Seam.isRough(from: closer, to: model.sonic.features(for: opener, server: server))
            if !rough {
                used.albums.insert(album.ratingKey)
                return tracks
            }
            if fallback == nil { fallback = tracks }
        }
        if let key = fallback?.first?.parentRatingKey { used.albums.insert(key) }
        return fallback ?? []
    }
}
