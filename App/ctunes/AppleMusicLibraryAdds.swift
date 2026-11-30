import Foundation
@preconcurrency import MusicKit
import PlexKit
import os

/// Adding a catalog song or album to the listener's Apple Music library
/// (COL-117, `notes/apple-music.md`, "Adding to the library"). Adding is
/// all MusicKit offers: nothing takes an item back out, so removing stays
/// in the Music app.
extension AppleMusic {
    private static let addsLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AppleMusic")

    struct NotAddable: LocalizedError {
        var errorDescription: String? { "Apple Music couldn't find that to add it." }
    }

    /// Whether an `am:` or `am-album:` key is in the library, by the last
    /// read or an add made since.
    func isInLibrary(_ key: String) -> Bool { libraryKeys.contains(key) }

    /// Adds the song or album behind the key. The library's own database
    /// takes it a moment later, so the key is marked here and the merged
    /// lists are read again now and twice more as it lands.
    func addToLibrary(key: String) async throws {
        if !Self.isSample {
            if let id = AppleMusicID.album(in: key) {
                let request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
                guard let album = try await request.response().items.first else { throw NotAddable() }
                try await MusicLibrary.shared.add(album)
            } else if AppleMusicID.isSong(key) {
                let stub = PlexTrack.appleMusic(id: AppleMusicID.song(in: key) ?? "", title: "", artist: "")
                try await MusicLibrary.shared.add(try await song(for: stub))
            } else {
                throw NotAddable()
            }
        }
        Self.addsLog.notice("added to the library: \(key, privacy: .public)")
        libraryAdds.insert(key)
        libraryKeys.insert(key)
        let model = AppRuntime.shared.model
        model.appleMusicChanged()
        Task { @MainActor in
            for delay in [4, 12] {
                try? await Task.sleep(for: .seconds(delay))
                model.appleMusicChanged()
            }
        }
    }
}
