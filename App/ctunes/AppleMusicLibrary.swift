import Foundation
@preconcurrency import MusicKit
import PlexKit
import os

/// The listener's Apple Music library as the merge's second collection
/// (COL-117, `notes/apple-music.md`, "The library"). `MergedLibrary`
/// asks; `AppleMusic.shared` answers on the main actor, where the songs
/// it hands the engine are kept.
struct AppleMusicLibrary: SecondaryLibrary {
    func albums() async -> [PlexAlbum] { await AppleMusic.shared.libraryAlbums() }
    func artists() async -> [PlexArtist] { await AppleMusic.shared.libraryArtists() }
    func tracks(inAlbum key: String) async throws -> [PlexTrack] { try await AppleMusic.shared.libraryTracks(inAlbum: key) }
    func track(key: String) async throws -> PlexTrack? { try await AppleMusic.shared.libraryTrack(key: key) }
    func playlists() async -> [PlexPlaylist] { await AppleMusic.shared.libraryPlaylists() }
    func items(inPlaylist key: String) async throws -> [PlaylistItem] { try await AppleMusic.shared.libraryItems(inPlaylist: key) }
    func searchTracks(_ query: String) async -> [PlexTrack] { await AppleMusic.shared.librarySearch(query) }
    func topTracks(forArtist key: String) async -> [PlexTrack] { await AppleMusic.shared.artistTopTracks(key: key) }
    func favorites() async -> [PlexTrack] { await AppleMusic.shared.libraryFavorites() }
    func setFavorite(key: String, favorite: Bool) async throws {
        try await AppleMusic.shared.setLibraryFavorite(key: key, favorite: favorite)
    }
}

/// What one read of the Music library gave. The lists come off the
/// phone's own database in milliseconds (measured: 139 albums in 180ms,
/// 1,625 songs in 9ms), so nothing is saved; a read is kept for
/// `staleAfter` because the browse root asks on every library revision.
struct AppleMusicLibraryRead {
    var albums: [PlexAlbum] = []
    var artists: [PlexArtist] = []
    var playlists: [PlexPlaylist] = []
    var albumsByKey: [String: Album] = [:]
    var playlistsByKey: [String: Playlist] = [:]
    /// Music's "Favorite Songs", kept out of the playlists: its songs
    /// are the hearts (`AppleMusicFavorites.swift`).
    var favoritesPlaylist: Playlist?
    /// Every song and album the library holds, by key, the copies the
    /// grid leaves out included: what "Add to Library" is hidden for.
    var held: Set<String> = []
    /// Folded artist and album title → the album's key, for a song that
    /// names its album by title only (a playlist entry, a search hit).
    var albumKeys: [String: String] = [:]
    var at = Date.distantPast

    static let staleAfter: TimeInterval = 30
}

extension AppleMusic {
    private static let libraryLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AppleMusic")

    /// The id a library item is keyed by: the catalog's when it has one
    /// (137 of 139 albums, 1,616 of 1,625 songs, measured), which is the
    /// same on every device and is what the existing `am:` keys hold;
    /// else the library's own, which for a song is the cloud library's
    /// (`i.…`) and for an album the device's.
    static func key(of item: some PlayableMusicItem) -> String? {
        guard let parameters = item.playParameters,
              let data = try? JSONEncoder().encode(parameters),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let catalog = object["catalogId"] { return "\(catalog)" }
        return item.id.rawValue
    }

    /// Forgets the last read, so the next one asks the Music library.
    func invalidateLibrary() { libraryRead = nil }

    func read() async -> AppleMusicLibraryRead {
        if let libraryRead, Date.now.timeIntervalSince(libraryRead.at) < AppleMusicLibraryRead.staleAfter {
            return libraryRead
        }
        guard isBrowsable else { return AppleMusicLibraryRead() }
        #if DEBUG
        if Self.isSample {
            let sample = Sample.library()
            libraryRead = sample
            Task { await self.refreshDownloads() }
            return sample
        }
        #endif
        if let reading { return await reading.value }
        let task = Task { await self.readLibrary() }
        reading = task
        let read = await task.value
        reading = nil
        libraryRead = read
        // An add the library now lists needs no memory of its own.
        libraryAdds.subtract(read.held)
        let held = read.held.union(libraryAdds)
        if held != libraryKeys { libraryKeys = held }
        Task { await self.refreshDownloads() }
        return read
    }

    private func readLibrary() async -> AppleMusicLibraryRead {
        var read = AppleMusicLibraryRead(at: .now)
        let start = ContinuousClock.now
        do {
            // The songs carry the plays; an album has neither count nor
            // date (measured: `lastPlayedDate` on 0 of 139 albums).
            var plays: [String: (count: Int, last: Date?)] = [:]
            for song in try await MusicLibraryRequest<Song>().response().items {
                if let id = Self.key(of: song) { read.held.insert(AppleMusicID.songKey(id)) }
                guard let album = song.albumTitle else { continue }
                var entry = plays[album] ?? (0, nil)
                entry.count += song.playCount ?? 0
                if let played = song.lastPlayedDate, played > (entry.last ?? .distantPast) { entry.last = played }
                plays[album] = entry
            }
            let day = Date.ISO8601FormatStyle().year().month().day()
            // Music can hold one album twice: two editions, or a copy it
            // made when the album was downloaded from the catalog while
            // some of its songs were already in the library. One tile,
            // the copy with downloads first, then the fuller one.
            var downloadedRequest = MusicLibraryRequest<Album>()
            downloadedRequest.includeOnlyDownloadedContent = true
            let downloadedIDs = Set(((try? await downloadedRequest.response().items) ?? []).map(\.id))
            var best: [String: Album] = [:]
            var order: [String] = []
            for album in try await MusicLibraryRequest<Album>().response().items {
                if let id = Self.key(of: album) { read.held.insert(AppleMusicID.albumKey(id)) }
                let match = MusicMatch.key(artist: album.artistName, title: album.title)
                guard let held = best[match] else {
                    best[match] = album
                    order.append(match)
                    continue
                }
                let rank = { (album: Album) in (downloadedIDs.contains(album.id) ? 1 : 0, album.trackCount) }
                if rank(album) > rank(held) { best[match] = album }
            }
            for match in order {
                guard let album = best[match], let id = Self.key(of: album) else { continue }
                let key = AppleMusicID.albumKey(id)
                let played = plays[album.title]
                let mapped = PlexAlbum.appleMusic(
                    id: id, title: album.title, artist: album.artistName,
                    artistKey: AppleMusicID.artistKey(named: album.artistName),
                    year: album.releaseDate.map { Calendar.current.component(.year, from: $0) },
                    trackCount: album.trackCount,
                    artwork: album.artwork?.url(width: 600, height: 600),
                    added: album.libraryAddedDate, lastPlayed: played?.last,
                    plays: played.map(\.count), released: album.releaseDate?.formatted(day)
                )
                guard read.albumsByKey[key] == nil else { continue }
                read.albums.append(mapped)
                read.albumsByKey[key] = album
                read.albumKeys[match] = key
            }
            for artist in try await MusicLibraryRequest<Artist>().response().items {
                read.artists.append(PlexArtist(
                    ratingKey: AppleMusicID.artistKey(named: artist.name), title: artist.name,
                    thumb: artist.artwork?.url(width: 600, height: 600)?.absoluteString,
                    addedAt: artist.libraryAddedDate.map { Int($0.timeIntervalSince1970) }
                ))
            }
            for playlist in try await MusicLibraryRequest<Playlist>().response().items {
                if playlist.name == Self.favoritesPlaylistName, playlist.kind != .userShared, read.favoritesPlaylist == nil {
                    read.favoritesPlaylist = playlist
                    continue
                }
                let key = AppleMusicID.playlistKey(playlist.id.rawValue)
                // `smart` is what makes a playlist read-only on every
                // screen, which is all the app can offer one of these.
                read.playlists.append(PlexPlaylist(
                    ratingKey: key, title: playlist.name, summary: playlist.standardDescription, smart: true,
                    composite: playlist.artwork?.url(width: 600, height: 600)?.absoluteString,
                    addedAt: playlist.libraryAddedDate.map { Int($0.timeIntervalSince1970) },
                    updatedAt: playlist.lastModifiedDate.map { Int($0.timeIntervalSince1970) },
                    lastViewedAt: playlist.lastPlayedDate.map { Int($0.timeIntervalSince1970) }
                ))
                read.playlistsByKey[key] = playlist
            }
        } catch {
            Self.libraryLog.notice("library read failed: \(error, privacy: .public)")
        }
        let took = ContinuousClock.now - start
        Self.libraryLog.notice("library read: \(read.albums.count) albums, \(read.artists.count) artists, \(read.playlists.count) playlists in \(took, privacy: .public)")
        return read
    }

    func libraryAlbums() async -> [PlexAlbum] { await read().albums }
    func libraryArtists() async -> [PlexArtist] { await read().artists }
    func libraryPlaylists() async -> [PlexPlaylist] { await read().playlists }

    /// A library album's songs as the library has them (only the songs
    /// added, when the album is partly there); any other `am-album:` key
    /// is the catalog's, and its whole page.
    func libraryTracks(inAlbum key: String) async throws -> [PlexTrack] {
        let read = await read()
        guard let id = AppleMusicID.album(in: key) else { return [] }
        #if DEBUG
        if Self.isSample {
            let known = read.albums.first { $0.ratingKey == key }
            return Sample.page(for: known ?? PlexAlbum(ratingKey: key, title: "Sample", parentTitle: "Sample", year: nil, thumb: nil)).tracks
        }
        #endif
        guard let album = read.albumsByKey[key] else {
            let stub = PlexAlbum(ratingKey: key, title: "", parentTitle: nil, year: nil, thumb: nil)
            return try await page(for: stub, artists: []).tracks
        }
        let full = try await album.with([.tracks], preferredSource: .library)
        let artwork = album.artwork?.url(width: 600, height: 600)
        return (full.tracks ?? []).compactMap { entry in
            guard case .song(let song) = entry, let songID = Self.key(of: song) else { return nil }
            remember(song, as: songID)
            return PlexTrack.appleMusic(
                id: songID, title: song.title, artist: album.artistName,
                artistKey: AppleMusicID.artistKey(named: album.artistName),
                credited: MusicMatch.key(song.artistName) == MusicMatch.key(album.artistName) ? nil : song.artistName,
                album: album.title, albumID: id,
                index: song.trackNumber, disc: song.discNumber, duration: song.duration,
                artwork: song.artwork?.url(width: 600, height: 600) ?? artwork
            )
        }
    }

    func libraryTrack(key: String) async throws -> PlexTrack? {
        guard let id = AppleMusicID.song(in: key) else { return nil }
        let stub = PlexTrack.appleMusic(id: id, title: "", artist: "")
        return libraryTrack(try await song(for: stub), in: await read())
    }

    func libraryItems(inPlaylist key: String) async throws -> [PlaylistItem] {
        let read = await read()
        guard let playlist = read.playlistsByKey[key] else { return [] }
        let full = try await playlist.with([.entries], preferredSource: .library)
        return (full.entries ?? []).compactMap { entry in
            guard case .song(let song)? = entry.item, let track = libraryTrack(song, in: read) else { return nil }
            return PlaylistItem(playlistItemID: nil, track: track)
        }
    }

    func librarySearch(_ query: String) async -> [PlexTrack] {
        let read = await read()
        guard !read.albums.isEmpty, !Self.isSample else { return [] }
        var request = MusicLibrarySearchRequest(term: query, types: [Song.self])
        request.limit = 25
        guard let songs = try? await request.response().songs else { return [] }
        return songs.compactMap { libraryTrack($0, in: read) }
    }

    /// A song met outside its album (a playlist entry, a search hit),
    /// with the album's key when the library has the album.
    func libraryTrack(_ song: Song, in read: AppleMusicLibraryRead) -> PlexTrack? {
        guard let id = Self.key(of: song) else { return nil }
        remember(song, as: id)
        let albumKey = song.albumTitle.flatMap { read.albumKeys[MusicMatch.key(artist: song.artistName, title: $0)] }
        return PlexTrack.appleMusic(
            id: id, title: song.title, artist: song.artistName,
            artistKey: AppleMusicID.artistKey(named: song.artistName),
            album: song.albumTitle,
            albumID: AppleMusicID.album(in: albumKey) ?? AppleMusicID.album(inSongURL: song.url),
            index: song.trackNumber, disc: song.discNumber, duration: song.duration,
            artwork: song.artwork?.url(width: 600, height: 600)
        )
    }

    /// A song the library has by an id the catalog doesn't know (`i.…`,
    /// an upload or a match with no catalog id).
    func librarySong(id: String) async throws -> Song? {
        var request = MusicLibraryRequest<Song>()
        request.filter(matching: \.id, equalTo: MusicItemID(id))
        return try await request.response().items.first
    }
}

#if DEBUG
extension AppleMusic.Sample {
    /// A made-up library for the simulator: two artists the server can't
    /// have, and one album by the server's first artist, so both kinds of
    /// artist page show.
    @MainActor static func library() -> AppleMusicLibraryRead {
        var read = AppleMusicLibraryRead(at: .now)
        var entries: [(String, String, Int)] = [
            ("Harbour Club", "Paper Lanterns", 2019), ("Harbour Club", "Night Ferry", 2022),
            ("Saltwater Hymnal", "Small Hours", 2016), ("Saltwater Hymnal", "A Borrowed Coat", 2024),
        ]
        if let shared = AppRuntime.shared.catalog.artists.first(where: { !$0.isAppleMusic }) {
            entries.append((shared.title, "Salt and Vinegar", 2021))
        }
        for (offset, entry) in entries.enumerated() {
            let album = PlexAlbum.appleMusic(
                id: "55\(offset)", title: entry.1, artist: entry.0,
                artistKey: AppleMusicID.artistKey(named: entry.0), year: entry.2, trackCount: 10,
                added: .now - Double(offset) * 86_400 * 20, lastPlayed: .now - Double(offset) * 86_400 * 3, plays: 12 - offset
            )
            read.albums.append(album)
            read.albumKeys[MusicMatch.key(artist: entry.0, title: entry.1)] = album.ratingKey
        }
        read.playlists = [PlexPlaylist(ratingKey: AppleMusicID.playlistKey("p.sample"), title: "Autumn Coziness", smart: true)]
        return read
    }
}
#endif
