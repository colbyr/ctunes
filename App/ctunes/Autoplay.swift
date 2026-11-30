import Foundation
import Observation
import PlexKit
import os

/// Keeps a queue going when it is about to run out (`notes/autoplay.md`,
/// `notes/apple-music.md`). Two entries from the end it asks Apple Music
/// who is similar to the artists the listener queued, and appends a batch
/// of their songs; Up Next shows where the listener's picks end.
///
/// The picking is `AutoplayPicker`'s: the queue's artists are the seeds
/// and take turns giving their closest similar artist. An artist the
/// library has plays from the library (the server's copy first, as
/// everywhere), anyone else from the catalog's top songs, with no
/// preference between them: unless the browse root's Downloaded filter is
/// on, when only tracks with a file are appended and the queue ends as it
/// always did when there are none. Every listener veto applies. It needs
/// Apple Music switched on and a connection, and Repeat All wins over it:
/// a looping queue never runs out.
///
/// Owned by `AppRuntime` and driven by the player's `queueMoved`, never a
/// view: a car plays with no window.
@MainActor @Observable
final class Autoplay {
    private static let enabledKey = "autoplay.enabled"
    /// How close to the end the queue gets before a batch is asked for.
    private static let threshold = 2
    private static let batch = 10
    private static let perArtist = 2

    /// Per device, off until switched on.
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { queueMoved() } else { player.dropAutoplay() }
        }
    }
    /// Whether there is anything to ask: Apple Music on, allowed and
    /// playable. The toggles hide without it.
    var isAvailable: Bool { AppleMusic.shared.isBrowsable && AppleMusic.shared.canPlay }
    /// A batch is being fetched: Up Next says so under the last entry.
    private(set) var isFilling = false

    private let player: AudioPlayer
    private let model: AppModel
    private let catalog: LibraryCatalog
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "Autoplay")

    /// The artists already played from, by queue and folded name, so a
    /// batch moves on to the next closest.
    @ObservationIgnored private var used: (serial: Int, artists: Set<String>) = (-1, [])
    /// A queue that gave nothing isn't asked again for a while.
    @ObservationIgnored private var cameUpEmpty: (serial: Int, at: Date)?

    init(player: AudioPlayer, model: AppModel, catalog: LibraryCatalog) {
        self.player = player
        self.model = model
        self.catalog = catalog
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    /// The player's cursor or queue changed: top up when it is nearly out.
    func queueMoved() {
        guard isEnabled, isAvailable, !isFilling, !player.isRestored,
              player.repeatMode == .off, !player.queue.isEmpty,
              player.upcoming.count <= Self.threshold
        else { return }
        let serial = player.queueSerial
        if let cameUpEmpty, cameUpEmpty.serial == serial, Date.now.timeIntervalSince(cameUpEmpty.at) < 120 { return }
        isFilling = true
        Task {
            let tracks = await nextBatch(serial: serial)
            isFilling = false
            guard isEnabled, serial == player.queueSerial else { return }
            if tracks.isEmpty {
                cameUpEmpty = (serial, .now)
                return
            }
            // The queue ran out while Apple Music was answering: carry on.
            player.appendAutoplay(tracks, serial: serial, continuing: true)
        }
    }

    // MARK: - A batch

    private func nextBatch(serial: Int) async -> [PlexTrack] {
        guard let library = model.library, let section = model.selectedSection?.key else { return [] }
        // The catalog is the browse root's; a car or an intent may be
        // playing with no root, and owned artists are found through it.
        if !catalog.loaded, let whole = model.selectedSection { try? await catalog.load(from: library, section: whole) }
        let artists = catalog.artists

        let own = player.queue.entries.filter { !player.autoplayEntries.contains($0.id) }.map(\.item)
        let seeds = AutoplayPicker.seeds(from: own.compactMap(\.grandparentTitle))
        guard !seeds.isEmpty else { return [] }

        var lists: [String: [SimilarArtist]] = [:]
        for seed in seeds {
            lists[MusicMatch.key(seed.name)] = await AppleMusic.shared.similarArtists(to: seed.name, libraryArtists: artists)
        }
        let names = lists.mapValues { $0.map(\.name) }
        var records: [String: SimilarArtist] = [:]
        for artist in lists.values.joined() where records[MusicMatch.key(artist.name)] == nil {
            records[MusicMatch.key(artist.name)] = artist
        }
        guard !records.isEmpty else {
            log.notice("no similar artists for \(seeds.map(\.name).joined(separator: ", "), privacy: .public)")
            return []
        }

        if used.serial != serial { used = (serial, []) }
        let hidden = model.roster.hidden
        let vetoed = Set(records.keys.filter { hidden.artists.contains(AppleMusicID.artistPrefix + $0) })
        let downloadedOnly = UserDefaults.standard.bool(forKey: "albumDownloadedOnly")
        var queued = Set(player.queue.entries.map(\.item.ratingKey))
        // Every candidate in turn order: more than a batch needs, since
        // some give nothing (vetoed, no file, nothing left unqueued).
        var picks = AutoplayPicker.artists(seeds: seeds, similar: names, excluding: used.artists.union(vetoed), count: records.count)
        if picks.count < Self.batch / Self.perArtist {
            // Everyone has had a turn: go round again with other songs.
            used.artists = []
            picks = AutoplayPicker.artists(seeds: seeds, similar: names, excluding: vetoed, count: records.count)
        }

        var groups: [[PlexTrack]] = []
        var count = 0
        for pick in picks where count < Self.batch {
            guard serial == player.queueSerial else { return [] }
            let key = MusicMatch.key(pick.name)
            guard let record = records[key] else { continue }
            var candidates: [PlexTrack] = []
            if let owned = MusicMatch.artistKey(for: pick.name, in: artists) {
                candidates = ((try? await library.tracks(forArtist: owned, inSection: section)) ?? []).shuffled()
            }
            if candidates.isEmpty, !downloadedOnly {
                candidates = await AppleMusic.shared.topTracks(of: record, artists: artists).shuffled()
            }
            let quality = player.streamQuality
            let chosen = candidates.lazy.filter { track in
                guard !queued.contains(track.ratingKey), !hidden.hides(track), self.model.downloads.canPlay(track) else { return false }
                guard downloadedOnly else { return true }
                if track.isAppleMusic { return self.model.downloads.isDownloaded(track) }
                if case .local = library.availability(of: track, quality: quality) { return true }
                return false
            }.prefix(Self.perArtist)
            let tracks = Array(chosen)
            guard !tracks.isEmpty else { continue }
            used.artists.insert(key)
            queued.formUnion(tracks.map(\.ratingKey))
            groups.append(tracks)
            count += tracks.count
        }
        let batch = AutoplayPicker.interleaved(groups)
        log.notice("seeds \(seeds.map(\.name).joined(separator: ", "), privacy: .public) → \(groups.compactMap { $0.first?.grandparentTitle }.joined(separator: ", "), privacy: .public): \(batch.count) tracks\(downloadedOnly ? ", downloads only" : "", privacy: .public)")
        return batch
    }
}
