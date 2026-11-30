import Foundation
@preconcurrency import MusicKit
import PlexKit
import os

/// SPIKE (COL-117): whether Apple Music's similar artists can pick what
/// autoplay appends when a queue runs out (`notes/autoplay.md` stalled on
/// Plex's own graph being too sparse). For a set of seed artists, as a
/// queue would give them, it asks the catalog for each one's similar
/// artists and ranks the candidates by how many seeds name them, marking
/// which the Plex library or the Music library already holds.
///
/// `CTUNES_DEV_AUTOPLAY_PROBE` runs it once the catalog has loaded and
/// logs the report line by line under category `AppleMusic`:
/// `rotation` seeds from the top of On Rotation (one artist, then five),
/// anything else is the seed artists' names separated by `|`; either way
/// the queue's own artists come first when there is a queue. The page in
/// Settings runs the same thing on a phone. The report
/// is also written to the temporary directory, whose path is logged.
@MainActor
enum AppleMusicAutoplayProbe {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "AppleMusic")

    #if DEBUG
    static func runFromEnvironment() {
        guard let spec = ProcessInfo.processInfo.environment["CTUNES_DEV_AUTOPLAY_PROBE"], !spec.isEmpty else { return }
        Task { @MainActor in
            let runtime = AppRuntime.shared
            let directory = FileManager.default.temporaryDirectory
            let file = directory.appendingPathComponent("autoplay-probe.txt")
            // Where the run has got to, for a reader who can't see the
            // window: the access prompt and the sign-in both wait on a person.
            let progress = directory.appendingPathComponent("autoplay-probe-status.txt")
            func note(_ text: String) {
                try? "\(Date.now.formatted(.iso8601)) \(text)".write(to: progress, atomically: true, encoding: .utf8)
            }
            try? FileManager.default.removeItem(at: file)
            note("asking for Apple Music access, now \(MusicAuthorization.currentStatus)")
            if MusicAuthorization.currentStatus == .notDetermined { _ = await MusicAuthorization.request() }
            // The catalog is the browse root's; wait for it and the rotation.
            for _ in 0..<120 where !runtime.catalog.loaded || runtime.catalog.artists.isEmpty {
                note("access \(MusicAuthorization.currentStatus); waiting for the library: state \(runtime.model.state), connection \(runtime.model.connection), \(runtime.catalog.albums.count) albums, \(runtime.catalog.artists.count) artists")
                try? await Task.sleep(for: .seconds(1))
            }
            try? await Task.sleep(for: .seconds(3))
            note("running")
            let report = await run(spec: spec, catalog: runtime.catalog)
            for line in report.split(separator: "\n", omittingEmptySubsequences: false) {
                log.notice("probe| \(String(line), privacy: .public)")
            }
            try? report.write(to: file, atomically: true, encoding: .utf8)
            note("done")
            log.notice("probe written to \(file.path, privacy: .public)")
        }
    }
    #endif

    static func run(spec: String, catalog: LibraryCatalog) async -> String {
        var out: [String] = []
        func line(_ text: String = "") { out.append(text) }

        line("Apple Music autoplay probe · \(Date.now.formatted(.iso8601))")
        var status = MusicAuthorization.currentStatus
        if status == .notDetermined { status = await MusicAuthorization.request() }
        line("authorization \(status)")
        guard status == .authorized else { return out.joined(separator: "\n") }
        if let subscription = try? await MusicSubscription.current {
            line("canPlayCatalog \(subscription.canPlayCatalogContent)")
        }
        line("Plex: \(catalog.artists.count) artists, \(catalog.albums.count) albums, rotation \(catalog.rotation.artists.count) artists")

        let musicLibrary: Set<String> = await {
            guard let artists = try? await MusicLibraryRequest<Artist>().response().items else { return [] }
            return Set(artists.map { MusicMatch.key($0.name) })
        }()
        line("Music library: \(musicLibrary.count) artists")

        var scenarios: [(String, [String])] = []
        // The queue as it stands, its artists by how many tracks each
        // has: what autoplay would actually seed from.
        let queued = AppRuntime.shared.player.queue.entries.compactMap { $0.item.grandparentTitle }
        if !queued.isEmpty {
            let counts = Dictionary(queued.map { ($0, 1) }, uniquingKeysWith: +)
            let ranked = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            line("queue: \(queued.count) tracks by \(counts.count) artists: \(ranked.prefix(8).map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))")
            scenarios.append(("the queue (its top five artists)", ranked.prefix(5).map(\.key)))
        } else {
            line("queue: empty (play something first to seed from it)")
        }
        if spec == "rotation" {
            let ranked = catalog.rotation.artists.sorted { $0.value > $1.value }
                .compactMap { entry in catalog.artists.first { $0.ratingKey == entry.key }?.title }
            let names = ranked.isEmpty ? catalog.artists.prefix(5).map(\.title) : ranked
            scenarios.append(("one artist (an album queue)", Array(names.prefix(1))))
            scenarios.append(("five artists (a mix)", Array(names.prefix(5))))
            scenarios.append(("five further down", Array(names.dropFirst(10).prefix(5))))
        } else {
            scenarios.append(("given", spec.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }))
        }

        var cache: [String: Artist?] = [:]
        for (title, seeds) in scenarios where !seeds.isEmpty {
            line()
            line("== \(title): \(seeds.joined(separator: ", "))")
            var votes: [String: (name: String, seeds: [String], artist: Artist)] = [:]
            let seedKeys = Set(seeds.map(MusicMatch.key))
            for seed in seeds {
                let start = ContinuousClock.now
                do {
                    let key = MusicMatch.key(seed)
                    let match: Artist?
                    if let cached = cache[key] {
                        match = cached
                    } else {
                        var request = MusicCatalogSearchRequest(term: seed, types: [Artist.self])
                        request.limit = 5
                        let found = try await request.response().artists.first { MusicMatch.key($0.name) == key }
                        match = try await found?.with([.similarArtists])
                        cache[key] = match
                    }
                    guard let match else {
                        line("  \(seed): no catalog artist of that name (\(ms(since: start)))")
                        continue
                    }
                    let similar = match.similarArtists.map(Array.init) ?? []
                    line("  \(seed): id \(match.id.rawValue), \(similar.count) similar in \(ms(since: start)), more: \(match.similarArtists?.hasNextBatch ?? false)")
                    line("    \(similar.map(\.name).joined(separator: ", "))")
                    for artist in similar {
                        let key = MusicMatch.key(artist.name)
                        guard !seedKeys.contains(key) else { continue }
                        votes[key, default: (artist.name, [], artist)].seeds.append(seed)
                    }
                } catch {
                    line("  \(seed): failed: \(error)")
                }
            }
            let ranked = votes.sorted {
                $0.value.seeds.count == $1.value.seeds.count ? $0.value.name < $1.value.name : $0.value.seeds.count > $1.value.seeds.count
            }
            let inPlex = ranked.count { MusicMatch.artistKey(for: $0.value.name, in: catalog.artists) != nil }
            let inMusic = ranked.count { musicLibrary.contains($0.key) }
            let shared = ranked.count { $0.value.seeds.count > 1 }
            line("  candidates \(ranked.count): in Plex \(inPlex), in Music library \(inMusic), named by 2+ seeds \(shared)")
            for (key, value) in ranked.prefix(25) {
                var marks: [String] = []
                if MusicMatch.artistKey(for: value.name, in: catalog.artists) != nil { marks.append("PLEX") }
                if musicLibrary.contains(key) { marks.append("MUSIC") }
                line("    ×\(value.seeds.count) \(value.name) \(marks.isEmpty ? "" : "[\(marks.joined(separator: ","))]") ← \(value.seeds.joined(separator: ", "))")
            }

            // What a pick would append: the top candidate's top songs, and
            // whether its station says anything the app could read.
            if let top = ranked.first?.value.artist {
                let start = ContinuousClock.now
                do {
                    let full = try await top.with([.topSongs, .station])
                    let songs = full.topSongs.map(Array.init) ?? []
                    line("  top songs of \(top.name): \(songs.count) in \(ms(since: start))")
                    line("    \(songs.prefix(8).map(\.title).joined(separator: " · "))")
                    if let station = full.station {
                        line("  station: \(station.name) | id \(station.id.rawValue) | live \(station.isLive)")
                    } else {
                        line("  station: none")
                    }
                } catch {
                    line("  top songs of \(top.name) failed: \(error)")
                }
            }
        }
        return out.joined(separator: "\n")
    }

    private static func ms(since start: ContinuousClock.Instant) -> String {
        let elapsed = ContinuousClock.now - start
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        return "\(Int(ms.rounded()))ms"
    }
}
