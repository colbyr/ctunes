import Foundation
@preconcurrency import MusicKit
import PlexKit
import os

/// A heart set or cleared from this app on an Apple Music song, kept
/// until Music's own list agrees. The write goes to the account's cloud
/// library and comes back to the phone's database on its next sync, so
/// for a while the playlist read below still says the old thing; and a
/// catalog song the library can't take never shows there at all, so its
/// write is the app's only record of it.
struct AppleMusicFavoriteWrite: Codable {
    /// The song as it was shown, so it can be listed before Music has it.
    var track: PlexTrack?
    var favorite: Bool
    var at: Date

    /// How long a write stands whatever the playlist says: the two halves
    /// of an unheart soon after a heart can sync in either order.
    static let settlesAfter: TimeInterval = 120
    private static let defaultsKey = "appleMusic.favoriteWrites"

    static func load() -> [String: AppleMusicFavoriteWrite] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: AppleMusicFavoriteWrite].self, from: data)) ?? [:]
    }

    static func save(_ writes: [String: AppleMusicFavoriteWrite]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(writes), forKey: defaultsKey)
    }
}

/// Hearts on Apple Music songs (COL-117, `notes/apple-music.md`,
/// "Favorites"). The read is Music's own "Favorite Songs" playlist, one
/// library request for the whole list; the writes are the web API's, sent
/// through `MusicDataRequest`, which signs them for the account. A
/// favorite is the account's, so it shows starred in Music and on every
/// device.
extension AppleMusic {
    /// Music's smart playlist of the starred songs. Nothing marks it but
    /// its name, which follows the phone's language.
    static let favoritesPlaylistName = "Favorite Songs"

    private static let favoritesLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AppleMusic")

    struct FavoriteRefused: LocalizedError {
        let status: Int
        var errorDescription: String? { "Apple Music didn't take the favorite (\(status))." }
    }

    /// Every hearted song: the ones hearted here that Music doesn't list
    /// yet, newest first, then Music's list, less the ones unhearted here.
    func libraryFavorites() async -> [PlexTrack] {
        guard isBrowsable else {
            if !favoriteKeys.isEmpty { favoriteKeys = [] }
            return []
        }
        let read = await read()
        var listed: [PlexTrack] = []
        if !Self.isSample, let playlist = read.favoritesPlaylist {
            do {
                let full = try await playlist.with([.entries], preferredSource: .library)
                var batch = full.entries
                while let entries = batch {
                    listed += entries.compactMap { entry in
                        guard case .song(let song)? = entry.item else { return nil }
                        return libraryTrack(song, in: read)
                    }
                    batch = entries.hasNextBatch ? try await entries.nextBatch() : nil
                }
                settleFavoriteWrites(against: Set(listed.map(\.ratingKey)))
            } catch {
                Self.favoritesLog.notice("favorites read failed: \(error, privacy: .public)")
            }
        }
        let listedKeys = Set(listed.map(\.ratingKey))
        let added = favoriteWrites
            .filter { $0.value.favorite && !listedKeys.contains($0.key) }
            .sorted { $0.value.at > $1.value.at }
            .compactMap { write in write.value.track?.appleMusicFavorite(at: write.value.at) }
        let kept = listed
            .filter { favoriteWrites[$0.ratingKey]?.favorite != false }
            .map { $0.appleMusicFavorite(at: favoriteWrites[$0.ratingKey]?.at) }
        let all = added + kept
        let keys = Set(all.map(\.ratingKey))
        if keys != favoriteKeys { favoriteKeys = keys }
        return all
    }

    /// Hearts or unhearts a song by its `am:` key. Throws when Apple
    /// refuses, so the heart on screen goes back.
    func setLibraryFavorite(key: String, favorite: Bool) async throws {
        guard let id = AppleMusicID.song(in: key) else { return }
        // A library song with no catalog id is keyed by the library's.
        let kind = id.hasPrefix("i.") ? "library-songs" : "songs"
        if !Self.isSample {
            if favorite {
                do {
                    try await send("POST", "favorites", query: [URLQueryItem(name: "ids[\(kind)]", value: id)])
                } catch {
                    // The older spelling of the same thing: a "love".
                    Self.favoritesLog.notice("favorites call failed (\(error, privacy: .public)), rating instead")
                    let body = try JSONSerialization.data(withJSONObject: ["type": "rating", "attributes": ["value": 1]])
                    try await send("PUT", "ratings/\(kind)/\(id)", body: body)
                }
            } else {
                // There is no call to take a favorite back; clearing the
                // rating is it.
                try await send("DELETE", "ratings/\(kind)/\(id)")
            }
        }
        var track = favoriteHints.removeValue(forKey: key) ?? favoriteWrites[key]?.track
        if track == nil { track = try? await libraryTrack(key: key) }
        favoriteWrites[key] = AppleMusicFavoriteWrite(track: track, favorite: favorite, at: .now)
        AppleMusicFavoriteWrite.save(favoriteWrites)
        if favorite { favoriteKeys.insert(key) } else { favoriteKeys.remove(key) }
    }

    /// Drops the writes Music's list has caught up with: a heart it now
    /// lists, an unheart it no longer does.
    private func settleFavoriteWrites(against listed: Set<String>) {
        let settled = favoriteWrites.filter { key, write in
            Date.now.timeIntervalSince(write.at) > AppleMusicFavoriteWrite.settlesAfter
                && write.favorite == listed.contains(key)
        }
        guard !settled.isEmpty else { return }
        for key in settled.keys { favoriteWrites[key] = nil }
        AppleMusicFavoriteWrite.save(favoriteWrites)
    }

    /// One signed call to the account's side of the web API.
    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws {
        var components = URLComponents(string: "https://api.music.apple.com/v1/me/\(path)")
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let status = try await MusicDataRequest(urlRequest: request).response().urlResponse.statusCode
            note("\(method) \(path) → \(status)")
            guard (200..<300).contains(status) else { throw FavoriteRefused(status: status) }
        } catch let error as FavoriteRefused {
            throw error
        } catch {
            note("\(method) \(path) failed: \(error)")
            throw error
        }
    }

    /// The ratings Apple holds for these catalog ids, as the web API
    /// answers: whether a star in Music reads back as a rating of 1 is
    /// what tells an unheart (a cleared rating) from a guess. For the
    /// probe.
    func ratings(ofSongs ids: [String]) async -> String {
        guard !ids.isEmpty else { return "no ids" }
        var components = URLComponents(string: "https://api.music.apple.com/v1/me/ratings/songs")
        components?.queryItems = [URLQueryItem(name: "ids", value: ids.prefix(20).joined(separator: ","))]
        guard let url = components?.url else { return "bad url" }
        do {
            let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
            let object = try JSONSerialization.jsonObject(with: response.data) as? [String: Any]
            let rows = (object?["data"] as? [[String: Any]]) ?? []
            let values = rows.map { row in
                "\(row["id"] ?? "?")=\((row["attributes"] as? [String: Any])?["value"] ?? "none")"
            }
            return "HTTP \(response.urlResponse.statusCode), \(rows.count) rated of \(min(ids.count, 20)) asked: \(values.joined(separator: ", "))"
        } catch {
            return "failed: \(error)"
        }
    }

    private func note(_ line: String) {
        Self.favoritesLog.notice("favorite: \(line, privacy: .public)")
        favoriteTrace.append("\(Date.now.formatted(.iso8601)) \(line)")
        if favoriteTrace.count > 20 { favoriteTrace.removeFirst(favoriteTrace.count - 20) }
    }
}
