import Foundation

/// Reads a server's music libraries.
public actor PlexLibrary {
    private let client: PlexClient
    private let server: PlexServer
    private let token: String

    /// `token` is the account's; a server's own `accessToken` wins, since
    /// a shared server rejects the account token.
    public init(client: PlexClient, server: PlexServer, token: String) {
        self.client = client
        self.server = server
        self.token = server.accessToken ?? token
    }

    public nonisolated var baseURL: URL { server.baseURL }
    public nonisolated var serverIdentifier: String { server.machineIdentifier }
    /// Whether discovery picked a LAN address, the one a phone that leaves
    /// the house keeps holding.
    public nonisolated var isLocalConnection: Bool { server.isLocal }

    /// Whether the address still answers, quickly: `/identity` with its own
    /// short timeout, for the app coming to the foreground on a local
    /// connection it may have walked away from.
    public func ping(timeout: Duration = .seconds(3)) async -> Bool {
        var request = client.request(url: server.baseURL.appending(path: "/identity"), token: token)
        request.timeoutInterval = Double(timeout.components.seconds)
        return (try? await client.data(for: request)) != nil
    }

    private func fetch<Item: Decodable & Sendable>(
        _ type: Item.Type,
        path: String
    ) async throws -> [Item] {
        guard let url = URL(string: server.baseURL.absoluteString + path) else {
            throw PlexError.noServerReachable
        }
        let response = try await client.get(
            MediaContainerResponse<Item>.self, url: url, token: token
        )
        return response.items
    }

    public func musicSections() async throws -> [PlexSection] {
        try await fetch(PlexSection.self, path: "/library/sections")
            .filter(\.isMusic)
    }

    public func artists(inSection section: String) async throws -> [PlexArtist] {
        try await fetch(PlexArtist.self, path: "/library/sections/\(section)/all?type=8")
    }

    /// Every album in the library, in the server's own order (artist, then
    /// album). The browse list groups these by artist rather than making one
    /// request per artist, which would be a request per row.
    ///
    /// `/albums` rather than `all?type=9`: the same albums with the same
    /// fields, measured against a real library, plus `leafCount`, which
    /// On Rotation divides by.
    public func albums(inSection section: String) async throws -> [PlexAlbum] {
        try await fetch(PlexAlbum.self, path: "/library/sections/\(section)/albums")
    }

    /// The section's track plays since `since`, newest first. One request
    /// for the whole range: a year of plays is a few megabytes and well
    /// under a second on a LAN, and paging would be a request per screen.
    /// `>=` reaches the server as `%3E=`, which it accepts; `%3E%3D` is a 400.
    public func playHistory(inSection section: String, since: Date) async throws -> [PlayHistoryEntry] {
        let stamp = Int(since.timeIntervalSince1970)
        return try await fetch(
            PlayHistoryEntry.self,
            path: "/status/sessions/history/all?librarySectionID=\(section)&viewedAt>=\(stamp)&sort=viewedAt:desc"
        )
    }

    /// Albums for one artist.
    ///
    /// Deliberately not `/library/metadata/{id}/children`: measured against a
    /// real library, that endpoint under-reports for 8 of 54 artists, in one
    /// case returning 8 albums where 13 exist. The filtered section query is
    /// correct for every artist checked.
    public func albums(
        forArtist artistRatingKey: String,
        inSection section: String
    ) async throws -> [PlexAlbum] {
        try await fetch(
            PlexAlbum.self,
            path: "/library/sections/\(section)/all?type=9&artist.id=\(artistRatingKey)"
        )
    }

    public func tracks(inAlbum albumRatingKey: String) async throws -> [PlexTrack] {
        try await fetch(PlexTrack.self, path: "/library/metadata/\(albumRatingKey)/children")
    }

    public func track(ratingKey: String) async throws -> PlexTrack? {
        try await fetch(PlexTrack.self, path: "/library/metadata/\(ratingKey)").first
    }

    /// Every track by one artist, for artist mixes. Section-filtered for the
    /// same reason as `albums(forArtist:)`: walking `/children` twice would
    /// inherit its under-reporting.
    public func tracks(
        forArtist artistRatingKey: String,
        inSection section: String
    ) async throws -> [PlexTrack] {
        try await fetch(
            PlexTrack.self,
            path: "/library/sections/\(section)/all?type=10&artist.id=\(artistRatingKey)"
        )
    }

    /// The whole section in one request: a mix of everything would
    /// otherwise be a request per artist.
    public func tracks(inSection section: String) async throws -> [PlexTrack] {
        try await fetch(PlexTrack.self, path: "/library/sections/\(section)/all?type=10")
    }

    /// Tracks matching a query. `title=` is not a substring match, measured
    /// against a real server: every word of the query has to start a word
    /// of the track's title, its album or its artist ("velvet" finds every
    /// Velvet Underground track, "unday" finds nothing), case-insensitive.
    /// The search page re-ranks what comes back.
    public func searchTracks(inSection section: String, query: String) async throws -> [PlexTrack] {
        let needle = LibrarySearch.needle(query)
        guard !needle.isEmpty else { return [] }
        return try await fetch(
            PlexTrack.self,
            path: "/library/sections/\(section)/all?type=10&title=\(Self.encode(needle))"
        )
    }

    /// Tracks the server's sonic analysis places nearest this one,
    /// closest first. Empty, not an error, when the library has no
    /// analysis (measured: 200 with `size: 0`), so ask only for a track
    /// with `hasSonicAnalysis`.
    public func nearest(toTrack ratingKey: String, limit: Int, maxDistance: Double) async throws -> [PlexTrack] {
        try await fetch(
            PlexTrack.self,
            path: "/library/metadata/\(ratingKey)/nearest?limit=\(limit)&maxDistance=\(maxDistance)"
        )
    }

    // MARK: - Tags

    /// The tags of every item in `ratingKeys`, from their full records:
    /// the section's lists leave out `Style`, `Mood` and `Similar`, and
    /// `includeFields` doesn't bring them back. The server takes many
    /// keys in one path; a hundred at a time keeps the URL short.
    public func tags(forKeys ratingKeys: [String]) async throws -> [ItemTags] {
        var tags: [ItemTags] = []
        var rest = ratingKeys[...]
        while !rest.isEmpty {
            let chunk = rest.prefix(100)
            rest = rest.dropFirst(100)
            tags += try await fetch(ItemTags.self, path: "/library/metadata/\(chunk.joined(separator: ","))")
        }
        return tags
    }

    public func artistTags(inSection section: String) async throws -> [ItemTags] {
        try await tags(forKeys: artists(inSection: section).map(\.ratingKey))
    }

    // MARK: - Ratings

    /// Every track rated a full 10 in the section.
    ///
    /// Exact match, not `>>=`: measured against a real server, `userRating=10`
    /// returns every favorite track while `userRating>>=10` returns nothing.
    public func favoriteTracks(inSection section: String) async throws -> [PlexTrack] {
        try await fetch(
            PlexTrack.self,
            path: "/library/sections/\(section)/all?type=10&userRating=10"
        )
    }

    /// Sets the rating to 10, or clears it. `rating=-1` is how Plex unrates.
    public func setFavorite(_ ratingKey: String, _ favorite: Bool) async throws {
        let rating = favorite ? 10 : -1
        guard let url = URL(string:
            server.baseURL.absoluteString
            + "/:/rate?identifier=com.plexapp.plugins.library"
            + "&key=\(ratingKey)&rating=\(rating)")
        else { throw PlexError.noServerReachable }
        let request = client.request("PUT", url: url, token: token)
        try await client.data(for: request)
    }

    // MARK: - Playlists

    /// The account's audio playlists that draw on the section. Measured:
    /// `sectionID` filters, so an audiobook playlist never shows under
    /// Music; a bogus id is an empty container, not an error.
    public func playlists(inSection section: String) async throws -> [PlexPlaylist] {
        try await fetch(PlexPlaylist.self, path: "/playlists?playlistType=audio&sectionID=\(section)")
    }

    /// Every item, in the playlist's order, unpaged: the 1,221-track
    /// smart playlist measured at 1.9 MB, the way a year of play history
    /// is, and paging would be a request per screen.
    public func items(inPlaylist ratingKey: String) async throws -> [PlaylistItem] {
        try await fetch(PlaylistItem.self, path: "/playlists/\(ratingKey)/items")
    }

    /// A regular playlist of the tracks, in order. The answer is the new
    /// playlist's own list entry, so the tile needs no second request.
    /// `machineIdentifier` is the one `/identity` reports, which is what
    /// the resource's `clientIdentifier` is too.
    public func createPlaylist(title: String, trackKeys: [String]) async throws -> PlexPlaylist {
        guard let url = URL(string:
            server.baseURL.absoluteString
            + "/playlists?type=audio&smart=0&title=\(Self.encode(title))"
            + "&uri=\(itemsURI(trackKeys))")
        else { throw PlexError.noServerReachable }
        let response = try await client.decode(
            MediaContainerResponse<PlexPlaylist>.self, from: client.request("POST", url: url, token: token)
        )
        guard let playlist = response.items.first else {
            throw PlexError.decoding(underlying: "no playlist in the create response", body: nil)
        }
        return playlist
    }

    /// Appends the tracks and returns how many were new to the playlist.
    /// Measured: a track already in it is dropped silently and the
    /// container's `leafCountAdded` says so, so 0 is "already there".
    public func add(trackKeys: [String], toPlaylist ratingKey: String) async throws -> Int {
        guard !trackKeys.isEmpty else { return 0 }
        guard let url = URL(string:
            server.baseURL.absoluteString
            + "/playlists/\(ratingKey)/items?uri=\(itemsURI(trackKeys))")
        else { throw PlexError.noServerReachable }
        let response = try await client.decode(
            MediaContainerResponse<PlexPlaylist>.self, from: client.request("PUT", url: url, token: token)
        )
        return response.mediaContainer.leafCountAdded ?? 0
    }

    public func remove(item playlistItemID: Int, fromPlaylist ratingKey: String) async throws {
        guard let url = URL(string: server.baseURL.absoluteString + "/playlists/\(ratingKey)/items/\(playlistItemID)")
        else { throw PlexError.noServerReachable }
        try await client.data(for: client.request("DELETE", url: url, token: token))
    }

    /// Puts the item after `after`, or at the top with none. Measured:
    /// both are a 200 and the item ids stay what they were.
    public func move(item playlistItemID: Int, after: Int?, inPlaylist ratingKey: String) async throws {
        guard let url = URL(string:
            server.baseURL.absoluteString
            + "/playlists/\(ratingKey)/items/\(playlistItemID)/move"
            + (after.map { "?after=\($0)" } ?? ""))
        else { throw PlexError.noServerReachable }
        try await client.data(for: client.request("PUT", url: url, token: token))
    }

    public func renamePlaylist(_ ratingKey: String, title: String) async throws {
        guard let url = URL(string: server.baseURL.absoluteString + "/playlists/\(ratingKey)?title=\(Self.encode(title))")
        else { throw PlexError.noServerReachable }
        try await client.data(for: client.request("PUT", url: url, token: token))
    }

    /// A 204; the playlist is a 404 afterwards.
    public func deletePlaylist(_ ratingKey: String) async throws {
        guard let url = URL(string: server.baseURL.absoluteString + "/playlists/\(ratingKey)")
        else { throw PlexError.noServerReachable }
        try await client.data(for: client.request("DELETE", url: url, token: token))
    }

    /// The `uri` a playlist write takes: the tracks by rating key on this
    /// server, sent bare the way it was measured to work. An album key
    /// expands to its tracks too (measured), but the app sends the tracks
    /// it already fetched for Play.
    private func itemsURI(_ trackKeys: [String]) -> String {
        "server://\(server.machineIdentifier)/com.plexapp.plugins.library/library/metadata/"
            + trackKeys.joined(separator: ",")
    }

    // MARK: - Timeline

    /// Tells the server where playback stands. This is the only way a play
    /// gets counted: the server marks the track played once progress reports
    /// cross ~90%, so `.playing` has to be sent periodically, not just once.
    /// `sessionIdentifier` groups the reports for one listening session.
    public func reportTimeline(
        _ track: PlexTrack,
        state: PlaybackState,
        time: Double,
        sessionIdentifier: String
    ) async throws {
        var components = URLComponents(
            url: server.baseURL.appending(path: "/:/timeline"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            .init(name: "ratingKey", value: track.ratingKey),
            .init(name: "key", value: "/library/metadata/\(track.ratingKey)"),
            .init(name: "state", value: state.rawValue),
            .init(name: "time", value: String(Int(time * 1000))),
            .init(name: "duration", value: String(track.duration ?? 0)),
            .init(name: "playbackTime", value: String(Int(time * 1000))),
            .init(name: "hasMDE", value: "1"),
        ]
        guard let url = components?.url else { throw PlexError.noServerReachable }
        var request = client.request(url: url, token: token)
        request.setValue(sessionIdentifier, forHTTPHeaderField: "X-Plex-Session-Identifier")
        try await client.data(for: request)
    }

    // MARK: - URLs

    /// The audio file itself, or the transcoder's HLS playlist for it.
    /// AVPlayer won't attach custom headers to media requests, so the token
    /// has to ride in the query string here.
    ///
    /// The transcoder, measured against a real server:
    /// - `start.m3u8` is a 400 for an iOS client unless
    ///   `X-Plex-Client-Profile-Extra` adds a music transcode target; the
    ///   built-in profile has none. The whole identity rides the query
    ///   since AVPlayer sends no headers.
    /// - The master points at `session/{id}/base/index.m3u8`, a relative
    ///   path AVPlayer resolves itself. That playlist and its `.ts` segments
    ///   need no token: the session id is the credential. It lists every
    ///   1s segment up front with `#EXT-X-ENDLIST`, so the duration is
    ///   finite and seeks are ordinary.
    /// - `musicBitrate` is honoured; a bitrate limitation in the profile
    ///   extra also works and wins when both are given.
    /// - A new start under the same `session` replaces the previous
    ///   transcode, so track changes need no `stop` call.
    /// - The server reuses a finished transcode of the same track for a few
    ///   minutes, at whatever bitrate it was first asked for.
    public nonisolated func streamURL(
        for track: PlexTrack,
        quality: StreamQuality,
        sessionIdentifier: String
    ) -> URL? {
        guard let part = track.part else { return nil }
        guard let bitrate = quality.bitrate else {
            return URL(string: server.baseURL.absoluteString + part.key + "?X-Plex-Token=\(token)")
        }
        let items: [URLQueryItem] = [
            .init(name: "path", value: "/library/metadata/\(track.ratingKey)"),
            .init(name: "mediaIndex", value: "0"),
            .init(name: "partIndex", value: "0"),
            .init(name: "protocol", value: "hls"),
            .init(name: "directPlay", value: "0"),
            .init(name: "directStream", value: "0"),
            // Without this a segment beyond what has been cut takes ~2.2s
            // while the transcoder restarts at the offset, and AVFoundation
            // drops the only variant after 1s ("No response for media file
            // in 1s", -12880) and stalls for good. With it the same segment
            // arrives in ~0.2s, so seeks and the near-end dev hook work.
            .init(name: "fastSeek", value: "1"),
            .init(name: "musicBitrate", value: String(bitrate)),
            .init(name: "session", value: sessionIdentifier),
            // The server keys its streaming session by this, and without it
            // borrows the last one seen in a timeline report. The `stopped`
            // report for the previous track then lands after the new start
            // and terminates the new transcode: every segment 200s with an
            // empty body. Its own identifier keeps the two apart.
            .init(name: "X-Plex-Session-Identifier", value: sessionIdentifier),
            .init(
                name: "X-Plex-Client-Profile-Extra",
                value: "add-transcode-target(type=musicProfile&context=streaming"
                    + "&protocol=hls&container=mpegts&audioCodec=aac)"
            ),
            .init(name: "X-Plex-Token", value: token),
        ] + client.identity.queryItems
        // Strict encoding: the profile extra carries `&` and `=` that
        // `URLComponents` would leave bare and the server would split on.
        let query = items.map { "\(Self.encode($0.name))=\(Self.encode($0.value ?? ""))" }
            .joined(separator: "&")
        return URL(string: server.baseURL.absoluteString + "/music/:/transcode/universal/start.m3u8?" + query)
    }

    /// The request that has the server decide a transcode `streamURL`
    /// built, before `start.m3u8` asks for it; nil for any other URL. The
    /// server starts one session per track without it and then refuses the
    /// next start for about three minutes ("Denying access due to session
    /// lacking decision", a 400), any track, any session id; with the
    /// decision asked for first every start is taken (measured).
    public nonisolated static func decisionURL(forStream url: URL) -> URL? {
        let start = "/transcode/universal/start.m3u8?"
        guard url.absoluteString.contains(start) else { return nil }
        return URL(string: url.absoluteString.replacingOccurrences(of: start, with: "/transcode/universal/decision?"))
    }

    /// Strict percent-encoding for a query the server splits on bare `&`
    /// and `=`: everything but unreserved characters.
    nonisolated static func encode(_ value: String) -> String {
        value.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))
        ) ?? value
    }

    /// The same track for the track cache to download: the file as stored,
    /// or, under a cap, the server's download queue (`DownloadQueueClient`),
    /// which transcodes it to MP3 on its own clock. Unlike `streamURL` this
    /// can carry the token and identity headers, so it does.
    public nonisolated func trackSource(for track: PlexTrack, quality: StreamQuality) -> TrackSource? {
        guard let part = track.part, part.cacheKey != nil,
              let url = URL(string: server.baseURL.absoluteString + part.key),
              let queueURL = URL(string: server.baseURL.absoluteString + "/downloadQueue")
        else { return nil }
        let job = quality.bitrate.map { bitrate in
            DownloadQueueJob(
                request: client.request("POST", url: queueURL, token: token),
                ratingKey: track.ratingKey,
                bitrate: bitrate
            )
        }
        return TrackSource(
            server: server.machineIdentifier,
            part: part,
            request: client.request(url: url, token: token),
            quality: quality,
            queueJob: job
        )
    }

    /// Artwork resized by the server, so list cells don't pull full-size covers.
    public nonisolated func artworkURL(_ thumb: String?, size: Int = 400) -> URL? {
        Self.artworkURL(thumb, size: size, base: server.baseURL, token: token)
    }

    /// The same URL for an offline library, so the image cache is asked
    /// for exactly what it saw online.
    public static func artworkURL(_ thumb: String?, size: Int, base: URL, token: String) -> URL? {
        guard let thumb, !thumb.isEmpty else { return nil }
        let encoded = thumb.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))
        ) ?? thumb
        return URL(string:
            base.absoluteString
            + "/photo/:/transcode?width=\(size)&height=\(size)&minSize=1"
            + "&url=\(encoded)&X-Plex-Token=\(token)")
    }
}

/// The `state` values the timeline endpoint accepts.
public enum PlaybackState: String, Sendable {
    case playing, paused, stopped
}
