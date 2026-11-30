import Foundation
import Testing
@testable import PlexKit

/// The server's side of a merge: two lists and nothing else.
private struct FakeServer: LibrarySource {
    var artistList: [PlexArtist] = []
    var albumList: [PlexAlbum] = []
    struct Unused: Error {}

    var serverIdentifier: String { "server" }
    var isConnected: Bool { true }
    var serverURL: URL? { nil }
    func musicSections() async throws -> [PlexSection] { [] }
    func artists(inSection section: String) async throws -> [PlexArtist] { artistList }
    func albums(inSection section: String) async throws -> [PlexAlbum] { albumList }
    func playHistory(inSection section: String, since: Date) async throws -> [PlayHistoryEntry] { [] }
    func albums(forArtist artistRatingKey: String, inSection section: String) async throws -> [PlexAlbum] {
        albumList.filter { $0.parentRatingKey == artistRatingKey }
    }
    func tracks(inAlbum albumRatingKey: String) async throws -> [PlexTrack] { throw Unused() }
    func track(ratingKey: String) async throws -> PlexTrack? { nil }
    func tracks(forArtist artistRatingKey: String, inSection section: String) async throws -> [PlexTrack] { [] }
    func tracks(inSection section: String) async throws -> [PlexTrack] { [] }
    func favoriteTracks(inSection section: String) async throws -> [PlexTrack] { [] }
    func searchTracks(inSection section: String, query: String) async throws -> [PlexTrack] { [] }
    func setFavorite(_ ratingKey: String, _ favorite: Bool) async throws {}
    func playlists(inSection section: String) async throws -> [PlexPlaylist] { [PlexPlaylist(ratingKey: "9", title: "Server List")] }
    func items(inPlaylist ratingKey: String) async throws -> [PlaylistItem] { [] }
    func createPlaylist(title: String, trackKeys: [String]) async throws -> PlexPlaylist { throw Unused() }
    func add(trackKeys: [String], toPlaylist ratingKey: String) async throws -> Int { trackKeys.count }
    func remove(item playlistItemID: Int, fromPlaylist ratingKey: String) async throws {}
    func move(item playlistItemID: Int, after: Int?, inPlaylist ratingKey: String) async throws {}
    func renamePlaylist(_ ratingKey: String, title: String) async throws {}
    func deletePlaylist(_ ratingKey: String) async throws {}
    func reportTimeline(_ track: PlexTrack, state: PlaybackState, time: Double, sessionIdentifier: String) async throws {}
    func streamURL(for track: PlexTrack, quality: StreamQuality, sessionIdentifier: String) -> URL? { nil }
    func trackSource(for track: PlexTrack, quality: StreamQuality) -> TrackSource? { nil }
    func artworkURL(_ thumb: String?, size: Int) -> URL? { nil }
    func availability(of track: PlexTrack, quality: StreamQuality) -> Availability { .none }
}

private struct FakeAppleMusic: SecondaryLibrary {
    var albumList: [PlexAlbum] = []

    static func album(_ id: String, _ title: String, by artist: String) -> PlexAlbum {
        .appleMusic(id: id, title: title, artist: artist, artistKey: AppleMusicID.artistKey(named: artist), trackCount: 2)
    }

    func albums() async -> [PlexAlbum] { albumList }
    func artists() async -> [PlexArtist] { [] }
    func tracks(inAlbum key: String) async throws -> [PlexTrack] {
        guard let album = albumList.first(where: { $0.ratingKey == key }), let id = album.appleMusicID else { return [] }
        return (1...2).map {
            .appleMusic(id: "\(id)\($0)", title: "Song \($0)", artist: album.parentTitle ?? "",
                        artistKey: album.parentRatingKey, album: album.title, albumID: id, index: $0)
        }
    }
    func track(key: String) async throws -> PlexTrack? { nil }
    func playlists() async -> [PlexPlaylist] { [PlexPlaylist(ratingKey: AppleMusicID.playlistKey("p.1"), title: "Road", smart: true)] }
    func items(inPlaylist key: String) async throws -> [PlaylistItem] { [] }
    func searchTracks(_ query: String) async -> [PlexTrack] { [] }
    func topTracks(forArtist key: String) async -> [PlexTrack] {
        [.appleMusic(id: "900", title: "Top Song", artist: AppleMusicID.artistName(in: key) ?? "", artistKey: key)]
    }
    var hearted: [PlexTrack] = []
    func favorites() async -> [PlexTrack] { hearted.map { $0.appleMusicFavorite() } }
    func setFavorite(key: String, favorite: Bool) async throws {}
}

@Suite("Merged library")
struct MergedLibraryTests {
    private static func merged() -> MergedLibrary {
        let server = FakeServer(
            artistList: [PlexArtist(ratingKey: "1", title: "Big Star")],
            albumList: [PlexAlbum(ratingKey: "10", title: "#1 Record", parentRatingKey: "1", parentTitle: "Big Star", year: 1972, thumb: nil)]
        )
        let music = FakeAppleMusic(albumList: [
            FakeAppleMusic.album("100", "#1 Record (Remastered)", by: "Big Star"),
            FakeAppleMusic.album("101", "Radio City", by: "Big Star"),
            FakeAppleMusic.album("200", "After Laughter", by: "Paramore"),
        ])
        return MergedLibrary(primary: server, secondary: music, section: "1")
    }

    @Test func theServersAlbumWins() async throws {
        let albums = try await Self.merged().albums(inSection: "1")
        #expect(albums.map(\.ratingKey) == ["10", "am-album:101", "am-album:200"])
    }

    @Test func aSharedArtistKeepsTheServersKey() async throws {
        let library = Self.merged()
        let albums = try await library.albums(inSection: "1")
        #expect(albums.first { $0.ratingKey == "am-album:101" }?.parentRatingKey == "1")
        #expect(try await library.albums(forArtist: "1", inSection: "1").map(\.title) == ["#1 Record", "Radio City"])
        let tracks = try await library.tracks(inAlbum: "am-album:101")
        #expect(tracks.count == 2)
        #expect(tracks.allSatisfy { $0.grandparentRatingKey == "1" && $0.isAppleMusic })
    }

    @Test func anArtistOnlyAppleMusicHasIsListedOnce() async throws {
        let library = Self.merged()
        let artists = try await library.artists(inSection: "1")
        #expect(artists.map(\.ratingKey) == ["1", "am-artist:paramore"])
        #expect(artists.last?.title == "Paramore")
        #expect(try await library.albums(forArtist: "am-artist:paramore", inSection: "1").map(\.title) == ["After Laughter"])
        #expect(try await library.tracks(forArtist: "am-artist:paramore", inSection: "1").count == 2)
        // The shared artist's page plays both sides.
        #expect(try await library.tracks(forArtist: "1", inSection: "1").map(\.parentTitle) == ["Radio City", "Radio City"])
    }

    @Test func playlistsJoinAndStayReadOnly() async throws {
        let library = Self.merged()
        #expect(try await library.playlists(inSection: "1").map(\.title) == ["Server List", "Road"])
        await #expect(throws: MergedLibrary.ReadOnly.self) {
            try await library.renamePlaylist("am-playlist:p.1", title: "x")
        }
        // A server playlist takes the server's tracks alone.
        #expect(try await library.add(trackKeys: ["am:1", "55"], toPlaylist: "9") == 1)
        // A heart on a song goes to the collection it is from.
        try await library.setFavorite("am:1", true)
        await #expect(throws: MergedLibrary.ReadOnly.self) { try await library.setFavorite("am-album:101", true) }
    }

    @Test func anArtistInNeitherLibraryPlaysTheirTopSongs() async throws {
        let library = Self.merged()
        #expect(try await library.tracks(forArtist: "am-artist:wilco", inSection: "1").map(\.title) == ["Top Song"])
        // One the collection has albums by plays those.
        #expect(try await library.tracks(forArtist: "am-artist:paramore", inSection: "1").count == 2)
    }

    @Test func heartsJoinLessTheSongsTheServerHas() async throws {
        var music = FakeAppleMusic(albumList: [
            FakeAppleMusic.album("100", "#1 Record (Remastered)", by: "Big Star"),
            FakeAppleMusic.album("101", "Radio City", by: "Big Star"),
        ])
        music.hearted = [
            .appleMusic(id: "1", title: "Thirteen", artist: "Big Star", album: "#1 Record (Remastered)", albumID: "100"),
            .appleMusic(id: "2", title: "September Gurls", artist: "Big Star",
                        artistKey: AppleMusicID.artistKey(named: "Big Star"), album: "Radio City", albumID: "101"),
            .appleMusic(id: "3", title: "Hard Times", artist: "Paramore", album: "After Laughter", albumID: "200"),
        ]
        let server = FakeServer(
            artistList: [PlexArtist(ratingKey: "1", title: "Big Star")],
            albumList: [PlexAlbum(ratingKey: "10", title: "#1 Record", parentRatingKey: "1", parentTitle: "Big Star", year: 1972, thumb: nil)]
        )
        let hearts = try await MergedLibrary(primary: server, secondary: music, section: "1").favoriteTracks(inSection: "1")
        #expect(hearts.map(\.title) == ["September Gurls", "Hard Times"])
        #expect(hearts.allSatisfy { $0.isFavorite && $0.isAppleMusic })
        #expect(hearts.first?.grandparentRatingKey == "1")
    }

    @Test func nothingToAddChangesNothing() async throws {
        let server = FakeServer(artistList: [PlexArtist(ratingKey: "1", title: "Big Star")])
        let library = MergedLibrary(primary: server, secondary: FakeAppleMusic(), section: "1")
        #expect(try await library.artists(inSection: "1").map(\.ratingKey) == ["1"])
        #expect(try await library.albums(inSection: "1").isEmpty)
    }

    @Test func libraryArtworkIsResized() {
        let thumb = "musicKit://artwork/library/B3E1A6B9/300x300?aat=Music125%2Fv4%2Fab"
        #expect(AppleMusicID.artwork(thumb, size: 600)?.absoluteString
                == "musicKit://artwork/library/B3E1A6B9/600x600?aat=Music125%2Fv4%2Fab")
    }
}
