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

    private static let index = TagIndex(
        artists: [
            PlexArtist(ratingKey: "seed", title: "The Seed"),
            PlexArtist(ratingKey: "similar", title: "Björk"),
            PlexArtist(ratingKey: "styled", title: "Styled"),
            PlexArtist(ratingKey: "moody", title: "Moody"),
            PlexArtist(ratingKey: "far", title: "Far"),
        ],
        artistTags: [
            ItemTags(ratingKey: "seed", genres: ["Pop/Rock"], styles: ["Punk", "Indie"], moods: ["Earnest", "Rowdy"], similar: ["Bjork", "Nobody Here"]),
            ItemTags(ratingKey: "similar", genres: ["Electronic"], styles: ["Art Pop"]),
            ItemTags(ratingKey: "styled", genres: ["Pop/Rock"], styles: ["Punk", "Indie"]),
            ItemTags(ratingKey: "moody", genres: ["Jazz"], moods: ["Earnest", "Rowdy"]),
            ItemTags(ratingKey: "far", genres: ["Classical"], styles: ["Baroque"], moods: ["Stately"]),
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

    @Test("tracks lean a little to the played and the hearted, rest a day and stay skipped")
    func drawsTracks() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let candidates = [
            Self.track("never", plays: 0),
            Self.track("worn", plays: 40),
            Self.track("today", plays: 0, lastPlayed: 2_000_000_000 - 3_600),
            Self.track("skipped", plays: 1, skips: 5),
        ]
        var counts: [String: Int] = [:]
        for seed in 0..<2000 {
            var generator = SeededGenerator(seed: UInt64(seed))
            let drawn = AutoplayPicker.tracks(from: candidates, count: 1, now: now, using: &generator)
            counts[drawn[0].ratingKey, default: 0] += 1
        }
        #expect(counts["today"] == nil && counts["skipped"] == nil)
        // Forty plays weigh 2.34 to the never played's 1: ahead, and not
        // by so much that the never played stops coming up.
        let (never, worn) = (Double(counts["never"]!), Double(counts["worn"]!))
        #expect(worn > 1.8 * never && worn < 3 * never)

        // A heart is half again, plays being equal.
        let pair = [Self.track("plain", plays: 3), Self.track("loved", plays: 3, rating: 10)]
        var loved = 0
        for seed in 0..<2000 {
            var generator = SeededGenerator(seed: UInt64(seed))
            if AutoplayPicker.tracks(from: pair, count: 1, now: now, using: &generator)[0].ratingKey == "loved" { loved += 1 }
        }
        #expect(loved > 1100 && loved < 1300)

        var generator = SeededGenerator(seed: 3)
        let all = AutoplayPicker.tracks(from: candidates, count: 5, now: now, using: &generator)
        #expect(Set(all.map(\.ratingKey)) == ["never", "worn"])
    }

    @Test("an artist's share of a batch is one, two or three tracks")
    func shares() {
        var generator = SeededGenerator(seed: 5)
        let shares = (0..<200).map { _ in AutoplayPicker.share(using: &generator) }
        #expect(Set(shares) == [1, 2, 3])
    }
}
