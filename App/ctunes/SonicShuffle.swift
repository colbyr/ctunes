import os
import PlexKit
import SonicKit

private let log = Logger(subsystem: "com.colbyr.ctunes", category: "Sonic")

/// Every shuffle in the app goes through here: the spread shuffle, or
/// Mix Albums' album order, then steered round the handovers the
/// analysis calls rough (`Seam`, `notes/sonic-analysis.md`): a clash of
/// key first, a jump in loudness after it. It stays a shuffle: the same
/// tracks, the artists still spread, nothing more than a dozen places
/// from where the shuffle put it.
///
/// A track nobody has analysed is never rough and never moved for it,
/// so with nothing analysed these are the plain shuffles, as they are
/// with the full app locked (sound analysis is part of it) or the
/// Tester section's switch off. Hand them tracks already filtered: a track
/// dropped afterwards leaves a seam nobody looked at.
extension AppModel {
    /// Spread-shuffled by artist then album. `leading` plays first and
    /// the rest follow it.
    func shuffled(_ tracks: [PlexTrack], leading: PlexTrack? = nil) -> [PlexTrack] {
        let shuffled = leading.map { first in [first] + tracks.filter { $0.id != first.id }.spreadShuffled() }
            ?? tracks.spreadShuffled()
        return seamOrder(shuffled).map { shuffled[$0] }
    }

    /// The order to play `tracks` in, as indices into them, the first
    /// left first: what the Now Playing shuffle is refined by, where a
    /// track can be in the queue twice and the playing one stays put.
    func seamOrder(_ tracks: [PlexTrack]) -> [Int] {
        guard sonic.steers, tracks.count > 2, let server = library?.serverIdentifier else {
            return Array(tracks.indices)
        }
        let items = tracks.map { (artist: $0.grandparentRatingKey ?? "", features: sonic.features(for: $0, server: server)) }
        let repair = items.seamsRepaired(
            cost: { Seam.cost(from: $0.features, to: $1.features) },
            together: { $0.artist == $1.artist }
        )
        let known = items.count { $0.features != nil }
        let repaired = repair.order.map { items[$0].features }
        func clashes(_ order: [TrackFeatures?]) -> Int {
            order.roughSeams { Seam.reasons(from: $0, to: $1).contains(.key) }
        }
        log.info("shuffled \(tracks.count) tracks, \(known) analysed: \(clashes(items.map(\.features))) key clashes, \(clashes(repaired)) after repair; \(items.map(\.features).roughSeams(Seam.isRough)) rough handovers in all, \(repaired.roughSeams(Seam.isRough)) after")
        return repair.order
    }

    /// Whole albums front to back, the album order shuffled. The only
    /// seams are an album's last track into the next one's first, so
    /// with few of them to place it takes the best of `albumOrders`
    /// shuffles and repairs that.
    func albumShuffled(_ tracks: [PlexTrack]) -> [PlexTrack] {
        guard sonic.steers, let server = library?.serverIdentifier else { return tracks.albumShuffled() }
        struct Album {
            let tracks: [PlexTrack]
            let artist: String
            let opener: TrackFeatures?
            let closer: TrackFeatures?
        }
        var keys: [String] = []
        var groups: [String: [PlexTrack]] = [:]
        for track in tracks.sorted(by: { ($0.parentIndex ?? 0, $0.index ?? 0) < ($1.parentIndex ?? 0, $1.index ?? 0) }) {
            let key = track.parentRatingKey ?? ""
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(track)
        }
        let albums = keys.compactMap { groups[$0] }.map { album in
            Album(
                tracks: album, artist: album[0].grandparentRatingKey ?? "",
                opener: sonic.features(for: album[0], server: server),
                closer: sonic.features(for: album[album.count - 1], server: server)
            )
        }
        let rough: (Album, Album) -> Bool = { Seam.isRough(from: $0.closer, to: $1.opener) }
        let byArtist: [@Sendable (Album) -> String] = [{ $0.artist }]
        var best = albums.spreadShuffled(by: byArtist)
        var fewest = best.roughSeams(rough)
        let first = fewest
        for _ in 1..<Self.albumOrders where fewest > 0 {
            let order = albums.spreadShuffled(by: byArtist)
            let count = order.roughSeams(rough)
            if count < fewest { (best, fewest) = (order, count) }
        }
        let repair = best.seamsRepaired(
            cost: { Seam.cost(from: $0.closer, to: $1.opener) }, together: { $0.artist == $1.artist }
        )
        let mixed = repair.order.map { best[$0] }
        log.info("mixed \(albums.count) albums: \(first) rough handovers, \(mixed.roughSeams(rough)) after choosing and repair")
        return mixed.flatMap(\.tracks)
    }

    /// 24 albums' seams fell from 45% rough to 21% over 200 orders, and
    /// 200 orders of a few hundred albums is still a blink.
    private static let albumOrders = 200

    /// Tracks in the order `style` plays them: `PlayStyle.ordered`, with
    /// the two shuffles steered.
    func ordered(_ tracks: [PlexTrack], as style: PlayStyle) -> [PlexTrack] {
        switch style {
        case .play: tracks
        case .shuffle: shuffled(tracks)
        case .mixAlbums: albumShuffled(tracks)
        }
    }
}
