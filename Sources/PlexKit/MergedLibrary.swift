import Foundation

/// A second collection read beside the server's (COL-117,
/// `notes/apple-music.md`): the listener's Apple Music library, as the
/// app's own shapes under `am` keys. PlexKit knows nothing of MusicKit;
/// the app implements this, and the tests a fake.
///
/// Everything comes back **unmatched**: an album's artist key is
/// `AppleMusicID.artistKey(named:)` whatever the server has, and nothing
/// is left out for being owned. `MergedLibrary` does both.
public protocol SecondaryLibrary: Sendable {
    /// Every album; empty when the source is switched off or refused.
    func albums() async -> [PlexAlbum]
    /// The artists it has portraits or dates for; an album's artist with
    /// no entry here is made from the album.
    func artists() async -> [PlexArtist]
    /// An album's songs by its `am-album:` key, in or out of the
    /// collection (a catalog album opened from search answers too).
    func tracks(inAlbum key: String) async throws -> [PlexTrack]
    func track(key: String) async throws -> PlexTrack?
    func playlists() async -> [PlexPlaylist]
    func items(inPlaylist key: String) async throws -> [PlaylistItem]
    /// Songs of the collection matching the query, as the server's own
    /// search matches: each word a prefix of a word in the title, the
    /// album or the artist.
    func searchTracks(_ query: String) async -> [PlexTrack]
    /// What an artist the collection holds nothing by plays, by their
    /// `am-artist:` key: a pick made from a suggestion.
    func topTracks(forArtist key: String) async -> [PlexTrack]
    /// The songs hearted in the collection, each marked a favorite.
    func favorites() async -> [PlexTrack]
    /// Hearts or unhearts a song by its `am:` key; throws when the
    /// collection refuses.
    func setFavorite(key: String, favorite: Bool) async throws
}

/// The server's library with a second collection folded in: one
/// `LibrarySource`, so the grids, the pages, the mixes, the car and Siri
/// read both without knowing there are two.
///
/// **The server's library is home.** An album it has is the one shown
/// (`MusicMatch`, by folded names), an artist it has keeps its own key
/// and takes the other collection's albums onto its page, and every
/// write, file and stream is the server's alone. The second collection's
/// items are told apart by their keys (`AppleMusicID`).
public actor MergedLibrary: LibrarySource {
    public nonisolated let primary: any LibrarySource
    private let secondary: any SecondaryLibrary
    private let section: String

    public init(primary: any LibrarySource, secondary: any SecondaryLibrary, section: String) {
        self.primary = primary
        self.secondary = secondary
        self.section = section
    }

    /// A write the second collection can't take: a heart, a playlist
    /// edit. The menus don't offer them; this is the backstop.
    public struct ReadOnly: Error {}

    // MARK: - The match

    /// The second collection as the merge shows it: owned albums out,
    /// artists the server has under the server's key.
    private struct Index {
        var albums: [PlexAlbum] = []
        /// Artists only the second collection has.
        var artists: [PlexArtist] = []
        /// Folded artist name → the server's rating key.
        var serverArtists: [String: String] = [:]
        var owned = MusicMatch.Owned()
    }

    private var index: Index?
    private var indexedFrom: (albums: [PlexAlbum], artists: [PlexArtist], extra: [PlexAlbum], portraits: [PlexArtist])?

    /// The index for the lists in hand, rebuilt only when one changed:
    /// folding every name is the cost, and the root reads on every
    /// revision.
    private func index(albums: [PlexAlbum]? = nil, artists: [PlexArtist]? = nil) async -> Index {
        let extra = await secondary.albums()
        guard !extra.isEmpty else {
            index = Index()
            indexedFrom = nil
            return Index()
        }
        let portraits = await secondary.artists()
        let serverAlbums: [PlexAlbum]
        if let albums { serverAlbums = albums }
        else if let known = indexedFrom?.albums { serverAlbums = known }
        else { serverAlbums = (try? await primary.albums(inSection: section)) ?? [] }
        let serverArtists: [PlexArtist]
        if let artists { serverArtists = artists }
        else if let known = indexedFrom?.artists { serverArtists = known }
        else { serverArtists = (try? await primary.artists(inSection: section)) ?? [] }

        if let index, let from = indexedFrom, from.albums == serverAlbums, from.artists == serverArtists,
           from.extra == extra, from.portraits == portraits {
            return index
        }
        var built = Index()
        built.owned = MusicMatch.Owned(albums: serverAlbums)
        for artist in serverArtists {
            let name = MusicMatch.key(artist.title)
            if !name.isEmpty, built.serverArtists[name] == nil { built.serverArtists[name] = artist.ratingKey }
        }
        // An artist the server lacks by name may still be there through
        // an album credit ("Artist & Guest" on one side only).
        for album in serverAlbums {
            guard let key = album.parentRatingKey, let title = album.parentTitle else { continue }
            let name = MusicMatch.key(title)
            if !name.isEmpty, built.serverArtists[name] == nil { built.serverArtists[name] = key }
        }
        let portraitsByKey = Dictionary(portraits.map { ($0.ratingKey, $0) }, uniquingKeysWith: { first, _ in first })
        var only: [String: PlexArtist] = [:]
        var order: [String] = []
        for album in extra {
            let artist = album.parentTitle ?? ""
            guard !built.owned.owns(album: album.title, artist: artist) else { continue }
            let rekeyed = rekey(album, with: built.serverArtists)
            built.albums.append(rekeyed)
            guard let key = rekeyed.parentRatingKey, AppleMusicID.isArtist(key) else { continue }
            if let known = only[key] {
                // The newest album dates the artist, as the server's does.
                only[key] = PlexArtist(
                    ratingKey: key, title: known.title, thumb: known.thumb,
                    addedAt: [known.addedAt, album.addedAt].compactMap { $0 }.max(),
                    lastViewedAt: [known.lastViewedAt, album.lastViewedAt].compactMap { $0 }.max(),
                    viewCount: (known.viewCount ?? 0) + (album.viewCount ?? 0)
                )
            } else {
                order.append(key)
                only[key] = PlexArtist(
                    ratingKey: key, title: artist, thumb: portraitsByKey[key]?.thumb ?? album.thumb,
                    addedAt: album.addedAt, lastViewedAt: album.lastViewedAt, viewCount: album.viewCount
                )
            }
        }
        built.artists = order.compactMap { only[$0] }
        index = built
        indexedFrom = (serverAlbums, serverArtists, extra, portraits)
        return built
    }

    private nonisolated func rekey(_ album: PlexAlbum, with serverArtists: [String: String]) -> PlexAlbum {
        guard let name = AppleMusicID.artistName(in: album.parentRatingKey) ?? album.parentTitle.map(MusicMatch.key),
              let key = serverArtists[name]
        else { return album }
        return album.appleMusic(artistKey: key)
    }

    private nonisolated func rekey(_ tracks: [PlexTrack], with serverArtists: [String: String]) -> [PlexTrack] {
        tracks.map { track in
            guard track.isAppleMusic,
                  let name = AppleMusicID.artistName(in: track.grandparentRatingKey)
                    ?? track.grandparentTitle.map(MusicMatch.key),
                  let key = serverArtists[name]
            else { return track }
            return track.appleMusic(artistKey: key)
        }
    }

    // MARK: - Lists

    public func musicSections() async throws -> [PlexSection] { try await primary.musicSections() }

    public func artists(inSection section: String) async throws -> [PlexArtist] {
        let own = try await primary.artists(inSection: section)
        return own + (await index(artists: own)).artists
    }

    public func albums(inSection section: String) async throws -> [PlexAlbum] {
        let own = try await primary.albums(inSection: section)
        return own + (await index(albums: own)).albums
    }

    public func playHistory(inSection section: String, since: Date) async throws -> [PlayHistoryEntry] {
        try await primary.playHistory(inSection: section, since: since)
    }

    public func albums(forArtist artistRatingKey: String, inSection section: String) async throws -> [PlexAlbum] {
        let extra = await index().albums.filter { $0.parentRatingKey == artistRatingKey }
        if AppleMusicID.isArtist(artistRatingKey) { return extra }
        return try await primary.albums(forArtist: artistRatingKey, inSection: section) + extra
    }

    public func tracks(inAlbum albumRatingKey: String) async throws -> [PlexTrack] {
        guard AppleMusicID.isAlbum(albumRatingKey) else { return try await primary.tracks(inAlbum: albumRatingKey) }
        return rekey(try await secondary.tracks(inAlbum: albumRatingKey), with: await index().serverArtists)
    }

    public func track(ratingKey: String) async throws -> PlexTrack? {
        guard AppleMusicID.isSong(ratingKey) else { return try await primary.track(ratingKey: ratingKey) }
        guard let track = try await secondary.track(key: ratingKey) else { return nil }
        return rekey([track], with: await index().serverArtists).first
    }

    public func tracks(forArtist artistRatingKey: String, inSection section: String) async throws -> [PlexTrack] {
        let index = await index()
        var extra: [PlexTrack] = []
        for album in index.albums where album.parentRatingKey == artistRatingKey {
            extra += rekey((try? await secondary.tracks(inAlbum: album.ratingKey)) ?? [], with: index.serverArtists)
        }
        if AppleMusicID.isArtist(artistRatingKey) {
            // Nothing of theirs in either library: their top songs.
            return extra.isEmpty ? await secondary.topTracks(forArtist: artistRatingKey) : extra
        }
        return try await primary.tracks(forArtist: artistRatingKey, inSection: section) + extra
    }

    /// The server's alone: the one caller is a mix with nothing picked,
    /// which no screen can make any more.
    public func tracks(inSection section: String) async throws -> [PlexTrack] {
        try await primary.tracks(inSection: section)
    }

    /// The server's hearts, then the second collection's, less the songs
    /// the server has: its copy is the one every list shows, so its heart
    /// is the one that counts.
    public func favoriteTracks(inSection section: String) async throws -> [PlexTrack] {
        let own = try await primary.favoriteTracks(inSection: section)
        let extra = await secondary.favorites()
        guard !extra.isEmpty else { return own }
        let index = await index()
        let kept = extra.filter {
            !index.owned.owns(song: $0.title, artist: $0.grandparentTitle ?? "", album: $0.parentTitle)
        }
        return own + rekey(kept, with: index.serverArtists)
    }

    public func searchTracks(inSection section: String, query: String) async throws -> [PlexTrack] {
        let own = try await primary.searchTracks(inSection: section, query: query)
        let index = await index()
        guard !index.albums.isEmpty else { return own }
        let extra = await secondary.searchTracks(query).filter {
            !index.owned.owns(song: $0.title, artist: $0.grandparentTitle ?? "", album: $0.parentTitle)
        }
        return own + rekey(extra, with: index.serverArtists)
    }

    /// The second collection's songs alone, for a search with no server.
    public func secondarySearch(_ query: String) async -> [PlexTrack] {
        let index = await index()
        guard !index.albums.isEmpty else { return [] }
        let extra = await secondary.searchTracks(query).filter {
            !index.owned.owns(song: $0.title, artist: $0.grandparentTitle ?? "", album: $0.parentTitle)
        }
        return rekey(extra, with: index.serverArtists)
    }

    // MARK: - Writes

    public func setFavorite(_ ratingKey: String, _ favorite: Bool) async throws {
        if AppleMusicID.isSong(ratingKey) { return try await secondary.setFavorite(key: ratingKey, favorite: favorite) }
        guard !AppleMusicID.isAny(ratingKey) else { throw ReadOnly() }
        try await primary.setFavorite(ratingKey, favorite)
    }

    // MARK: - Playlists

    public func playlists(inSection section: String) async throws -> [PlexPlaylist] {
        try await primary.playlists(inSection: section) + (await secondary.playlists())
    }

    public func items(inPlaylist ratingKey: String) async throws -> [PlaylistItem] {
        guard AppleMusicID.isPlaylist(ratingKey) else { return try await primary.items(inPlaylist: ratingKey) }
        let items = try await secondary.items(inPlaylist: ratingKey)
        let rekeyed = rekey(items.map(\.track), with: await index().serverArtists)
        return zip(items, rekeyed).map { PlaylistItem(playlistItemID: $0.playlistItemID, track: $1) }
    }

    /// A server playlist holds the server's tracks only.
    public func createPlaylist(title: String, trackKeys: [String]) async throws -> PlexPlaylist {
        try await primary.createPlaylist(title: title, trackKeys: trackKeys.filter { !AppleMusicID.isAny($0) })
    }

    public func add(trackKeys: [String], toPlaylist ratingKey: String) async throws -> Int {
        guard !AppleMusicID.isPlaylist(ratingKey) else { throw ReadOnly() }
        let own = trackKeys.filter { !AppleMusicID.isAny($0) }
        guard !own.isEmpty else { return 0 }
        return try await primary.add(trackKeys: own, toPlaylist: ratingKey)
    }

    public func remove(item playlistItemID: Int, fromPlaylist ratingKey: String) async throws {
        guard !AppleMusicID.isPlaylist(ratingKey) else { throw ReadOnly() }
        try await primary.remove(item: playlistItemID, fromPlaylist: ratingKey)
    }

    public func move(item playlistItemID: Int, after: Int?, inPlaylist ratingKey: String) async throws {
        guard !AppleMusicID.isPlaylist(ratingKey) else { throw ReadOnly() }
        try await primary.move(item: playlistItemID, after: after, inPlaylist: ratingKey)
    }

    public func renamePlaylist(_ ratingKey: String, title: String) async throws {
        guard !AppleMusicID.isPlaylist(ratingKey) else { throw ReadOnly() }
        try await primary.renamePlaylist(ratingKey, title: title)
    }

    public func deletePlaylist(_ ratingKey: String) async throws {
        guard !AppleMusicID.isPlaylist(ratingKey) else { throw ReadOnly() }
        try await primary.deletePlaylist(ratingKey)
    }

    // MARK: - Playback, the server's alone

    public func reportTimeline(_ track: PlexTrack, state: PlaybackState, time: Double, sessionIdentifier: String) async throws {
        guard !track.isAppleMusic else { return }
        try await primary.reportTimeline(track, state: state, time: time, sessionIdentifier: sessionIdentifier)
    }

    public nonisolated var serverIdentifier: String { primary.serverIdentifier }
    public nonisolated var isConnected: Bool { primary.isConnected }
    public nonisolated var serverURL: URL? { primary.serverURL }

    public nonisolated func streamURL(for track: PlexTrack, quality: StreamQuality, sessionIdentifier: String) -> URL? {
        primary.streamURL(for: track, quality: quality, sessionIdentifier: sessionIdentifier)
    }

    public nonisolated func trackSource(for track: PlexTrack, quality: StreamQuality) -> TrackSource? {
        primary.trackSource(for: track, quality: quality)
    }

    public nonisolated func artworkURL(_ thumb: String?, size: Int) -> URL? {
        primary.artworkURL(thumb, size: size)
    }

    public nonisolated func availability(of track: PlexTrack, quality: StreamQuality) -> Availability {
        primary.availability(of: track, quality: quality)
    }
}
