import Foundation
import Testing
@testable import PlexKit

@Suite("Autoplay")
struct AutoplayTests {
    private static func track(
        _ key: String, artist: String = "a", album: String = "al", index: Int = 1, disc: Int = 1,
        plays: Int = 0, skips: Int = 0, lastPlayed: Int? = nil, rating: Int? = nil
    ) -> PlexTrack {
        var fields = [
            #""ratingKey":"\#(key)","title":"T\#(key)","grandparentRatingKey":"\#(artist)""#,
            #""parentRatingKey":"\#(album)","index":\#(index),"parentIndex":\#(disc)"#,
            #""viewCount":\#(plays),"skipCount":\#(skips)"#,
        ]
        if let lastPlayed { fields.append(#""lastViewedAt":\#(lastPlayed)"#) }
        if let rating { fields.append(#""userRating":\#(rating)"#) }
        return try! JSONDecoder().decode(PlexTrack.self, from: Data("{\(fields.joined(separator: ","))}".utf8))
    }

    private static func album(_ key: String, artist: String, plays: Int = 0, tracks: Int = 10, lastPlayed: Int? = nil) -> PlexAlbum {
        PlexAlbum(ratingKey: key, title: key, parentRatingKey: artist, parentTitle: artist, year: nil, thumb: nil,
                  lastViewedAt: lastPlayed, viewCount: plays, leafCount: tracks)
    }

    private static let index = TagIndex(
        artists: [
            PlexArtist(ratingKey: "seed", title: "The Seed"),
            PlexArtist(ratingKey: "similar", title: "Björk"),
            PlexArtist(ratingKey: "styled", title: "Styled"),
            PlexArtist(ratingKey: "moody", title: "Moody"),
            PlexArtist(ratingKey: "far", title: "Far"),
        ],
        albums: [album("s1", artist: "seed"), album("x1", artist: "styled"), album("f1", artist: "far")],
        artistTags: [
            ItemTags(ratingKey: "seed", genres: ["Pop/Rock"], styles: ["Punk", "Indie"], moods: ["Earnest", "Rowdy"], similar: ["Bjork", "Nobody Here"]),
            ItemTags(ratingKey: "similar", genres: ["Electronic"], styles: ["Art Pop"]),
            ItemTags(ratingKey: "styled", genres: ["Pop/Rock"], styles: ["Punk", "Indie"]),
            ItemTags(ratingKey: "moody", genres: ["Jazz"], moods: ["Earnest", "Rowdy"]),
            ItemTags(ratingKey: "far", genres: ["Classical"], styles: ["Baroque"], moods: ["Stately"]),
        ],
        albumTags: [
            ItemTags(ratingKey: "s1", styles: ["Punk"]),
            ItemTags(ratingKey: "x1", styles: ["Punk"]),
            ItemTags(ratingKey: "f1", styles: ["Baroque"]),
        ]
    )

    @Test("decodes an item's tags from its full record and saves them in the same shape")
    func tags() throws {
        let json = #"{"ratingKey":"7","title":"A","Genre":[{"tag":"Pop/Rock"}],"Style":[{"tag":"Punk"},{"tag":"Indie"}],"Similar":[{"tag":"Bomb the Music Industry!"}]}"#
        let tags = try JSONDecoder().decode(ItemTags.self, from: Data(json.utf8))
        #expect(tags == ItemTags(ratingKey: "7", genres: ["Pop/Rock"], styles: ["Punk", "Indie"], similar: ["Bomb the Music Industry!"]))
        #expect(try JSONDecoder().decode(ItemTags.self, from: JSONEncoder().encode(tags)) == tags)
    }

    @Test("similar names resolve to library artists whatever the case, accents or article")
    func similarNames() {
        #expect(Self.index.artists["seed"]?.similar == ["similar"])
        #expect(TagIndex.fold("The Beatles") == TagIndex.fold("beatles"))
    }

    @Test("an album in order continues with albums, anything else with tracks")
    func unit() {
        let album = (1...4).map { Self.track("\($0)", index: $0) }
        #expect(AutoplayPicker.unit(ending: album, shuffled: false) == .albums)
        #expect(AutoplayPicker.unit(ending: album, shuffled: true) == .tracks)
        #expect(AutoplayPicker.unit(ending: Array(album.prefix(2)), shuffled: false) == .tracks)
        #expect(AutoplayPicker.unit(ending: album.reversed(), shuffled: false) == .tracks)
        // A song added after the album: the queue no longer ends on one.
        #expect(AutoplayPicker.unit(ending: album + [Self.track("9", album: "other")], shuffled: false) == .tracks)
        // Songs, then an album: it does.
        #expect(AutoplayPicker.unit(ending: [Self.track("9", album: "other")] + album, shuffled: false) == .albums)
        // Across a disc change.
        let discs = [Self.track("1", index: 9), Self.track("2", index: 1, disc: 2), Self.track("3", index: 2, disc: 2)]
        #expect(AutoplayPicker.unit(ending: discs, shuffled: false) == .albums)
        #expect(AutoplayPicker.unit(ending: [], shuffled: false) == .tracks)
    }

    @Test("seeds are the queue's artists by weight, the last tracks counted twice")
    func seeds() {
        let tracks = (0..<6).map { Self.track("a\($0)", artist: "early") } + (0..<4).map { Self.track("b\($0)", artist: "late") }
        let seeds = AutoplayPicker.seeds(from: tracks)
        #expect(seeds == [.init(artist: "late", weight: 8), .init(artist: "early", weight: 7)])
        #expect(AutoplayPicker.seeds(from: tracks, limit: 1).map(\.artist) == ["late"])
    }

    @Test("a similar edge beats shared styles, which beat shared moods, which beat nothing")
    func ranking() {
        let scores = AutoplayPicker.scores(seeds: [.init(artist: "seed", weight: 1)], index: Self.index)
        let order = ["similar", "styled", "moody", "far"]
        for (closer, further) in zip(order, order.dropFirst()) {
            #expect(scores[closer]! > scores[further]!)
        }
        #expect(scores["far"] == 0)
        // The seed itself is allowed, at half of what it would score.
        #expect(scores["seed"]! < scores["similar"]! + 1)
        #expect(scores["seed"]! > 0)
    }

    @Test("artists are drawn by score, never an excluded one, and only among those given")
    func drawsArtists() {
        let scores = AutoplayPicker.scores(seeds: [.init(artist: "seed", weight: 1)], index: Self.index)
        var first: [String: Int] = [:]
        for seed in 0..<400 {
            var generator = SeededGenerator(seed: UInt64(seed))
            let drawn = AutoplayPicker.artists(scores: scores, excluding: ["styled"], count: 3, using: &generator)
            #expect(drawn.count == 3 && Set(drawn).count == 3 && !drawn.contains("styled"))
            first[drawn[0], default: 0] += 1
        }
        #expect(first["similar"]! > first["moody"]!)
        #expect(first["moody"]! > first["far"] ?? 0)

        var generator = SeededGenerator(seed: 1)
        #expect(AutoplayPicker.artists(scores: scores, among: ["far"], count: 3, using: &generator) == ["far"])
        // With no tags everything can still be drawn.
        let bare = AutoplayPicker.scores(seeds: [.init(artist: "seed", weight: 1)], index: TagIndex(artists: [PlexArtist(ratingKey: "x", title: "X")]))
        #expect(AutoplayPicker.artists(scores: bare, count: 3, using: &generator) == ["x"])
    }

    @Test("tracks lean to the least played, rest a day and stay skipped")
    func drawsTracks() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let candidates = [
            Self.track("never", plays: 0),
            Self.track("worn", plays: 40),
            Self.track("today", plays: 0, lastPlayed: 2_000_000_000 - 3_600),
            Self.track("skipped", plays: 1, skips: 5),
        ]
        var counts: [String: Int] = [:]
        for seed in 0..<300 {
            var generator = SeededGenerator(seed: UInt64(seed))
            let drawn = AutoplayPicker.tracks(from: candidates, count: 1, now: now, using: &generator)
            counts[drawn[0].ratingKey, default: 0] += 1
        }
        #expect(counts["today"] == nil && counts["skipped"] == nil)
        #expect(counts["never"]! > 10 * counts["worn", default: 0])

        var generator = SeededGenerator(seed: 3)
        let all = AutoplayPicker.tracks(from: candidates, count: 5, now: now, using: &generator)
        #expect(Set(all.map(\.ratingKey)) == ["never", "worn"])
    }

    @Test("albums lean to close artists, shared styles and the unplayed")
    func drawsAlbums() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let scores = AutoplayPicker.scores(seeds: [.init(artist: "seed", weight: 1)], index: Self.index)
        let candidates = [
            Self.album("x1", artist: "styled"),
            Self.album("f1", artist: "far"),
            Self.album("rested", artist: "styled", lastPlayed: 2_000_000_000 - 60),
        ]
        var first: [String: Int] = [:]
        for seed in 0..<300 {
            var generator = SeededGenerator(seed: UInt64(seed))
            let drawn = AutoplayPicker.albums(from: candidates, scores: scores, index: Self.index, seedAlbums: ["s1"],
                                              count: 3, now: now, using: &generator)
            #expect(drawn.count == 2)
            first[drawn[0].ratingKey, default: 0] += 1
        }
        #expect(first["rested"] == nil)
        #expect(first["x1"]! > 5 * first["f1", default: 0])

        // The same album worn out loses to a fresh one by the same artist.
        let worn = [Self.album("worn", artist: "styled", plays: 200), Self.album("fresh", artist: "styled")]
        var fresh = 0
        for seed in 0..<300 {
            var generator = SeededGenerator(seed: UInt64(seed))
            let drawn = AutoplayPicker.albums(from: worn, scores: scores, index: Self.index, seedAlbums: [],
                                              count: 1, now: now, using: &generator)
            if drawn[0].ratingKey == "fresh" { fresh += 1 }
        }
        #expect(fresh > 250)
    }

    @Test("a batch deals the artists' tracks round by round")
    func interleaves() {
        #expect(AutoplayPicker.interleaved([["a1", "a2"], ["b1"], ["c1", "c2"]]) == ["a1", "b1", "c1", "a2", "c2"])
    }
}
