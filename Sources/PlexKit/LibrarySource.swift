import Foundation

/// What the browse screens and the player need from a library. The app
/// holds a `CachedLibrary`, which answers from its saved copies and the
/// server behind them; `PlexLibrary` is the server alone and conforms for
/// the live tests. Views hold `any LibrarySource`.
public protocol LibrarySource: Sendable {
    var serverIdentifier: String { get }
    /// Whether a server is attached: writes work, a miss can be fetched,
    /// and a stream URL exists. Saved copies and files on disk serve
    /// either way.
    var isConnected: Bool { get }
    /// The attached server's address, nil with none: the player compares
    /// it with the address an item loaded from.
    var serverURL: URL? { get }
    func musicSections() async throws -> [PlexSection]
    func artists(inSection section: String) async throws -> [PlexArtist]
    func albums(inSection section: String) async throws -> [PlexAlbum]
    /// Track plays in the section since `since`, for the On Rotation view.
    func playHistory(inSection section: String, since: Date) async throws -> [PlayHistoryEntry]
    func albums(forArtist artistRatingKey: String, inSection section: String) async throws -> [PlexAlbum]
    func tracks(inAlbum albumRatingKey: String) async throws -> [PlexTrack]
    /// One track by rating key, for an id Siri hands back; nil when the
    /// server has no such item, or offline when it has no file.
    func track(ratingKey: String) async throws -> PlexTrack?
    func tracks(forArtist artistRatingKey: String, inSection section: String) async throws -> [PlexTrack]
    /// Every track in the section, for a mix with nothing picked.
    func tracks(inSection section: String) async throws -> [PlexTrack]
    func favoriteTracks(inSection section: String) async throws -> [PlexTrack]
    /// Tracks for the search page: the server's title filter, which
    /// matches a word prefix in the title, the album or the artist.
    func searchTracks(inSection section: String, query: String) async throws -> [PlexTrack]
    /// The server's sonically nearest tracks, closest first; empty when
    /// the track has no analysis, `.offline` with no server. Never saved.
    func nearest(toTrack ratingKey: String, limit: Int, maxDistance: Double) async throws -> [PlexTrack]
    /// Every artist's and every album's styles, moods and similar
    /// artists, which Autoplay ranks by (`notes/autoplay.md`).
    func artistTags(inSection section: String) async throws -> [ItemTags]
    func albumTags(inSection section: String) async throws -> [ItemTags]
    func setFavorite(_ ratingKey: String, _ favorite: Bool) async throws
    /// The section's playlists and one playlist's items; offline, the
    /// snapshot's list and the saved items of any playlist browsed.
    func playlists(inSection section: String) async throws -> [PlexPlaylist]
    func items(inPlaylist ratingKey: String) async throws -> [PlaylistItem]
    /// The playlist writes, all refused offline like `setFavorite`.
    func createPlaylist(title: String, trackKeys: [String]) async throws -> PlexPlaylist
    /// Returns how many of the tracks were new to the playlist.
    func add(trackKeys: [String], toPlaylist ratingKey: String) async throws -> Int
    func remove(item playlistItemID: Int, fromPlaylist ratingKey: String) async throws
    /// After `after`, or at the top with none.
    func move(item playlistItemID: Int, after: Int?, inPlaylist ratingKey: String) async throws
    func renamePlaylist(_ ratingKey: String, title: String) async throws
    func deletePlaylist(_ ratingKey: String) async throws
    func reportTimeline(_ track: PlexTrack, state: PlaybackState, time: Double, sessionIdentifier: String) async throws
    /// Synchronous: the player picks an item URL without hopping actors.
    /// `sessionIdentifier` names the transcode session when `quality` asks
    /// for one, and is unused for `.original`.
    func streamURL(for track: PlexTrack, quality: StreamQuality, sessionIdentifier: String) -> URL?
    /// The same track for the cache to download at `quality`; nil offline
    /// or when the part isn't cacheable.
    func trackSource(for track: PlexTrack, quality: StreamQuality) -> TrackSource?
    func artworkURL(_ thumb: String?, size: Int) -> URL?
    /// The one answer to whether and how a track plays right now, for the
    /// player, the rows, the car and Siri alike. Synchronous, like
    /// `streamURL`.
    func availability(of track: PlexTrack, quality: StreamQuality) -> Availability
}

/// How a track can play right now. A file on disk comes first: one as
/// good as the quality asked for, a pinned one as it is, and with no
/// server anything on disk. Then the server's stream. Then nothing: no
/// part, or no file and no server.
public enum Availability: Equatable, Sendable {
    case local(URL)
    case stream
    case none
}

extension LibrarySource {
    /// The part file as stored.
    public func streamURL(for track: PlexTrack) -> URL? {
        streamURL(for: track, quality: .original, sessionIdentifier: "")
    }

    /// Fifty within a distance of 0.25.
    public func nearest(toTrack ratingKey: String) async throws -> [PlexTrack] {
        try await nearest(toTrack: ratingKey, limit: 50, maxDistance: 0.25)
    }

    /// The part file as stored, for the cache.
    public func trackSource(for track: PlexTrack) -> TrackSource? {
        trackSource(for: track, quality: .original)
    }

    /// Whether the track plays at all: a file on disk, or a server to
    /// stream from. The quality is beside the point for a yes or no.
    public func canPlay(_ track: PlexTrack) -> Bool {
        availability(of: track, quality: .original) != .none
    }

    /// List-cell size, the default every grid uses. A tile is ~110pt on a
    /// 3x phone, so 200px was upscaled and read blurry; 400 covers that
    /// and a 150pt tile on a 2x iPad.
    public func artworkURL(_ thumb: String?) -> URL? {
        artworkURL(thumb, size: 400)
    }
}

extension PlexLibrary: LibrarySource {
    public nonisolated var isConnected: Bool { true }
    public nonisolated var serverURL: URL? { baseURL }

    /// The server alone knows no files.
    public nonisolated func availability(of track: PlexTrack, quality: StreamQuality) -> Availability {
        track.part == nil ? .none : .stream
    }
}
