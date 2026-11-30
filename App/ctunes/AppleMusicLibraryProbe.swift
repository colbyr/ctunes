import Foundation
@preconcurrency import MusicKit
import PlexKit
import os

/// SPIKE (COL-117): what the phone's Apple Music library looks like
/// through `MusicLibraryRequest`, measured before the merged library is
/// built on it (`notes/apple-music.md`, "The library"). One run answers:
/// which ids a library item carries and whether a catalog id rides along
/// (vetoes and mix picks sync between devices, so the key has to be the
/// same on each), whether its artwork is a URL the image loader can
/// fetch, how long the whole lists take, whether Apple's play counts and
/// dates are filled, what counts as downloaded, and how much of it the
/// Plex library already has.
///
/// The report is text for pasting back; run it again on a second device,
/// in airplane mode, and after playing a song through the app, and
/// compare.
@MainActor
enum AppleMusicLibraryProbe {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AppleMusic")

    static func run(catalog: LibraryCatalog) async -> String {
        var out: [String] = []
        func line(_ text: String = "") { out.append(text) }

        line("Apple Music library probe · \(Date.now.formatted(.iso8601))")
        line("authorization \(MusicAuthorization.currentStatus)")
        if let subscription = try? await MusicSubscription.current {
            line("canPlayCatalog \(subscription.canPlayCatalogContent) · hasCloudLibrary \(subscription.hasCloudLibraryEnabled)")
        } else {
            line("subscription: no answer")
        }

        // MARK: Albums
        line()
        var albums: [Album] = []
        do {
            let start = ContinuousClock.now
            let response = try await MusicLibraryRequest<Album>().response()
            albums = Array(response.items)
            line("ALBUMS \(albums.count) in \(ms(since: start)) · more batches: \(response.items.hasNextBatch)")
        } catch {
            line("ALBUMS failed: \(error)")
        }
        if !albums.isEmpty {
            line("  id shapes: \(histogram(albums.map { idShape($0.id.rawValue) }))")
            line("  play parameter keys: \(histogram(albums.flatMap { parameters($0).keys }))")
            line("  with a catalog id: \(albums.count { catalogID($0) != nil }) of \(albums.count)")
            line("  upc: \(albums.count { $0.upc != nil }) · libraryAddedDate: \(albums.count { $0.libraryAddedDate != nil }) · lastPlayedDate: \(albums.count { $0.lastPlayedDate != nil })")
            line("  singles (isSingle): \(albums.count { $0.isSingle == true }) · under 4 tracks: \(albums.count { $0.trackCount < 4 })")
            line("  artwork schemes at 300px: \(histogram(albums.map { $0.artwork?.url(width: 300, height: 300)?.scheme ?? "none" }))")
            // One fetch per scheme: can the image loader's session read it?
            var tried = Set<String>()
            for album in albums {
                guard let url = album.artwork?.url(width: 300, height: 300), let scheme = url.scheme,
                      tried.insert(scheme).inserted else { continue }
                line("  fetch \(scheme): \(await fetch(url)) · \(url.absoluteString.prefix(90))")
            }

            let owned = MusicMatch.Owned(albums: catalog.albums)
            let dupes = albums.count { owned.owns(album: $0.title, artist: $0.artistName) }
            line("  in Plex too (hidden by MusicMatch): \(dupes) of \(albums.count), against \(catalog.albums.count) Plex albums")

            line("  the first 8 by title, for comparing ids across devices:")
            for album in albums.sorted(by: { ($0.title, $0.artistName) < ($1.title, $1.artistName) }).prefix(8) {
                line("    \(album.title) — \(album.artistName) | id \(album.id.rawValue) | catalog \(catalogID(album) ?? "none")")
            }

            // One album's tracks, as its page would ask.
            if let album = albums.first(where: { $0.trackCount >= 4 }) ?? albums.first {
                do {
                    let start = ContinuousClock.now
                    let full = try await album.with([.tracks], preferredSource: .library)
                    let tracks = full.tracks.map(Array.init) ?? []
                    line("  tracks of \"\(album.title)\": \(tracks.count) of \(album.trackCount) in \(ms(since: start))")
                    if let track = tracks.first {
                        line("    first: id \(track.id.rawValue) · keys \(parameters(track).keys.sorted().joined(separator: ","))")
                    }
                } catch {
                    line("  tracks of \"\(album.title)\" failed: \(error)")
                }
            }
        }

        // MARK: Artists
        line()
        do {
            let start = ContinuousClock.now
            let artists = Array(try await MusicLibraryRequest<Artist>().response().items)
            line("ARTISTS \(artists.count) in \(ms(since: start))")
            line("  id shapes: \(histogram(artists.map { idShape($0.id.rawValue) }))")
            let matched = artists.count { MusicMatch.artistKey(for: $0.name, in: catalog.artists) != nil }
            line("  in Plex too: \(matched) · Apple Music only: \(artists.count - matched), against \(catalog.artists.count) Plex artists")
            line("  artwork schemes: \(histogram(artists.map { $0.artwork?.url(width: 300, height: 300)?.scheme ?? "none" }))")
        } catch {
            line("ARTISTS failed: \(error)")
        }

        // MARK: Songs
        line()
        do {
            let start = ContinuousClock.now
            let response = try await MusicLibraryRequest<Song>().response()
            let songs = Array(response.items)
            line("SONGS \(songs.count) in \(ms(since: start)) · more batches: \(response.items.hasNextBatch)")
            line("  id shapes: \(histogram(songs.map { idShape($0.id.rawValue) }))")
            line("  play parameter keys: \(histogram(songs.flatMap { parameters($0).keys }))")
            line("  with a catalog id: \(songs.count { catalogID($0) != nil }) of \(songs.count)")
            line("  isrc: \(songs.count { $0.isrc != nil }) · playCount > 0: \(songs.count { ($0.playCount ?? 0) > 0 }) · lastPlayedDate: \(songs.count { $0.lastPlayedDate != nil }) · libraryAddedDate: \(songs.count { $0.libraryAddedDate != nil })")
            line("  played last (play one through the app and run again):")
            let recent = songs.filter { $0.lastPlayedDate != nil }
                .sorted { ($0.lastPlayedDate ?? .distantPast) > ($1.lastPlayedDate ?? .distantPast) }
            for song in recent.prefix(5) {
                line("    \(song.lastPlayedDate?.formatted(.iso8601) ?? "") ×\(song.playCount ?? 0) \(song.title) — \(song.artistName) | id \(song.id.rawValue) | catalog \(catalogID(song) ?? "none")")
            }
        } catch {
            line("SONGS failed: \(error)")
        }

        // MARK: Downloaded
        line()
        do {
            var albumRequest = MusicLibraryRequest<Album>()
            albumRequest.includeOnlyDownloadedContent = true
            var songRequest = MusicLibraryRequest<Song>()
            songRequest.includeOnlyDownloadedContent = true
            let start = ContinuousClock.now
            let downloadedAlbums = try await albumRequest.response().items.count
            let downloadedSongs = try await songRequest.response().items.count
            line("DOWNLOADED albums \(downloadedAlbums) · songs \(downloadedSongs) in \(ms(since: start))")
            await AppleMusic.shared.refreshDownloads()
            let mirrored = AppleMusic.shared.downloaded
            line("  as the app has it: \(mirrored.songs.count) songs, network \(AppRuntime.shared.model.downloads.hasNetwork ? "up" : "down")")
            for (key, count) in mirrored.albums.sorted(by: { $0.key < $1.key }).prefix(12) {
                let title = catalog.albums.first { $0.ratingKey == key }?.title ?? "not in the grid (Plex has it)"
                line("    \(key) \(count.done) of \(count.total) · \(title)")
            }
        } catch {
            line("DOWNLOADED failed: \(error)")
        }

        // MARK: Playlists
        line()
        do {
            let start = ContinuousClock.now
            let playlists = Array(try await MusicLibraryRequest<Playlist>().response().items)
            line("PLAYLISTS \(playlists.count) in \(ms(since: start))")
            line("  id shapes: \(histogram(playlists.map { idShape($0.id.rawValue) }))")
            line("  play parameter keys: \(histogram(playlists.flatMap { parameters($0).keys }))")
            line("  kinds: \(histogram(playlists.map { $0.kind.map { "\($0)" } ?? "none" }))")
            line("  artwork schemes: \(histogram(playlists.map { $0.artwork?.url(width: 300, height: 300)?.scheme ?? "none" }))")
            for playlist in playlists.prefix(12) {
                var detail = ""
                do {
                    let entriesStart = ContinuousClock.now
                    let full = try await playlist.with([.entries], preferredSource: .library)
                    detail = "\(full.entries?.count ?? -1) entries in \(ms(since: entriesStart))"
                } catch {
                    detail = "entries failed: \(error)"
                }
                line("    \(playlist.name) | id \(playlist.id.rawValue) | \(playlist.kind.map { "\($0)" } ?? "no kind") | \(detail)")
            }
        } catch {
            line("PLAYLISTS failed: \(error)")
        }

        // MARK: Favorites
        line()
        do {
            var request = MusicLibraryRequest<Playlist>()
            request.filter(matching: \.name, equalTo: AppleMusic.favoritesPlaylistName)
            if let playlist = try await request.response().items.first {
                let full = try await playlist.with([.entries], preferredSource: .library)
                let songs: [Song] = (full.entries ?? []).compactMap { entry in
                    if case .song(let song)? = entry.item { return song }
                    return nil
                }
                line("FAVORITES \(songs.count) in \"\(playlist.name)\" · more batches: \(full.entries?.hasNextBatch ?? false)")
                for song in songs.prefix(8) {
                    line("    \(song.title) — \(song.artistName) | id \(song.id.rawValue) | catalog \(catalogID(song) ?? "none")")
                }
                // Whether a star reads back as a rating of 1.
                line("  ratings: \(await AppleMusic.shared.ratings(ofSongs: songs.compactMap(catalogID)))")
            } else {
                line("FAVORITES: no playlist named \"\(AppleMusic.favoritesPlaylistName)\"")
            }
        } catch {
            line("FAVORITES failed: \(error)")
        }
        let music = AppleMusic.shared
        line("  hearted as the app has it: \(music.favoriteKeys.count) · writes not yet in Music's list: \(music.favoriteWrites.count)")
        for (key, write) in music.favoriteWrites.sorted(by: { $0.value.at > $1.value.at }).prefix(8) {
            line("    \(write.favorite ? "heart" : "unheart") \(key) \(write.track?.title ?? "") · \(write.at.formatted(.iso8601))")
        }
        line("  calls this session:")
        for call in music.favoriteTrace { line("    \(call)") }

        let report = out.joined(separator: "\n")
        log.notice("library probe finished, \(out.count) lines")
        return report
    }

    // MARK: - Pieces

    private static func ms(since start: ContinuousClock.Instant) -> String {
        let elapsed = ContinuousClock.now - start
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        return "\(Int(ms.rounded()))ms"
    }

    /// "numeric(19)", "i.", "l.", "p.", or the first characters of
    /// anything else: the form says whether the id is the device's own or
    /// the cloud library's.
    private static func idShape(_ id: String) -> String {
        if id.allSatisfy(\.isNumber) { return "numeric(\(id.count))" }
        if id.hasPrefix("-"), id.dropFirst().allSatisfy(\.isNumber) { return "negative(\(id.count))" }
        if let dot = id.firstIndex(of: "."), id.distance(from: id.startIndex, to: dot) <= 2 {
            return String(id[...dot])
        }
        return "other(\(id.prefix(4))…)"
    }

    /// The play parameters as the dictionary they encode to: the type is
    /// opaque, and the ids it carries are what the queue plays by.
    private static func parameters(_ item: some PlayableMusicItem) -> [String: Any] {
        guard let parameters = item.playParameters,
              let data = try? JSONEncoder().encode(parameters),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }

    private static func catalogID(_ item: some PlayableMusicItem) -> String? {
        let values = parameters(item)
        for key in ["catalogId", "catalogID", "globalId"] {
            if let value = values[key] { return "\(value)" }
        }
        return nil
    }

    private static func histogram(_ values: [String]) -> String {
        guard !values.isEmpty else { return "none" }
        let counts = Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
    }

    private static func fetch(_ url: URL) async -> String {
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode
            return "\(status.map { "HTTP \($0)" } ?? "no status"), \(data.count) bytes, \(response.mimeType ?? "no type")"
        } catch {
            return "failed (\((error as NSError).domain) \((error as NSError).code))"
        }
    }
}
