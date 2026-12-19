import Foundation

/// How far a gap between two of a group's items strays from even, as a
/// share of it. Measured over 500 shuffles of each shape: at 0.3 three
/// artists of ten still ran A B C A B C for most of a queue; at 0.4 the
/// order changes every few tracks, 3% of handovers stay with the artist
/// (12% with only two artists) and three in a row all but never happens
/// between equal groups; at 0.5 it does.
let spreadSway = 0.4

extension Array {
    /// Spotify-style balanced shuffle, after Poláček's 2014 "How to shuffle
    /// songs?" (building on Fiedler's balanced shuffle).
    ///
    /// Items sharing the first key are spread across the unit interval from
    /// a random start, so a group of n lands roughly every 1/n of the result
    /// instead of clumping the way a uniform shuffle does. Within a group
    /// the remaining keys recurse; with no keys left the group is shuffled
    /// uniformly. The result is the sort by position.
    ///
    /// Each gap is drawn on its own, `sway` either side of even, and they
    /// add up, so a group wanders against the others. Even spacing with a
    /// little jitter on each item dealt equal groups round in one fixed
    /// order from top to bottom (A B C A B C), which reads as a pattern
    /// and not a shuffle.
    public func spreadShuffled(
        by keys: [@Sendable (Element) -> String],
        using generator: inout some RandomNumberGenerator
    ) -> [Element] {
        guard let key = keys.first else { return shuffled(using: &generator) }

        // Group in first-seen order so a seeded generator gives one answer.
        var order: [String] = []
        var groups: [String: [Element]] = [:]
        for item in self {
            let k = key(item)
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(item)
        }

        var placed: [(position: Double, item: Element)] = []
        placed.reserveCapacity(count)
        for k in order {
            let inner = groups[k]!.spreadShuffled(by: [@Sendable (Element) -> String](keys.dropFirst()), using: &generator)
            let gaps = inner.indices.map { _ in Double.random(in: (1 - spreadSway)...(1 + spreadSway), using: &generator) }
            let total = gaps.reduce(0, +)
            var position = Double.random(in: 0..<gaps[0], using: &generator)
            for (i, item) in inner.enumerated() {
                if i > 0 { position += gaps[i] }
                placed.append((position / total, item))
            }
        }
        return placed.sorted { $0.position < $1.position }.map(\.item)
    }

    public func spreadShuffled(by keys: [@Sendable (Element) -> String]) -> [Element] {
        var generator = SystemRandomNumberGenerator()
        return spreadShuffled(by: keys, using: &generator)
    }
}

extension Array {
    /// Whole-album shuffle. Groups by `album` in first-seen order, keeps each
    /// group's internal order, spread-shuffles the albums by `artist` so one
    /// artist's records don't run back to back, and flattens.
    public func albumShuffled(
        album: @escaping @Sendable (Element) -> String,
        artist: @escaping @Sendable (Element) -> String,
        using generator: inout some RandomNumberGenerator
    ) -> [Element] {
        var order: [String] = []
        var groups: [String: [Element]] = [:]
        for item in self {
            let k = album(item)
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(item)
        }
        let albums = order.map { groups[$0]! }
        return albums
            .spreadShuffled(by: [{ artist($0[0]) }], using: &generator)
            .flatMap { $0 }
    }

    public func albumShuffled(
        album: @escaping @Sendable (Element) -> String,
        artist: @escaping @Sendable (Element) -> String
    ) -> [Element] {
        var generator = SystemRandomNumberGenerator()
        return albumShuffled(album: album, artist: artist, using: &generator)
    }
}
