import Foundation
@preconcurrency import MusicKit
import PlexKit
import os

/// One of a seed artist's similar artists: the name the picker ranks by,
/// and the catalog's record for asking its top songs (none for a sample).
struct SimilarArtist: Sendable {
    let name: String
    let artist: Artist?
}

/// What autoplay asks of the catalog (`Autoplay.swift`): who is similar to
/// an artist, and that artist's top songs. Measured on a phone
/// (2026-11-29): ten similar artists a seed in 0.3 to 1.5s, closest
/// first, and ten top songs in about 0.3s.
extension AppleMusic {
    private static let autoplayLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "Autoplay")

    /// The artists the catalog calls similar to the one named, closest
    /// first, kept for the session. Empty when the catalog has no artist
    /// of exactly that name; a failed request is empty too but is asked
    /// again next time.
    func similarArtists(to name: String, libraryArtists: [PlexArtist]) async -> [SimilarArtist] {
        let key = MusicMatch.key(name)
        if let known = similar[key] { return known }
        #if DEBUG
        if Self.isSample {
            // The library's own artists, a different few per seed, so a
            // simulator run appends tracks that really play.
            let others = libraryArtists.filter { !$0.isAppleMusic && MusicMatch.key($0.title) != key }
            guard !others.isEmpty else { return [] }
            let start = key.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % others.count }
            let list = (0..<min(4, others.count)).map { SimilarArtist(name: others[(start + $0 * 3) % others.count].title, artist: nil) }
            similar[key] = list
            return list
        }
        #endif
        do {
            var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
            request.limit = 5
            guard let match = try await request.response().artists.first(where: { MusicMatch.key($0.name) == key }) else {
                Self.autoplayLog.notice("no catalog artist named \(name, privacy: .public)")
                similar[key] = []
                return []
            }
            var found: [Artist] = []
            if let first = try await match.with([.similarArtists]).similarArtists {
                found += first
                // A second page, so a long evening doesn't run a seed dry.
                if first.hasNextBatch, let more = try? await first.nextBatch() { found += more }
            }
            let list = found.map { SimilarArtist(name: $0.name, artist: $0) }
            similar[key] = list
            Self.autoplayLog.notice("\(name, privacy: .public): \(list.count) similar artists")
            return list
        } catch {
            Self.autoplayLog.error("similar artists for \(name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    /// The artist's top songs as queue entries, the catalog's order kept.
    func topTracks(of similar: SimilarArtist, artists: [PlexArtist]) async -> [PlexTrack] {
        guard let artist = similar.artist else { return [] }
        let id = artist.id.rawValue
        if topSongs[id] == nil {
            do {
                let songs = try await artist.with([.topSongs]).topSongs.map(Array.init) ?? []
                topSongs[id] = songs.filter { $0.playParameters != nil }
            } catch {
                Self.autoplayLog.error("top songs of \(similar.name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                return []
            }
        }
        return (topSongs[id] ?? []).map { track($0, artists: artists) }
    }
}
