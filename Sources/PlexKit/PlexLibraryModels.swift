import Foundation

/// Everything the server returns is wrapped in one of these.
struct MediaContainerResponse<Item: Decodable & Sendable>: Decodable, Sendable {
    struct Container: Decodable, Sendable {
        let size: Int?
        /// On the answer to a playlist append: how many of the tracks
        /// sent were new to it. The server drops the rest silently.
        let leafCountAdded: Int?
        let metadata: [Item]?
        let directory: [Item]?

        enum CodingKeys: String, CodingKey {
            case size, leafCountAdded
            case metadata = "Metadata"
            case directory = "Directory"
        }
    }

    let mediaContainer: Container

    enum CodingKeys: String, CodingKey {
        case mediaContainer = "MediaContainer"
    }

    var items: [Item] { mediaContainer.metadata ?? mediaContainer.directory ?? [] }
}

/// A music library. Audiobooks also report type "artist", so a server can
/// have more than one and the user has to pick.
public struct PlexSection: Codable, Sendable, Identifiable, Hashable {
    public let key: String
    public let type: String
    public let title: String

    public var id: String { key }
    public var isMusic: Bool { type == "artist" }
}

public struct PlexArtist: Codable, Sendable, Identifiable, Hashable {
    public let ratingKey: String
    public let title: String
    public let thumb: String?
    /// Unix seconds when the artist entered the library.
    public let addedAt: Int?
    /// Unix seconds of the last play of anything by them.
    public let lastViewedAt: Int?
    /// Total track plays across the artist.
    public let viewCount: Int?

    public var id: String { ratingKey }

    public init(ratingKey: String, title: String, thumb: String? = nil,
                addedAt: Int? = nil, lastViewedAt: Int? = nil, viewCount: Int? = nil) {
        self.ratingKey = ratingKey
        self.title = title
        self.thumb = thumb
        self.addedAt = addedAt
        self.lastViewedAt = lastViewedAt
        self.viewCount = viewCount
    }
}

public struct PlexAlbum: Codable, Sendable, Identifiable, Hashable {
    public let ratingKey: String
    public let title: String
    public let parentRatingKey: String?
    public let parentTitle: String?
    public let year: Int?
    public let thumb: String?
    /// Unix seconds when the album entered the library.
    public let addedAt: Int?
    /// Unix seconds of the last time any track on it was played.
    public let lastViewedAt: Int?
    /// Total track plays across the album.
    public let viewCount: Int?
    /// Number of tracks. Only `/library/sections/{key}/albums` sends it;
    /// `all?type=9` leaves it out.
    public let leafCount: Int?
    /// `yyyy-MM-dd`, finer than `year` when the server has it.
    public let originallyAvailableAt: String?
    public let genres: [String]

    public var id: String { ratingKey }

    public init(
        ratingKey: String,
        title: String,
        parentRatingKey: String? = nil,
        parentTitle: String?,
        year: Int?,
        thumb: String?,
        addedAt: Int? = nil,
        lastViewedAt: Int? = nil,
        viewCount: Int? = nil,
        leafCount: Int? = nil,
        originallyAvailableAt: String? = nil,
        genres: [String] = []
    ) {
        self.ratingKey = ratingKey
        self.title = title
        self.parentRatingKey = parentRatingKey
        self.parentTitle = parentTitle
        self.year = year
        self.thumb = thumb
        self.addedAt = addedAt
        self.lastViewedAt = lastViewedAt
        self.viewCount = viewCount
        self.leafCount = leafCount
        self.originallyAvailableAt = originallyAvailableAt
        self.genres = genres
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = try c.decode(String.self, forKey: .ratingKey)
        title = try c.decode(String.self, forKey: .title)
        parentRatingKey = try c.decodeIfPresent(String.self, forKey: .parentRatingKey)
        parentTitle = try c.decodeIfPresent(String.self, forKey: .parentTitle)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        thumb = try c.decodeIfPresent(String.self, forKey: .thumb)
        addedAt = try c.decodeIfPresent(Int.self, forKey: .addedAt)
        lastViewedAt = try c.decodeIfPresent(Int.self, forKey: .lastViewedAt)
        viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount)
        leafCount = try c.decodeIfPresent(Int.self, forKey: .leafCount)
        originallyAvailableAt = try c.decodeIfPresent(String.self, forKey: .originallyAvailableAt)
        genres = try c.decodeIfPresent([PlexTag].self, forKey: .genres)?.map(\.tag) ?? []
    }

    /// The mirror of `init(from:)`, so a snapshot round-trips through the
    /// same shape the server sends: genres go back to `Genre: [{tag}]`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ratingKey, forKey: .ratingKey)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(parentRatingKey, forKey: .parentRatingKey)
        try c.encodeIfPresent(parentTitle, forKey: .parentTitle)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(thumb, forKey: .thumb)
        try c.encodeIfPresent(addedAt, forKey: .addedAt)
        try c.encodeIfPresent(lastViewedAt, forKey: .lastViewedAt)
        try c.encodeIfPresent(viewCount, forKey: .viewCount)
        try c.encodeIfPresent(leafCount, forKey: .leafCount)
        try c.encodeIfPresent(originallyAvailableAt, forKey: .originallyAvailableAt)
        try c.encode(genres.map(PlexTag.init), forKey: .genres)
    }

    enum CodingKeys: String, CodingKey {
        case ratingKey, title, parentRatingKey, parentTitle, year, thumb
        case addedAt, lastViewedAt, viewCount, leafCount, originallyAvailableAt
        case genres = "Genre"
    }
}

/// `{"tag": "Pop/Rock"}` — how Plex lists genres, styles and moods.
struct PlexTag: Codable, Sendable, Hashable {
    let tag: String
}

/// An artist's or an album's tags as its full record carries them
/// (`/library/metadata/{a,b,c}`): the section's lists leave the styles,
/// the moods and the similar artists out. What Autoplay ranks by
/// (`notes/autoplay.md`). Saved in the shape the server sends.
public struct ItemTags: Codable, Sendable, Hashable {
    public let ratingKey: String
    public let genres: [String]
    public let styles: [String]
    public let moods: [String]
    /// Artist names from the metadata agent, in the library or not.
    public let similar: [String]

    public init(ratingKey: String, genres: [String] = [], styles: [String] = [], moods: [String] = [], similar: [String] = []) {
        self.ratingKey = ratingKey
        self.genres = genres
        self.styles = styles
        self.moods = moods
        self.similar = similar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = try c.decode(String.self, forKey: .ratingKey)
        func tags(_ key: CodingKeys) -> [String] {
            ((try? c.decodeIfPresent([PlexTag].self, forKey: key)) ?? nil)?.map(\.tag) ?? []
        }
        genres = tags(.genres)
        styles = tags(.styles)
        moods = tags(.moods)
        similar = tags(.similar)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ratingKey, forKey: .ratingKey)
        try c.encode(genres.map(PlexTag.init), forKey: .genres)
        try c.encode(styles.map(PlexTag.init), forKey: .styles)
        try c.encode(moods.map(PlexTag.init), forKey: .moods)
        try c.encode(similar.map(PlexTag.init), forKey: .similar)
    }

    enum CodingKeys: String, CodingKey {
        case ratingKey
        case genres = "Genre", styles = "Style", moods = "Mood", similar = "Similar"
    }
}

public struct PlexTrack: Codable, Sendable, Identifiable, Hashable {
    public let ratingKey: String
    public let title: String
    public let index: Int?
    /// Milliseconds.
    public let duration: Int?
    /// The artist's ratingKey; matches `PlexAlbum.parentRatingKey`.
    public let grandparentRatingKey: String?
    public let grandparentTitle: String?
    /// The album's ratingKey; matches `PlexAlbum.ratingKey`.
    public let parentRatingKey: String?
    public let parentTitle: String?
    /// The disc number. Plex numbers discs from 1 and sends it for every
    /// track, single-disc albums included.
    public let parentIndex: Int?
    /// The track's own artist when it differs from the album artist — the
    /// credited artist on a compilation, or a featured guest. Plex reuses the
    /// `originalTitle` field for this and omits it otherwise.
    public let originalTitle: String?
    public let thumb: String?
    /// Plex's 0–10 star scale; absent when never rated.
    public let userRating: Double?
    /// Unix seconds of the last rating change; absent when never rated.
    /// Orders the Favorites page newest heart first.
    public let lastRatedAt: Int?
    /// `plex://track/…` for a track the metadata agent matched, the same
    /// on every server that holds the recording; `local://{ratingKey}`
    /// for one it didn't. Absent on lists saved before it was read.
    public let guid: String?
    /// Set once the server's sonic analysis has run on the track (Plex
    /// Pass, and switched on per library). Absent otherwise.
    public let musicAnalysisVersion: LooseInt?
    /// Plays and skips of the track, and Unix seconds of the last play:
    /// what Autoplay reads to lean a little towards the played. The server
    /// leaves each out at zero, and a list saved before they were read
    /// carries none, which reads as never played.
    public let viewCount: Int?
    public let skipCount: Int?
    public let lastViewedAt: Int?
    public let media: [PlexMedia]?

    public var id: String { ratingKey }

    /// Whether the server can answer `nearest` for this track. Any
    /// version counts, so a later analysis doesn't hide the feature.
    public var hasSonicAnalysis: Bool { (musicAnalysisVersion?.value ?? 0) > 0 }

    /// What on-device analysis is filed under: the Plex GUID, so two
    /// servers with the same recording share it, or failing a match the
    /// server's own item.
    public func analysisKey(server: String) -> String {
        if let guid, guid.hasPrefix("plex://") { return guid }
        return localAnalysisKey(server: server)
    }

    /// The server's own name for the track, which every copy of it has:
    /// a list saved before the GUID was read carries none, and has to
    /// find what was filed under it all the same.
    public func localAnalysisKey(server: String) -> String {
        "\(server)/\(ratingKey)"
    }

    /// The credited artist when it differs from the album artist, else nil.
    public var trackArtist: String? {
        guard let originalTitle, !originalTitle.isEmpty, originalTitle != grandparentTitle else { return nil }
        return originalTitle
    }

    /// The app treats ratings as binary: a full 10 is a favorite, anything else is
    /// not. Lower stars set by other clients are deliberately not favorites.
    public var isFavorite: Bool { (userRating ?? 0) >= 10 }

    /// The file to stream. Direct play only — every track in the library
    /// decodes natively on iOS, so there is no transcode fallback yet.
    public var part: PlexPart? { media?.first?.parts?.first }

    public var durationSeconds: Double? {
        duration.map { Double($0) / 1000 }
    }

    enum CodingKeys: String, CodingKey {
        case ratingKey, title, index, duration, grandparentRatingKey, grandparentTitle
        case parentRatingKey, parentTitle, parentIndex, originalTitle, thumb, userRating, lastRatedAt
        case guid, musicAnalysisVersion, viewCount, skipCount, lastViewedAt
        case media = "Media"
    }
}

/// An integer the server may send as a number or as a numeric string
/// (`hasThumbnail` is `"1"`), for a field no fixture has captured yet.
/// Anything else decodes as nil rather than failing the whole list.
public struct LooseInt: Codable, Sendable, Hashable {
    public let value: Int?

    public init(_ value: Int?) { self.value = value }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) {
            value = number
        } else if let text = try? container.decode(String.self) {
            value = Int(text)
        } else {
            value = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

extension PlexTrack {
    /// Artist, then album: the grouping every shuffle in the app spreads by.
    public static let shuffleGrouping: [@Sendable (PlexTrack) -> String] =
        [{ $0.grandparentRatingKey ?? "" }, { $0.parentRatingKey ?? "" }]
}

extension Array where Element == PlexTrack {
    /// Spread-shuffled by artist, then album. See `SpreadShuffle.swift`.
    public func spreadShuffled() -> [PlexTrack] {
        spreadShuffled(by: PlexTrack.shuffleGrouping)
    }

    /// Albums in a spread-shuffled order by artist, each played front to
    /// back in disc and track order. See `albumShuffled(album:artist:)`.
    public func albumShuffled() -> [PlexTrack] {
        sorted { ($0.parentIndex ?? 0, $0.index ?? 0) < ($1.parentIndex ?? 0, $1.index ?? 0) }
            .albumShuffled(album: { $0.parentRatingKey ?? "" }, artist: { $0.grandparentRatingKey ?? "" })
    }
}

/// One entry of `/playlists?playlistType=audio`. `composite` is a server
/// path the photo transcoder renders as a grid of covers, and its stamp
/// changes with every edit, so the tile's art refetches by path alone.
public struct PlexPlaylist: Codable, Sendable, Identifiable, Hashable {
    public let ratingKey: String
    public let title: String
    public let summary: String?
    /// A saved filter: the items are the server's and can't be edited.
    public let smart: Bool
    public let composite: String?
    /// Milliseconds, the whole playlist. Stale for a smart playlist
    /// (measured off by up to half), so the app shows it only for a
    /// regular one. Absent, like `composite`, when the playlist is empty.
    public let duration: Int?
    public let leafCount: Int?
    public let addedAt: Int?
    public let updatedAt: Int?
    public let lastViewedAt: Int?
    public let viewCount: Int?

    public var id: String { ratingKey }

    public init(
        ratingKey: String,
        title: String,
        summary: String? = nil,
        smart: Bool = false,
        composite: String? = nil,
        duration: Int? = nil,
        leafCount: Int? = nil,
        addedAt: Int? = nil,
        updatedAt: Int? = nil,
        lastViewedAt: Int? = nil,
        viewCount: Int? = nil
    ) {
        self.ratingKey = ratingKey
        self.title = title
        self.summary = summary
        self.smart = smart
        self.composite = composite
        self.duration = duration
        self.leafCount = leafCount
        self.addedAt = addedAt
        self.updatedAt = updatedAt
        self.lastViewedAt = lastViewedAt
        self.viewCount = viewCount
    }

    /// `smart` is a real JSON bool on the wire, unlike `hasThumbnail`;
    /// a playlist saved before it was read decodes as regular.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = try c.decode(String.self, forKey: .ratingKey)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        smart = try c.decodeIfPresent(Bool.self, forKey: .smart) ?? false
        composite = try c.decodeIfPresent(String.self, forKey: .composite)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        leafCount = try c.decodeIfPresent(Int.self, forKey: .leafCount)
        addedAt = try c.decodeIfPresent(Int.self, forKey: .addedAt)
        updatedAt = try c.decodeIfPresent(Int.self, forKey: .updatedAt)
        lastViewedAt = try c.decodeIfPresent(Int.self, forKey: .lastViewedAt)
        viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount)
    }

    enum CodingKeys: String, CodingKey {
        case ratingKey, title, summary, smart, composite, duration, leafCount
        case addedAt, updatedAt, lastViewedAt, viewCount
    }
}

/// A track's place in a playlist. `playlistItemID` is what removal and
/// reordering address on a regular playlist, and the row identity there;
/// a smart playlist's items have none (measured), and the page keys
/// those rows by position. The track stays a plain `PlexTrack` so the
/// queue, hearts and downloads keep comparing tracks by value.
public struct PlaylistItem: Codable, Sendable, Hashable {
    public let playlistItemID: Int?
    public let track: PlexTrack

    public init(playlistItemID: Int?, track: PlexTrack) {
        self.playlistItemID = playlistItemID
        self.track = track
    }

    /// Both come off the same JSON object: the item id beside the track's
    /// own keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playlistItemID = try c.decodeIfPresent(Int.self, forKey: .playlistItemID)
        track = try PlexTrack(from: decoder)
    }

    /// The track's keys then the id, so a saved item list round-trips
    /// through the same shape the server sends.
    public func encode(to encoder: Encoder) throws {
        try track.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(playlistItemID, forKey: .playlistItemID)
    }

    enum CodingKeys: String, CodingKey {
        case playlistItemID
    }
}

public struct PlexMedia: Codable, Sendable, Hashable {
    public let audioCodec: String?
    public let container: String?
    public let bitrate: Int?
    public let parts: [PlexPart]?

    enum CodingKeys: String, CodingKey {
        case audioCodec, container, bitrate
        case parts = "Part"
    }
}

public struct PlexPart: Codable, Sendable, Hashable {
    public let key: String
    public let container: String?
    public let size: Int?

    public init(key: String, container: String? = nil, size: Int? = nil) {
        self.key = key
        self.container = container
        self.size = size
    }

    /// The name the track cache files this part under, before the
    /// extension: `/library/parts/1017/1746246593/file.flac` →
    /// `1017-1746246593`. The second segment is the file's modification
    /// stamp, so the name changes when the file is replaced and a cached
    /// copy never needs revalidating. Every copy of the part, the original
    /// and any transcoded one, shares this stem; `cacheFileName(quality:)`
    /// tells them apart. Only that exact shape is accepted; anything else
    /// is nil and the track streams.
    public var cacheKey: String? {
        parsedKey.map { "\($0.id)-\($0.stamp)" }
    }

    /// The original file's extension, kept because AVFoundation sniffs the
    /// container from it first.
    public var fileExtension: String? { parsedKey.map { String($0.ext) } }

    private var parsedKey: (id: Substring, stamp: Substring, ext: Substring)? {
        let segments = key.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 6, segments[0].isEmpty,
              segments[1] == "library", segments[2] == "parts",
              segments[3].allSatisfy(\.isNumber), !segments[3].isEmpty,
              segments[4].allSatisfy(\.isNumber), !segments[4].isEmpty
        else { return nil }
        let name = segments[5]
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex,
              name.index(after: dot) != name.endIndex
        else { return nil }
        let ext = name[name.index(after: dot)...]
        guard ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return (segments[3], segments[4], ext)
    }

    /// `server/1017-1746246593`: the path the track cache keys this part
    /// under, whatever quality the copy on disk is. Nil when the part key
    /// isn't cacheable.
    public func cachePath(server: String) -> String? {
        cacheKey.map { "\(server)/\($0)" }
    }

    /// The file a copy at `quality` is stored as: `1017-1746246593.flac`
    /// for the original, `1017-1746246593-q128.mp3` for one the server's
    /// download queue transcoded, which is MP3 whatever is asked for.
    public func cacheFileName(quality: StreamQuality) -> String? {
        guard let key = cacheKey, let ext = fileExtension else { return nil }
        guard let bitrate = quality.bitrate else { return "\(key).\(ext)" }
        return "\(key)-q\(bitrate).mp3"
    }

    /// `server/<cacheFileName>`.
    public func cachePath(server: String, quality: StreamQuality) -> String? {
        cacheFileName(quality: quality).map { "\(server)/\($0)" }
    }
}

/// One copy of a part file the track cache can fetch: the original through
/// `request`, which carries the token in a header so nothing secret ends up
/// in a path on disk, or an MP3 under a bitrate cap through the server's
/// download queue (`queueJob`). The cache keys every copy under
/// `server/cacheKey` and files the one fetched under its own name.
public struct TrackSource: Sendable, Hashable {
    /// `PlexServer.machineIdentifier`, so part ids from different servers
    /// can't collide.
    public let server: String
    public let part: PlexPart
    /// `GET` for the part file as stored.
    public let request: URLRequest
    /// The copy wanted. Anything but `.original` goes through `queueJob`.
    public let quality: StreamQuality
    /// What the download queue needs for a transcoded copy; nil for the
    /// original, and the cache fetches the original when it is missing.
    public let queueJob: DownloadQueueJob?

    public init(
        server: String,
        part: PlexPart,
        request: URLRequest,
        quality: StreamQuality = .original,
        queueJob: DownloadQueueJob? = nil
    ) {
        self.server = server
        self.part = part
        self.request = request
        self.quality = quality.bitrate == nil || queueJob == nil ? .original : quality
        self.queueJob = self.quality == .original ? nil : queueJob
    }

    /// The part's size at scan time, a fallback integrity check for the
    /// original only: a transcoded copy has no size but what the server
    /// says it is sending.
    public var expectedSize: Int? { quality == .original ? part.size : nil }

    /// `server/1017-1746246593`; nil when the part key isn't cacheable.
    public var cachePath: String? {
        part.cachePath(server: server)
    }

    /// `server/1017-1746246593-q128.mp3`: where this copy lands.
    public var filePath: String? {
        part.cachePath(server: server, quality: quality)
    }

    /// The same part as stored, for when the queue won't transcode it.
    public var original: TrackSource {
        TrackSource(server: server, part: part, request: request)
    }
}

/// How a track leaves the server: the part file as stored, or the server's
/// transcoder under a bitrate cap, AAC over HLS for a stream and MP3 for a
/// download. Two per-device settings use it, the streaming quality and the
/// download quality, each kept in `UserDefaults` under the raw value; a new
/// case is a new raw value, not a migration. A file on disk plays as it is.
public enum StreamQuality: String, CaseIterable, Sendable {
    case original
    case kbps320, kbps192, kbps128

    /// Target bitrate in kbps; nil plays the part file untouched.
    public var bitrate: Int? {
        switch self {
        case .original: nil
        case .kbps320: 320
        case .kbps192: 192
        case .kbps128: 128
        }
    }

    public init?(bitrate: Int) {
        guard let match = Self.allCases.first(where: { $0.bitrate == bitrate }) else { return nil }
        self = match
    }

    public var label: String {
        switch self {
        case .original: "Original"
        case .kbps320: "320 kbps"
        case .kbps192: "192 kbps"
        case .kbps128: "128 kbps"
        }
    }

    /// Whether a copy at this quality is as good as one asked for at
    /// `other`: the original is as good as anything, and a higher cap as
    /// good as a lower one. A file on disk that satisfies the ask plays
    /// instead of fetching again.
    public func satisfies(_ other: StreamQuality) -> Bool {
        (bitrate ?? .max) >= (other.bitrate ?? .max)
    }
}

/// Everything the browse root needs with no server. Written after every
/// successful online load, read when discovery fails. Nothing secret in it:
/// `thumb` and `part.key` are server-relative paths.
public struct LibrarySnapshot: Codable, Sendable, Equatable {
    /// `PlexServer.machineIdentifier`.
    public let server: String
    public let serverName: String
    public let sections: [PlexSection]
    public let section: PlexSection
    public let albums: [PlexAlbum]
    public let artists: [PlexArtist]
    public let favorites: [PlexTrack]
    /// The section's recent plays, so On Rotation ranks the same offline.
    public let history: [PlayHistoryEntry]
    /// The section's playlists as last listed, for the Playlists subject.
    public let playlists: [PlexPlaylist]
    public let savedAt: Date
    /// The connection the snapshot was taken over, so offline artwork can
    /// ask the image cache for the same URLs it saw online. No token.
    public let baseURL: URL?

    public init(
        server: String,
        serverName: String,
        sections: [PlexSection],
        section: PlexSection,
        albums: [PlexAlbum],
        artists: [PlexArtist],
        favorites: [PlexTrack],
        history: [PlayHistoryEntry] = [],
        playlists: [PlexPlaylist] = [],
        savedAt: Date = Date(),
        baseURL: URL? = nil
    ) {
        self.server = server
        self.serverName = serverName
        self.sections = sections
        self.section = section
        self.albums = albums
        self.artists = artists
        self.favorites = favorites
        self.history = history
        self.playlists = playlists
        self.savedAt = savedAt
        self.baseURL = baseURL
    }

    /// Snapshots written before `history` or `playlists` existed still
    /// load, with none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server = try c.decode(String.self, forKey: .server)
        serverName = try c.decode(String.self, forKey: .serverName)
        sections = try c.decode([PlexSection].self, forKey: .sections)
        section = try c.decode(PlexSection.self, forKey: .section)
        albums = try c.decode([PlexAlbum].self, forKey: .albums)
        artists = try c.decode([PlexArtist].self, forKey: .artists)
        favorites = try c.decode([PlexTrack].self, forKey: .favorites)
        history = try c.decodeIfPresent([PlayHistoryEntry].self, forKey: .history) ?? []
        playlists = try c.decodeIfPresent([PlexPlaylist].self, forKey: .playlists) ?? []
        savedAt = try c.decode(Date.self, forKey: .savedAt)
        baseURL = try c.decodeIfPresent(URL.self, forKey: .baseURL)
    }
}

/// One track play from `/status/sessions/history/all`. The album and
/// artist arrive as `key` paths (`/library/metadata/3144`), not rating
/// keys, so they're reduced to the last path component on decode.
public struct PlayHistoryEntry: Codable, Sendable, Equatable {
    /// Rating key of the album; nil for a play the server no longer
    /// attributes to one, which happens after an album is re-matched.
    public let albumRatingKey: String?
    public let artistRatingKey: String?
    /// Unix seconds.
    public let viewedAt: Int

    public init(albumRatingKey: String?, artistRatingKey: String? = nil, viewedAt: Int) {
        self.albumRatingKey = albumRatingKey
        self.artistRatingKey = artistRatingKey
        self.viewedAt = viewedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // The snapshot round-trips the reduced form; the server sends paths.
        if let key = try c.decodeIfPresent(String.self, forKey: .albumRatingKey) {
            albumRatingKey = key
            artistRatingKey = try c.decodeIfPresent(String.self, forKey: .artistRatingKey)
        } else {
            albumRatingKey = try c.decodeIfPresent(String.self, forKey: .parentKey).map(Self.ratingKey)
            artistRatingKey = try c.decodeIfPresent(String.self, forKey: .grandparentKey).map(Self.ratingKey)
        }
        viewedAt = try c.decode(Int.self, forKey: .viewedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(albumRatingKey, forKey: .albumRatingKey)
        try c.encodeIfPresent(artistRatingKey, forKey: .artistRatingKey)
        try c.encode(viewedAt, forKey: .viewedAt)
    }

    private static func ratingKey(_ path: String) -> String {
        String(path.split(separator: "/").last ?? Substring(path))
    }

    enum CodingKeys: String, CodingKey {
        case albumRatingKey, artistRatingKey, viewedAt, parentKey, grandparentKey
    }
}
