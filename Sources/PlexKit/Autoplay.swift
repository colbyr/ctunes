import Foundation

/// Whose songs autoplay appends when a queue is about to run out
/// (`notes/autoplay.md`). The similarity is Apple Music's: each seed
/// artist's similar artists, in the order the catalog gives them, closest
/// first. Measured on a real library, two seeds never named the same
/// artist, so there is no overlap to rank by; the seeds take turns
/// instead, and a queue of two artists leads to both neighbourhoods.
///
/// Pure, so the turn-taking is tested without MusicKit.
public enum AutoplayPicker {
    public struct Seed: Equatable, Sendable {
        public let name: String
        public let weight: Double

        public init(name: String, weight: Double) {
            self.name = name
            self.weight = weight
        }
    }

    public struct Pick: Equatable, Sendable {
        /// The artist to play, as the catalog names them.
        public let name: String
        /// The seed whose list they came from.
        public let seed: String
    }

    /// The seeds a queue gives: its artists by how many of the listener's
    /// own tracks each has, the last `recent` tracks counted twice so the
    /// autoplay follows where the queue ended up, the heaviest `limit`
    /// kept. `artists` is one name per track, in play order.
    public static func seeds(from artists: [String], limit: Int = 5, recent: Int = 5) -> [Seed] {
        var order: [String] = []
        var names: [String: String] = [:]
        var weights: [String: Double] = [:]
        for (offset, name) in artists.enumerated() {
            let key = MusicMatch.key(name)
            guard !key.isEmpty else { continue }
            if names[key] == nil {
                names[key] = name
                order.append(key)
            }
            weights[key, default: 0] += offset >= artists.count - recent ? 2 : 1
        }
        let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        return order
            .sorted { a, b in
                let (wa, wb) = (weights[a] ?? 0, weights[b] ?? 0)
                return wa == wb ? (position[a] ?? 0) < (position[b] ?? 0) : wa > wb
            }
            .prefix(limit)
            .map { Seed(name: names[$0] ?? $0, weight: weights[$0] ?? 1) }
    }

    /// The next `count` artists. The seeds take turns in proportion to
    /// their weights, and each turn gives that seed's closest similar
    /// artist not yet taken. `similar` is each seed's list by the seed's
    /// folded name (`MusicMatch.key`); `excluding` holds folded names to
    /// leave out. A seed is never a pick: Radiohead's list names The
    /// Strokes, and the listener queued both already.
    public static func artists(
        seeds: [Seed], similar: [String: [String]], excluding: Set<String> = [], count: Int
    ) -> [Pick] {
        var taken = excluding.union(seeds.map { MusicMatch.key($0.name) })
        var remaining: [[String]] = seeds.map { similar[MusicMatch.key($0.name)] ?? [] }
        var credit = [Double](repeating: 0, count: seeds.count)
        var picks: [Pick] = []
        while picks.count < count {
            // Drop what another seed's turn already took.
            for index in remaining.indices {
                remaining[index].removeAll { taken.contains(MusicMatch.key($0)) }
            }
            let live = remaining.indices.filter { !remaining[$0].isEmpty }
            guard !live.isEmpty else { break }
            // Smooth weighted round robin: everyone earns their weight,
            // the richest plays and pays the round's total.
            let total = live.reduce(0) { $0 + max(seeds[$1].weight, 0.01) }
            for index in live { credit[index] += max(seeds[index].weight, 0.01) }
            guard let turn = live.max(by: { credit[$0] < credit[$1] }) else { break }
            credit[turn] -= total
            let name = remaining[turn].removeFirst()
            taken.insert(MusicMatch.key(name))
            picks.append(Pick(name: name, seed: seeds[turn].name))
        }
        return picks
    }

    /// One batch's order: the artists' tracks dealt round by round, so two
    /// songs by one artist never sit together unless they are all that is
    /// left.
    public static func interleaved<Track>(_ groups: [[Track]]) -> [Track] {
        var out: [Track] = []
        var round = 0
        while true {
            let row = groups.compactMap { $0.indices.contains(round) ? $0[round] : nil }
            guard !row.isEmpty else { return out }
            out += row
            round += 1
        }
    }
}
