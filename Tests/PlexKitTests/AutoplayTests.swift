import Testing
@testable import PlexKit

@Suite("Autoplay picker")
struct AutoplayTests {
    @Test("Seeds are the queue's artists by track count, the tail counted twice")
    func seedsWeighQueue() {
        let queue = Array(repeating: "Radiohead", count: 6) + Array(repeating: "The Strokes", count: 5)
        let seeds = AutoplayPicker.seeds(from: queue)
        // The last five tracks are all The Strokes: 5 × 2 against 6.
        #expect(seeds.map(\.name) == ["The Strokes", "Radiohead"])
        #expect(seeds.map(\.weight) == [10, 6])
    }

    @Test("Seeds fold spellings together and keep the heaviest five")
    func seedsFoldAndCap() {
        let queue = ["Beyoncé", "Beyonce", "A", "B", "C", "D", "E", "F"]
        let seeds = AutoplayPicker.seeds(from: queue, limit: 5, recent: 0)
        #expect(seeds.count == 5)
        #expect(seeds.first == .init(name: "Beyoncé", weight: 2))
        #expect(seeds.dropFirst().map(\.name) == ["A", "B", "C", "D"])
    }

    @Test("Equal seeds take turns, each giving its closest first")
    func seedsTakeTurns() {
        let seeds = [AutoplayPicker.Seed(name: "Radiohead", weight: 1), .init(name: "The Strokes", weight: 1)]
        let similar = [
            MusicMatch.key("Radiohead"): ["Thom Yorke", "The Smile", "The Strokes"],
            MusicMatch.key("The Strokes"): ["Julian Casablancas", "The Voidz", "Radiohead"],
        ]
        let picks = AutoplayPicker.artists(seeds: seeds, similar: similar, count: 10)
        #expect(picks.map(\.name) == ["Thom Yorke", "Julian Casablancas", "The Smile", "The Voidz"])
        #expect(picks.map(\.seed) == ["Radiohead", "The Strokes", "Radiohead", "The Strokes"])
    }

    @Test("A heavier seed gets more of the turns")
    func weightsShareTurns() {
        let seeds = [AutoplayPicker.Seed(name: "A", weight: 3), .init(name: "B", weight: 1)]
        let similar = ["a": ["a1", "a2", "a3", "a4", "a5", "a6"], "b": ["b1", "b2", "b3"]]
        let picks = AutoplayPicker.artists(seeds: seeds, similar: similar, count: 8)
        #expect(picks.count { $0.seed == "A" } == 6)
        #expect(picks.count { $0.seed == "B" } == 2)
        #expect(picks.prefix(4).contains { $0.seed == "B" })
    }

    @Test("Excluded artists and ones another seed gave are skipped")
    func skipsTaken() {
        let seeds = [AutoplayPicker.Seed(name: "A", weight: 1), .init(name: "B", weight: 1)]
        let similar = ["a": ["Shared", "Used", "Only A"], "b": ["Shared", "Only B"]]
        let picks = AutoplayPicker.artists(seeds: seeds, similar: similar, excluding: ["used"], count: 10)
        #expect(picks.map(\.name) == ["Shared", "Only B", "Only A"])
    }

    @Test("A seed the catalog doesn't know gives nothing")
    func unknownSeed() {
        let seeds = [AutoplayPicker.Seed(name: "Nobody", weight: 5), .init(name: "B", weight: 1)]
        let picks = AutoplayPicker.artists(seeds: seeds, similar: ["b": ["b1"]], count: 3)
        #expect(picks.map(\.name) == ["b1"])
        #expect(AutoplayPicker.artists(seeds: seeds, similar: [:], count: 3).isEmpty)
    }

    @Test("A batch deals each artist's tracks a round at a time")
    func interleaves() {
        #expect(AutoplayPicker.interleaved([[1, 2], [3], [4, 5]]) == [1, 3, 4, 2, 5])
    }
}
