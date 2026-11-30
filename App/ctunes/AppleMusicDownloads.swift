import Foundation
@preconcurrency import MusicKit
import PlexKit
import os

/// What the Music app has downloaded of the listener's library, as the
/// app's own download marks read it (COL-117, `notes/apple-music.md`,
/// "Downloads"). Read-only: MusicKit can say what is on the phone but
/// can neither fetch a song nor remove one, so downloading stays in
/// Music and this follows it.
struct AppleMusicDownloaded: Equatable {
    struct Count: Equatable {
        var done = 0
        var total = 0

        var state: DownloadState {
            if done <= 0 { return .none }
            return done >= total ? .complete(undownloadable: 0) : .partial(done: done, total: total)
        }
    }

    /// The downloaded songs' `am:` keys.
    var songs: Set<String> = []
    /// By `am-album:` key, the songs down of the album's count.
    var albums: [String: Count] = [:]
    /// By `am-artist:` key, summed over the artist's library albums. An
    /// artist the server has too keeps the server's badge.
    var artists: [String: Count] = [:]
}

extension AppleMusic {
    private static let downloadsLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AppleMusic")

    func downloadState(_ album: PlexAlbum) -> DownloadState { downloaded.albums[album.ratingKey]?.state ?? .none }
    func downloadState(artist key: String) -> DownloadState { downloaded.artists[key]?.state ?? .none }
    func isDownloaded(_ track: PlexTrack) -> Bool { downloaded.songs.contains(track.ratingKey) }

    /// Asks Music what is on the phone: after a library read and each
    /// time the app comes to the front, since the downloading happens in
    /// another app. Two local requests, milliseconds (measured).
    func refreshDownloads() async {
        guard isBrowsable else { return apply(AppleMusicDownloaded()) }
        let read = await read()
        var found = AppleMusicDownloaded()
        #if DEBUG
        if Self.isSample {
            // The first sample album whole, the second in part.
            for (offset, album) in read.albums.prefix(2).enumerated() {
                let total = album.leafCount ?? 10
                found.albums[album.ratingKey] = .init(done: offset == 0 ? total : 3, total: total)
            }
            return apply(found, in: read)
        }
        #endif
        // A song names its album by title, and its own artist can differ
        // from the album's (a compilation), so the title alone is the
        // fallback when it is one album's.
        var byTitle: [String: [String]] = [:]
        for album in read.albums { byTitle[MusicMatch.key(album.title), default: []].append(album.ratingKey) }
        do {
            var request = MusicLibraryRequest<Song>()
            request.includeOnlyDownloadedContent = true
            var batch: MusicItemCollection<Song>? = try await request.response().items
            while let songs = batch {
                for song in songs {
                    guard let id = Self.key(of: song) else { continue }
                    found.songs.insert(AppleMusicID.songKey(id))
                    // The library's copy is the one that plays with no
                    // network, so it replaces a catalog one.
                    remember(song, as: id)
                    guard let title = song.albumTitle else { continue }
                    let titled = byTitle[MusicMatch.key(title)] ?? []
                    let key = read.albumKeys[MusicMatch.key(artist: song.artistName, title: title)]
                        ?? (titled.count == 1 ? titled.first : nil)
                    if let key { found.albums[key, default: .init()].done += 1 }
                }
                batch = songs.hasNextBatch ? try await songs.nextBatch() : nil
            }
        } catch {
            Self.downloadsLog.notice("downloads read failed: \(error, privacy: .public)")
            return
        }
        apply(found, in: read)
    }

    /// Fills the totals from the album list, rolls the artists up, and
    /// publishes when anything moved.
    private func apply(_ found: AppleMusicDownloaded, in read: AppleMusicLibraryRead? = nil) {
        var found = found
        for album in read?.albums ?? [] {
            guard var count = found.albums[album.ratingKey] else { continue }
            count.total = max(album.leafCount ?? count.done, 1)
            found.albums[album.ratingKey] = count
            if let artist = album.parentRatingKey {
                found.artists[artist, default: .init()].done += count.done
            }
        }
        for album in read?.albums ?? [] {
            guard let artist = album.parentRatingKey, found.artists[artist] != nil else { continue }
            found.artists[artist]?.total += max(album.leafCount ?? 0, found.albums[album.ratingKey]?.done ?? 0)
        }
        guard found != downloaded else { return }
        downloaded = found
        Self.downloadsLog.notice("downloaded in Music: \(found.songs.count) songs, \(found.albums.count) albums")
        // The Downloaded filter's lists are keyed on the mirror's count.
        AppRuntime.shared.model.downloads.musicDownloadsChanged()
    }
}
