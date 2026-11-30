import Foundation
@preconcurrency import MusicKit
import PlexKit

/// The mix builder's Suggestions (COL-117, `notes/apple-music.md`,
/// "Suggestions"): artists Apple Music calls similar to the ones picked,
/// offered as picks. The same lookup and the same turn-taking as autoplay
/// (`AutoplayPicker`), since no two seeds were ever seen to name the same
/// artist.
extension AppleMusic {
    /// Up to `count` artists like the ones named, each seed's closest
    /// first. One the library has comes back as the library's own; any
    /// other under an `am-artist:` key with the catalog's portrait, and
    /// plays their top songs (`artistTopTracks`).
    func suggestions(for names: [String], libraryArtists: [PlexArtist], excluding: Set<String>, count: Int = 12) async -> [PlexArtist] {
        guard isBrowsable else { return [] }
        let seeds = AutoplayPicker.seeds(from: names, recent: 0)
        guard !seeds.isEmpty else { return [] }
        var lists: [String: [String]] = [:]
        var records: [String: Artist] = [:]
        for seed in seeds {
            let found = await similarArtists(to: seed.name, libraryArtists: libraryArtists)
            lists[MusicMatch.key(seed.name)] = found.map(\.name)
            for entry in found {
                if let artist = entry.artist { records[MusicMatch.key(entry.name)] = artist }
            }
        }
        catalogArtists.merge(records) { _, new in new }
        let byName = Dictionary(libraryArtists.map { (MusicMatch.key($0.title), $0) }, uniquingKeysWith: { first, _ in first })
        return AutoplayPicker.artists(seeds: seeds, similar: lists, excluding: excluding, count: count).map { pick in
            let folded = MusicMatch.key(pick.name)
            if let owned = byName[folded] { return owned }
            return PlexArtist(
                ratingKey: AppleMusicID.artistKey(named: pick.name), title: pick.name,
                thumb: records[folded]?.artwork?.url(width: 600, height: 600)?.absoluteString
            )
        }
    }

    /// The one album to offer for a suggested artist the library has
    /// nothing by: the first the catalog features, else their first full
    /// album. Nil when the catalog has neither, or no such artist.
    func featuredAlbum(forArtist key: String) async -> PlexAlbum? {
        guard !Self.isSample, let folded = AppleMusicID.artistName(in: key), let artist = catalogArtists[folded] else { return nil }
        let id = artist.id.rawValue
        if let known = featuredAlbums[id] { return known }
        guard let full = try? await artist.with([.featuredAlbums, .fullAlbums]),
              let pick = full.featuredAlbums?.first ?? full.fullAlbums?.first
        else { return nil }
        let mapped = album(pick, artistKey: key)
        featuredAlbums[id] = mapped
        return mapped
    }

    /// What an artist the library has nothing by plays: the catalog's top
    /// songs for the name in the key. Empty when the catalog has no
    /// artist of exactly that name.
    func artistTopTracks(key: String) async -> [PlexTrack] {
        guard canPlay, !Self.isSample, let folded = AppleMusicID.artistName(in: key), !folded.isEmpty else { return [] }
        var artist = catalogArtists[folded]
        if artist == nil {
            var request = MusicCatalogSearchRequest(term: folded, types: [Artist.self])
            request.limit = 5
            artist = try? await request.response().artists.first { MusicMatch.key($0.name) == folded }
            catalogArtists[folded] = artist
        }
        guard let artist else { return [] }
        return await topTracks(of: SimilarArtist(name: artist.name, artist: artist), artists: [])
    }
}
