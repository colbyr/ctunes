import Foundation

/// What Autoplay ranks by (`notes/autoplay.md`): each artist's styles,
/// moods and genres, and which library artists the metadata agent calls
/// similar. Built from the section's artists and their tags; with no
/// tags saved every artist is bare and scores the same.
public struct TagIndex: Sendable {
    public struct Entry: Sendable, Equatable {
        public var styles: Set<String> = []
        public var moods: Set<String> = []
        public var genres: Set<String> = []
        /// Rating keys of library artists named as similar.
        public var similar: Set<String> = []
    }

    /// Every artist in the section, by rating key, tagged or not.
    public private(set) var artists: [String: Entry] = [:]

    public init(artists: [PlexArtist] = [], artistTags: [ItemTags] = []) {
        var byName: [String: String] = [:]
        for artist in artists {
            self.artists[artist.ratingKey] = Entry()
            byName[Self.fold(artist.title)] = artist.ratingKey
        }
        for tags in artistTags where self.artists[tags.ratingKey] != nil {
            var entry = Self.entry(tags)
            entry.similar = Set(tags.similar.compactMap { byName[Self.fold($0)] }).subtracting([tags.ratingKey])
            self.artists[tags.ratingKey] = entry
        }
    }

    private static func entry(_ tags: ItemTags) -> Entry {
        Entry(styles: Set(tags.styles), moods: Set(tags.moods), genres: Set(tags.genres))
    }

    /// A name as the agent's `Similar` list and the library's titles are
    /// matched: case and accents dropped, a leading "The" and everything
    /// but letters and digits with them.
    static func fold(_ name: String) -> String {
        var folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        if folded.hasPrefix("the ") { folded.removeFirst(4) }
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

/// Who and what Autoplay appends when a queue is about to run out
/// (`notes/autoplay.md`). Pure and handed its generator, so the choices
/// are tested with no server and no player. The caller filters first
/// (what is already queued, every veto, what can play); this decides
/// among what is left.
public enum AutoplayPicker {
    public struct Seed: Sendable, Equatable {
        /// The artist's rating key.
        public let artist: String
        public let weight: Double

        public init(artist: String, weight: Double) {
            self.artist = artist
            self.weight = weight
        }
    }

    /// The seeds a queue gives: its artists by how many of the
    /// listener's own tracks each has, the last `recent` counted twice so
    /// Autoplay follows where the queue ended up, the heaviest `limit`
    /// kept, an earlier artist ahead of a later one at the same weight.
    public static func seeds(from tracks: [PlexTrack], limit: Int = 5, recent: Int = 5) -> [Seed] {
        var order: [String] = []
        var weights: [String: Double] = [:]
        for (offset, track) in tracks.enumerated() {
            guard let artist = track.grandparentRatingKey else { continue }
            if weights[artist] == nil { order.append(artist) }
            weights[artist, default: 0] += offset >= tracks.count - recent ? 2 : 1
        }
        let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        return order
            .sorted { a, b in
                let (wa, wb) = (weights[a] ?? 0, weights[b] ?? 0)
                return wa == wb ? (position[a] ?? 0) < (position[b] ?? 0) : wa > wb
            }
            .prefix(limit)
            .map { Seed(artist: $0, weight: weights[$0] ?? 1) }
    }

    static let similarWeight = 1.0, styleWeight = 0.6, moodWeight = 0.2, genreWeight = 0.05
    /// A seed artist's own score is cut by this, so an evening of one
    /// artist doesn't stay that artist.
    static let seedPenalty = 0.5
    /// What a score is worth in a draw: its square, so the close
    /// artists take most of the turns, and a little for everyone, so a
    /// library with thin tags still moves on from the seeds. On a real
    /// library of 56 artists the plain score was too flat: three close
    /// artists near 1.4 against fifty at a median of 0.13, so roughly
    /// seven draws in ten after a Jeff Rosenstock record went to artists
    /// nothing like him; squared, roughly one in five.
    static func drawWeight(_ score: Double) -> Double { score * score + 0.01 }
    /// A track played this recently is rested.
    public static let rest: TimeInterval = 86_400

    /// How close every artist in the index is to the seeds: a `Similar`
    /// edge either way, then shared styles, moods and genres, each
    /// seed's say scaled by its weight.
    public static func scores(seeds: [Seed], index: TagIndex) -> [String: Double] {
        let total = seeds.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return index.artists.mapValues { _ in 0 } }
        let seedKeys = Set(seeds.map(\.artist))
        var scores: [String: Double] = [:]
        for (artist, entry) in index.artists {
            var score = 0.0
            for seed in seeds {
                guard let other = index.artists[seed.artist] else { continue }
                var closeness = styleWeight * jaccard(entry.styles, other.styles)
                    + moodWeight * jaccard(entry.moods, other.moods)
                    + (entry.genres.isDisjoint(with: other.genres) ? 0 : genreWeight)
                if artist == seed.artist || entry.similar.contains(seed.artist) || other.similar.contains(artist) {
                    closeness += similarWeight
                }
                score += closeness * seed.weight / total
            }
            scores[artist] = seedKeys.contains(artist) ? score * seedPenalty : score
        }
        return scores
    }

    /// Up to `count` artists drawn without replacement, the closer the
    /// likelier. `among` narrows the draw to artists with something to
    /// play; `excluding` are the ones already used.
    public static func artists(
        scores: [String: Double], among: Set<String>? = nil, excluding: Set<String> = [], count: Int,
        using generator: inout some RandomNumberGenerator
    ) -> [String] {
        let pool = scores.keys.sorted()
            .filter { !excluding.contains($0) && (among?.contains($0) ?? true) }
            .map { (item: $0, weight: drawWeight(scores[$0] ?? 0)) }
        return draw(pool, count: count, using: &generator)
    }

    /// Up to `count` of one artist's tracks, the more played a little
    /// likelier and a heart half again: nothing played in the last day,
    /// nothing skipped more than it was played. A little: the weight
    /// grows with the logarithm of the plays, a quarter for each
    /// doubling, so a track played fifteen times is twice as likely as
    /// one never played, and a hundred plays is under three times. It
    /// was `1 / (1 + plays)` until 2026-12-19, the never played eleven
    /// times likelier than a track with ten plays, and what came up was
    /// mostly what had been passed over.
    public static func tracks(
        from candidates: [PlexTrack], count: Int, now: Date = .now,
        using generator: inout some RandomNumberGenerator
    ) -> [PlexTrack] {
        let cutoff = Int(now.timeIntervalSince1970 - rest)
        let pool = candidates
            .filter { ($0.lastViewedAt ?? 0) < cutoff && ($0.skipCount ?? 0) <= ($0.viewCount ?? 0) }
            .map { (item: $0, weight: ($0.isFavorite ? 1.5 : 1) * (1 + log2(Double(1 + max(0, $0.viewCount ?? 0))) / 4)) }
        return draw(pool, count: count, using: &generator)
    }

    /// How many tracks an artist gives a batch: one to three, so a batch
    /// of twenty is eight artists one time and twelve the next. Two apiece,
    /// always, read as a formula by the second batch.
    public static func share(using generator: inout some RandomNumberGenerator) -> Int {
        Int.random(in: 1...3, using: &generator)
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    /// Weighted draws without replacement, in the order drawn.
    static func draw<Item>(
        _ pool: [(item: Item, weight: Double)], count: Int, using generator: inout some RandomNumberGenerator
    ) -> [Item] {
        var pool = pool.filter { $0.weight > 0 }
        var drawn: [Item] = []
        while drawn.count < count, !pool.isEmpty {
            let total = pool.reduce(0) { $0 + $1.weight }
            var roll = Double.random(in: 0..<total, using: &generator)
            var chosen = pool.count - 1
            for (offset, candidate) in pool.enumerated() {
                roll -= candidate.weight
                if roll < 0 {
                    chosen = offset
                    break
                }
            }
            drawn.append(pool.remove(at: chosen).item)
        }
        return drawn
    }
}
