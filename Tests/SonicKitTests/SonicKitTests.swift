import AVFAudio
import Foundation
import SQLite3
import Testing
@testable import SonicKit

@Suite("Spectrum and loudness")
struct MeasurementTests {
    @Test("a sine on a bin reads its amplitude squared")
    func spectrumScale() {
        let size = 1_024
        let bin = 64
        let signal = (0..<size * 2).map { Float(0.5 * sin(2 * Double.pi * Double(bin) * Double($0) / Double(size))) }
        let spectrum = Spectrum(size: size)
        var power = [Float](repeating: 0, count: spectrum.binCount)
        spectrum.power(of: signal, centredAt: size, into: &power)
        #expect(abs(power[bin] - 0.25) < 0.005)
        #expect(power.indices.max(by: { power[$0] < power[$1] }) == bin)
    }

    @Test("the K-weighting at 48 kHz is the standard's printed filter")
    func kWeightingCoefficients() {
        let filter = KWeighting(sampleRate: 48_000)
        #expect(abs(filter.shelf.b0 - 1.53512485958697) < 1e-9)
        #expect(abs(filter.shelf.b1 - -2.69169618940638) < 1e-9)
        #expect(abs(filter.shelf.b2 - 1.19839281085285) < 1e-9)
        #expect(abs(filter.shelf.a1 - -1.69065929318241) < 1e-9)
        #expect(abs(filter.shelf.a2 - 0.73248077421585) < 1e-9)
        #expect(abs(filter.highPass.a1 - -1.99004745483398) < 1e-9)
        #expect(abs(filter.highPass.a2 - 0.99007225036621) < 1e-9)
    }

    /// EBU Tech 3341, case 1: a stereo 1 kHz sine at -23 dBFS is -23 LUFS.
    @Test("a stereo 1 kHz sine at -23 dBFS reads -23 LUFS", arguments: [44_100.0, 48_000.0, 96_000.0])
    func loudnessOfReferenceTone(rate: Double) throws {
        let amplitude = pow(10, -23.0 / 20)
        let tone = (0..<Int(rate * 3)).map { Float(amplitude * sin(2 * Double.pi * 1_000 * Double($0) / rate)) }
        var meter = LoudnessMeter(sampleRate: rate, channelCount: 2)
        tone.withUnsafeBufferPointer { meter.process([$0, $0]) }
        #expect(abs(try #require(meter.integrated) - -23) < 0.1)

        // One channel is the same tone from both speakers.
        var mono = LoudnessMeter(sampleRate: rate, channelCount: 1)
        tone.withUnsafeBufferPointer { mono.process([$0]) }
        #expect(abs(try #require(mono.integrated) - -23) < 0.1)
    }

    @Test("silence has no loudness, and a quiet passage is gated out")
    func loudnessGating() throws {
        let rate = 48_000.0
        var silent = LoudnessMeter(sampleRate: rate, channelCount: 2)
        let zeros = [Float](repeating: 0, count: Int(rate * 3))
        zeros.withUnsafeBufferPointer { silent.process([$0, $0]) }
        #expect(silent.integrated == nil)

        // Three seconds at -23, then three at -60: the relative gate drops
        // the quiet half, so the answer stays near -23 rather than -26.
        // The three blocks across the join pass the gate and cost 0.2.
        func tone(_ decibels: Double) -> [Float] {
            let amplitude = pow(10, decibels / 20)
            return (0..<Int(rate * 3)).map { Float(amplitude * sin(2 * Double.pi * 1_000 * Double($0) / rate)) }
        }
        var meter = LoudnessMeter(sampleRate: rate, channelCount: 2)
        for part in [tone(-23), tone(-60)] {
            part.withUnsafeBufferPointer { meter.process([$0, $0]) }
        }
        #expect(abs(try #require(meter.integrated) - -23) < 0.4)
    }

    @Test("a 44.1 kHz stereo file decodes to 16 kHz mono with its loudness")
    func decodesFile() throws {
        let rate = 44_100.0
        let url = FileManager.default.temporaryDirectory.appending(path: "sonic-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let frames = AVAudioFrameCount(rate * 5)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let amplitude = pow(10, -23.0 / 20)
        for channel in 0..<2 {
            let samples = try #require(buffer.floatChannelData)[channel]
            for index in 0..<Int(frames) {
                samples[index] = Float(amplitude * sin(2 * Double.pi * 440 * Double(index) / rate))
            }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }

        let audio = try AudioDecoder.decode(url)
        #expect(abs(audio.duration - 5) < 0.05)
        // 440 Hz K-weights about 0.7 dB under the 1 kHz reference.
        #expect(abs(try #require(audio.loudness) - -23.7) < 0.3)

        let pitches = PitchFrames(audio.samples, sampleRate: audio.sampleRate)
        let loudest = try #require(pitches.frames[5].peaks.max(by: { $0.power < $1.power }))
        #expect(abs(loudest.pitch - 69) < 0.05)

        #expect(throws: SonicError.tooLong(seconds: 5)) {
            try AudioDecoder.decode(url, limit: 2)
        }
        #expect(throws: SonicError.unreadable) {
            try AudioDecoder.decode(URL(fileURLWithPath: "/nonexistent.flac"))
        }
    }
}

@Suite("Tempo")
struct TempoTests {
    @Test("finds a click track's tempo", arguments: [72.0, 90.0, 120.0, 128.0, 150.0])
    func clickTrack(bpm: Double) throws {
        let envelope = OnsetEnvelope(Synth.clicks(bpm: bpm, seconds: 16), sampleRate: Synth.rate)
        let tempo = try #require(Tempo.estimate(envelope))
        #expect(abs(tempo.bpm - bpm) / bpm < 0.01)
        #expect(tempo.confidence > 0.5)
    }

    /// Bare clicks say nothing about which level is the beat, and the
    /// answer goes to the one nearer a walking pace.
    @Test("reads a very fast click track at half time")
    func halfTime() throws {
        let envelope = OnsetEnvelope(Synth.clicks(bpm: 174, seconds: 16), sampleRate: Synth.rate)
        let tempo = try #require(Tempo.estimate(envelope))
        #expect(abs(tempo.bpm - 87) < 0.9)
    }

    @Test("has no tempo for a held tone or a few seconds")
    func noTempo() {
        let tone = Synth.note(57, seconds: 16)
        let estimate = Tempo.estimate(OnsetEnvelope(tone, sampleRate: Synth.rate))
        #expect((estimate?.confidence ?? 0) < 0.2)
        #expect(Tempo.estimate(OnsetEnvelope(Synth.clicks(bpm: 120, seconds: 4), sampleRate: Synth.rate)) == nil)
    }
}

@Suite("Key")
struct KeyTests {
    @Test("names keys the usual way")
    func names() {
        #expect(MusicalKey(tonic: 9, mode: .minor).name == "A minor")
        #expect(MusicalKey(tonic: 3, mode: .major).name == "E♭ major")
        #expect(MusicalKey(tonic: 1, mode: .minor).name == "C♯ minor")
        #expect(MusicalKey(tonic: 0, mode: .major).scale == [0, 2, 4, 5, 7, 9, 11])
        #expect(MusicalKey(tonic: 9, mode: .minor).scale == [0, 2, 4, 5, 7, 9, 11])
    }

    @Test("finds the key of a chord progression")
    func progressions() throws {
        let major = SonicAnalyzer.analyze(
            DecodedAudio(samples: Synth.progression(Synth.cMajor, beat: 1, repeats: 2))
        )
        #expect(major.key == MusicalKey(tonic: 0, mode: .major))
        let minor = SonicAnalyzer.analyze(
            DecodedAudio(samples: Synth.progression(Synth.aMinor, beat: 1, repeats: 2))
        )
        #expect(minor.key == MusicalKey(tonic: 9, mode: .minor))

        // Up a fourth, every pitch class moves and the answer follows.
        let moved = Synth.cMajor.map { $0.map { $0 + 5 } }
        let transposed = SonicAnalyzer.analyze(
            DecodedAudio(samples: Synth.progression(moved, beat: 1, repeats: 2))
        )
        #expect(transposed.key == MusicalKey(tonic: 5, mode: .major))
    }

    @Test("measures the tuning and reads the key through it", arguments: [-30.0, 0.0, 35.0])
    func tuning(cents: Double) throws {
        let signal = Synth.progression(Synth.cMajor, beat: 1, repeats: 2, cents: cents)
        let features = SonicAnalyzer.analyze(DecodedAudio(samples: signal))
        #expect(abs(features.tuning - cents) < 5)
        #expect(features.key == MusicalKey(tonic: 0, mode: .major))
    }

    @Test("a single chord's chroma is its three notes")
    func chordChroma() throws {
        let pitches = PitchFrames(Synth.chord([55, 59, 62], seconds: 4), sampleRate: Synth.rate)
        let chroma = try #require(pitches.chroma(tuning: 0))
        // G, B, D and the harmonics that land on them (D's fifth is A).
        #expect(chroma[7] + chroma[11] + chroma[2] > 0.75)
        #expect(abs(chroma.reduce(0, +) - 1) < 1e-4)
    }
}

@Suite("Edges")
struct EdgeTests {
    private func band(seconds: Double) -> [Float] {
        Synth.mix(
            Synth.progression(Synth.cMajor, beat: 0.5, repeats: Int(seconds / 2)),
            Synth.clicks(bpm: 120, seconds: seconds, amplitude: 0.2)
        )
    }

    @Test("a hard stop is a cold ending, with the silence around it measured")
    func coldEnding() throws {
        let signal = Synth.silence(1.5) + band(seconds: 12) + Synth.silence(3)
        let features = SonicAnalyzer.analyze(DecodedAudio(samples: signal))
        #expect(features.start.kind == .cold)
        #expect(abs(features.start.silence - 1.5) < 0.1)
        #expect(features.end.kind == .cold)
        #expect(abs(features.end.silence - 3) < 0.4)
        #expect(features.end.chroma != nil)
    }

    @Test("a last chord left to ring is a ring-out, and its chroma is that chord")
    func ringOut() throws {
        // Ends on G major, the dominant, rather than the key's own chord.
        let signal = band(seconds: 12) + Synth.chord([43, 55, 59, 62], seconds: 6, decay: 10) + Synth.silence(1)
        let features = SonicAnalyzer.analyze(DecodedAudio(samples: signal))
        #expect(features.end.kind == .ringOut)
        #expect(features.end.ramp > 2)
        let chroma = try #require(features.end.chroma)
        #expect(chroma[7] + chroma[11] + chroma[2] > 0.7)
    }

    @Test("music that keeps playing as the level falls is a fade, with no ending chord")
    func fadeOut() {
        let signal = Synth.fadingOut(band(seconds: 24), over: 10) + Synth.silence(1)
        let features = SonicAnalyzer.analyze(DecodedAudio(samples: signal))
        #expect(features.end.kind == .fade)
        #expect(features.end.ramp > 3)
        #expect(features.end.chroma == nil)
    }

    @Test("a slow rise to full level is a gradual start")
    func gradualStart() {
        let signal = Array(Synth.fadingOut(Array(band(seconds: 10).reversed()), over: 8, depth: 50).reversed())
            + band(seconds: 10)
        let features = SonicAnalyzer.analyze(DecodedAudio(samples: signal))
        #expect(features.start.kind == .gradual)
        #expect(features.start.ramp > 3)
    }

    @Test("silence throughout has no edges and no key")
    func silence() {
        let features = SonicAnalyzer.analyze(DecodedAudio(samples: Synth.silence(12)))
        #expect(features.key == nil)
        #expect(features.bpm == nil)
        #expect(features.end.chroma == nil)
        #expect(features.end.silence == 12)
    }
}

@Suite("Transitions")
struct TransitionTests {
    private func chroma(_ pitchClasses: [Int]) -> [Float] {
        var chroma = [Float](repeating: 0, count: 12)
        for pitchClass in pitchClasses { chroma[pitchClass] = 1 / Float(pitchClasses.count) }
        return chroma
    }

    @Test("an ending chord scores by where it sits in the next key")
    func scores() {
        let cMajor = MusicalKey(tonic: 0, mode: .major)
        let tonic = TrackTransition.score(chroma: chroma([0, 4, 7]), into: cMajor)
        let dominant = TrackTransition.score(chroma: chroma([7, 11, 2]), into: cMajor)
        let relative = TrackTransition.score(chroma: chroma([9, 0, 4]), into: cMajor)
        let tritone = TrackTransition.score(chroma: chroma([6, 10, 1]), into: cMajor)
        #expect(tonic > dominant)
        #expect(dominant > 0)
        #expect(relative > dominant)
        #expect(abs(tritone - -1) < 1e-6)

        // The same chord against a key a semitone up clashes.
        #expect(TrackTransition.score(chroma: chroma([0, 4, 7]), into: MusicalKey(tonic: 1, mode: .major)) < 0)
    }

    @Test("a fade is scored by its key's tonic chord")
    func fadeFallsBackToKey() throws {
        func features(key: MusicalKey?, ending: [Float]?) -> TrackFeatures {
            TrackFeatures(
                version: 1, duration: 200, bpm: nil, bpmConfidence: nil, key: key, keyStrength: nil, tuning: 0,
                loudness: nil, brightness: 0, activity: 0, chroma: nil,
                start: TrackStart(kind: .cold, silence: 0, ramp: 0, chroma: nil),
                end: TrackEnd(kind: ending == nil ? .fade : .cold, silence: 0, ramp: 0, chroma: ending)
            )
        }
        let c = MusicalKey(tonic: 0, mode: .major)
        let g = MusicalKey(tonic: 7, mode: .major)
        let fSharp = MusicalKey(tonic: 6, mode: .major)
        let same = try #require(TrackTransition.score(from: features(key: c, ending: nil), to: features(key: c, ending: nil)))
        let fifth = try #require(TrackTransition.score(from: features(key: c, ending: nil), to: features(key: g, ending: nil)))
        let far = try #require(TrackTransition.score(from: features(key: c, ending: nil), to: features(key: fSharp, ending: nil)))
        #expect(same > fifth)
        #expect(fifth > 0)
        #expect(abs(far - -1) < 1e-6)
        // An ending chord wins over the key when there is one.
        let held = try #require(TrackTransition.score(
            from: features(key: fSharp, ending: chroma([0, 4, 7])), to: features(key: c, ending: nil)
        ))
        #expect(held == TrackTransition.score(chroma: chroma([0, 4, 7]), into: c))
        #expect(held > 0.5)
        #expect(TrackTransition.score(from: features(key: c, ending: nil), to: features(key: nil, ending: nil)) == nil)

        // The grades: a fifth away is smooth, a whole step is neither,
        // a tritone clashes, and no key is no grade.
        let d = MusicalKey(tonic: 2, mode: .major)
        #expect(TrackTransition.flow(from: features(key: c, ending: nil), to: features(key: g, ending: nil)) == .smooth)
        #expect(TrackTransition.flow(from: features(key: c, ending: nil), to: features(key: d, ending: nil)) == .neutral)
        #expect(TrackTransition.flow(from: features(key: c, ending: nil), to: features(key: fSharp, ending: nil)) == .clash)
        #expect(TrackTransition.flow(from: features(key: c, ending: nil), to: features(key: nil, ending: nil)) == nil)
    }
}

@Suite("Seams")
struct SeamTests {
    private func features(key: Int?, loudness: Double?) -> TrackFeatures {
        TrackFeatures(
            version: 1, duration: 200, bpm: nil, bpmConfidence: nil,
            key: key.map { MusicalKey(tonic: $0, mode: .major) }, keyStrength: nil, tuning: 0,
            loudness: loudness, brightness: 0, activity: 0, chroma: nil,
            start: TrackStart(kind: .cold, silence: 0, ramp: 0, chroma: nil),
            end: TrackEnd(kind: .fade, silence: 0, ramp: 0, chroma: nil)
        )
    }

    @Test("a clash of key or a jump in loudness is rough, and an unknown track never is")
    func rough() {
        let c = features(key: 0, loudness: -10)
        #expect(!Seam.isRough(from: c, to: features(key: 7, loudness: -10)))
        #expect(Seam.isRough(from: c, to: features(key: 6, loudness: -10)))
        #expect(Seam.isRough(from: c, to: features(key: 7, loudness: -17)))
        #expect(!Seam.isRough(from: c, to: features(key: 7, loudness: -15)))
        #expect(!Seam.isRough(from: c, to: features(key: nil, loudness: nil)))
        #expect(!Seam.isRough(from: c, to: nil))
        #expect(!Seam.isRough(from: nil, to: c))
        // And why: the key, how much louder or quieter, or both.
        #expect(Seam.reasons(from: c, to: features(key: 6, loudness: -10)) == [.key])
        #expect(Seam.reasons(from: c, to: features(key: 7, loudness: -17)) == [.loudness(-7)])
        #expect(Seam.reasons(from: c, to: features(key: 6, loudness: -2)) == [.key, .loudness(8)])
        #expect(Seam.reasons(from: c, to: features(key: 7, loudness: -10)).isEmpty)
        // And what it costs an order: the key well over the loudness.
        #expect(Seam.cost(from: c, to: features(key: 6, loudness: -10)) == Seam.keyCost)
        #expect(Seam.cost(from: c, to: features(key: 7, loudness: -17)) == 1)
        #expect(Seam.cost(from: c, to: features(key: 6, loudness: -2)) == Seam.keyCost + 1)
        #expect(Seam.cost(from: c, to: features(key: 7, loudness: -10)) == 0)
        #expect(Seam.cost(from: c, to: nil) == 0)
    }

    /// An artist and a color: two of one color in a row is the rough
    /// seam here, so every property can be read off the letters.
    private struct Item: Equatable {
        let artist: Int
        let color: Int
    }

    private func repaired(
        _ items: [Item], reach: Int = 4, drift: Int = 6, passes: Int = 4
    ) -> (items: [Item], repair: SeamRepair) {
        let repair = items.seamsRepaired(
            reach: reach, drift: drift, passes: passes,
            cost: { $0.color == $1.color ? 1 : 0 }, together: { $0.artist == $1.artist }
        )
        return (repair.order.map { items[$0] }, repair)
    }

    @Test("a rough seam is mended by the nearest swap that helps")
    func mends() {
        let items = [Item(artist: 0, color: 0), Item(artist: 1, color: 0), Item(artist: 2, color: 1), Item(artist: 3, color: 2)]
        let (out, repair) = repaired(items)
        #expect(repair.before == 1)
        #expect(repair.after == 0)
        #expect(repair.order == [0, 2, 1, 3])
        #expect(out.roughSeams { $0.color == $1.color } == repair.after)
        #expect(out.first == items.first)
    }

    @Test("an order with nothing rough, or nothing known, comes back as it was")
    func leavesAlone() {
        let items = (0..<20).map { Item(artist: $0 % 5, color: $0) }
        #expect(repaired(items).repair == SeamRepair(order: Array(0..<20), before: 0, after: 0))
        #expect([Item]().seamsRepaired(cost: { _, _ in 1 }, together: { _, _ in false }).order.isEmpty)
        #expect([items[0]].seamsRepaired(cost: { _, _ in 1 }, together: { _, _ in false }).order == [0])
        // Every seam rough and no swap that helps: nothing moves.
        let same = (0..<10).map { Item(artist: $0, color: 0) }
        let stuck = repaired(same).repair
        #expect(stuck.order == Array(0..<10))
        #expect(stuck.before == 9)
        #expect(stuck.after == 9)
    }

    @Test("over random orders it only removes rough seams, keeps artists apart and nothing drifts far")
    func holdsOverRandomOrders() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let items = (0..<60).map { _ in
                Item(artist: Int.random(in: 0..<8, using: &generator), color: Int.random(in: 0..<3, using: &generator))
            }
            let (out, repair) = repaired(items)
            #expect(repair.order.sorted() == Array(0..<60))
            #expect(repair.order.first == 0)
            #expect(repair.before == items.roughSeams { $0.color == $1.color })
            #expect(repair.after == out.roughSeams { $0.color == $1.color })
            #expect(repair.after <= repair.before)
            #expect(out.roughSeams { $0.artist == $1.artist } <= items.roughSeams { $0.artist == $1.artist })
            for (place, began) in repair.order.enumerated() { #expect(abs(place - began) <= 6) }
        }
    }

    @Test("the costlier seam goes at the price of a cheaper one")
    func tradesDown() {
        // Two of a color in a row costs 4 and a change of level 1, as a
        // clash of key does against a jump in loudness. The swap leaves
        // as many seams with a cost as there were and is still made.
        struct Track { let color: Int, level: Int }
        let tracks = [Track(color: 0, level: 0), Track(color: 0, level: 0), Track(color: 1, level: 9)]
        let repair = tracks.seamsRepaired(
            cost: { ($0.color == $1.color ? 4 : 0) + ($0.level == $1.level ? 0 : 1) }, together: { _, _ in false }
        )
        #expect(repair == SeamRepair(order: [0, 2, 1], before: 5, after: 2))
    }

    @Test("the track before a seam moves when the one after it has nowhere to go")
    func movesTheOutgoing() {
        // The rough seam is the last one: nothing after it to swap in,
        // and the first item stays, so the track going out moves back.
        let items = [Item(artist: 0, color: 9), Item(artist: 1, color: 8), Item(artist: 2, color: 0), Item(artist: 3, color: 0)]
        let repair = repaired(items).repair
        #expect(repair == SeamRepair(order: [0, 2, 1, 3], before: 1, after: 0))
    }

    @Test("a swap that would put one artist's tracks together is passed over")
    func keepsArtistsApart() {
        // Swapping in the next one mends the seam and brings the two 1s
        // together; the one after it mends it without.
        let items = [Item(artist: 0, color: 0), Item(artist: 1, color: 0), Item(artist: 2, color: 1), Item(artist: 1, color: 2)]
        let near = repaired(items, reach: 1).repair
        #expect(near.order == [0, 1, 2, 3])
        #expect(near.after == 1)
        let far = repaired(items, reach: 2).repair
        #expect(far.order == [0, 3, 2, 1])
        #expect(far.after == 0)
    }
}

@Suite("Feature store")
struct FeatureStoreTests {
    private func features(bpm: Double, version: Int = TrackFeatures.currentVersion) -> TrackFeatures {
        TrackFeatures(
            version: version, duration: 200, bpm: bpm, bpmConfidence: 0.5,
            key: MusicalKey(tonic: 9, mode: .minor), keyStrength: 0.8, tuning: 3, loudness: -9.5,
            brightness: 600, activity: 1.2, chroma: [Float](repeating: 1 / 12, count: 12),
            start: TrackStart(kind: .cold, silence: 0.1, ramp: 0.2, chroma: nil),
            end: TrackEnd(kind: .ringOut, silence: 2, ramp: 3, chroma: [Float](repeating: 1 / 12, count: 12))
        )
    }

    @Test("keeps records and their names across a reopen, overwrites by key, and skips another version's")
    func roundTrip() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "sonic-\(UUID().uuidString)/Sonic.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let store = try FeatureStore(url: url)
            #expect(await store.all().isEmpty)
            await store.save(features(bpm: 100), for: "plex://track/a")
            await store.save(features(bpm: 120), for: "plex://track/a")
            await store.save(features(bpm: 90), for: "M/42", alias: "M/42", group: "M/album")
            await store.save(features(bpm: 120), for: "plex://track/a", alias: "M/7")
            await store.name("N/9", as: .init(key: "plex://track/a", group: "N/album"))
            await store.save(features(bpm: 80, version: TrackFeatures.currentVersion + 1), for: "plex://track/old")
        }
        let reopened = try FeatureStore(url: url)
        let all = await reopened.all()
        #expect(all.count == 2)
        #expect(all["plex://track/a"] == features(bpm: 120))
        #expect(all["M/42"]?.bpm == 90)
        #expect(all["plex://track/old"] == nil)
        #expect(await reopened.names() == [
            "M/42": .init(key: "M/42", group: "M/album"),
            "M/7": .init(key: "plex://track/a", group: nil),
            "N/9": .init(key: "plex://track/a", group: "N/album"),
        ])

        await reopened.removeAll()
        #expect(await reopened.all().isEmpty)
        #expect(await reopened.names().isEmpty)
    }

    @Test("files many at once, and forgets what was filed before a reset")
    func batchAndReset() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "sonic-\(UUID().uuidString)/Sonic.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try FeatureStore(url: url)
        await store.save((1...300).map { index in
            .init(key: "M/\(index)", alias: "M/\(index)", group: "M/\(index / 10)", features: features(bpm: Double(60 + index % 100)))
        })
        #expect(await store.all().count == 300)
        #expect(await store.names()["M/42"] == .init(key: "M/42", group: "M/4"))

        try await Task.sleep(for: .milliseconds(20))
        let reset = Date()
        try await Task.sleep(for: .milliseconds(20))
        await store.save(features(bpm: 111), for: "plex://track/new", alias: "M/999", group: "M/99")
        await store.removeAll(before: reset)
        #expect(await store.all().keys.sorted() == ["plex://track/new"])
        #expect(await store.names() == ["M/999": .init(key: "plex://track/new", group: "M/99")])
    }

    @Test("a file from the first build gains the group column")
    func migrates() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "sonic-\(UUID().uuidString)/Sonic.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
        sqlite3_exec(handle, """
            CREATE TABLE aliases (alias TEXT PRIMARY KEY, key TEXT NOT NULL) WITHOUT ROWID;
            INSERT INTO aliases VALUES ('M/7', 'plex://track/a');
            """, nil, nil, nil)
        sqlite3_close(handle)

        let store = try FeatureStore(url: url)
        #expect(await store.names() == ["M/7": .init(key: "plex://track/a", group: nil)])
        await store.name("M/7", as: .init(key: "plex://track/a", group: "M/album"))
        #expect(await store.names()["M/7"]?.group == "M/album")
    }
}

@Suite("Feature pack")
struct FeaturePackTests {
    private func features(
        bpm: Double? = 117.46, confidence: Double? = 0.5, key: MusicalKey? = MusicalKey(tonic: 9, mode: .minor),
        loudness: Double? = -9.57, end: TrackEnd.Kind = .ringOut, chord: [Float]? = [0.5, 0, 0, 0, 0.25, 0, 0, 0.25, 0, 0, 0, 0]
    ) -> TrackFeatures {
        TrackFeatures(
            version: TrackFeatures.currentVersion, duration: 251.34, bpm: bpm, bpmConfidence: bpm == nil ? nil : confidence,
            key: key, keyStrength: key == nil ? nil : 0.81, tuning: -7, loudness: loudness,
            brightness: 1_843.2, activity: 1.37, chroma: [Float](repeating: 1 / 12, count: 12),
            start: TrackStart(kind: .gradual, silence: 0.35, ramp: 4.2, chroma: [Float](repeating: 1 / 12, count: 12)),
            end: TrackEnd(kind: end, silence: 1.25, ramp: 6.5, chroma: chord)
        )
    }

    private func tracks(_ pack: Data?) -> [PackedTrack]? {
        guard let pack, case .tracks(let tracks, _) = FeaturePack.read(pack) else { return nil }
        return tracks
    }

    @Test("a record comes back as it went, to the precision anything reads it at")
    func roundTrip() throws {
        let original = features()
        let pack = try #require(FeaturePack.pack([PackedTrack(track: 4_000_000_123, album: 77, features: original)], epoch: 1_800_000_000.5))
        guard case .tracks(let read, let epoch) = FeaturePack.read(pack) else {
            Issue.record("not this build's pack")
            return
        }
        #expect(epoch == 1_800_000_000.5)
        let track = try #require(read.first)
        #expect(track.track == 4_000_000_123)
        #expect(track.album == 77)
        let back = track.features
        #expect(back.version == TrackFeatures.currentVersion)
        #expect(abs(back.duration - original.duration) < 0.06)
        #expect(abs(back.bpm! - 117.46) < 0.006)
        #expect(abs(back.bpmConfidence! - 0.5) < 0.003)
        #expect(back.key == original.key)
        #expect(abs(back.keyStrength! - 0.81) < 0.005)
        #expect(back.tuning == -7)
        #expect(abs(back.loudness! - -9.57) < 0.006)
        #expect(abs(back.brightness - 1_843) < 0.6)
        #expect(abs(back.activity - 1.37) < 1e-6)
        #expect(back.start.kind == .gradual)
        #expect(abs(back.start.silence - 0.35) < 0.006)
        #expect(abs(back.start.ramp - 4.2) < 0.006)
        #expect(back.end.kind == .ringOut)
        #expect(abs(back.end.silence - 1.25) < 0.006)
        #expect(abs(back.end.ramp - 6.5) < 0.006)
        let chord = try #require(back.end.chroma)
        #expect(zip(chord, original.end.chroma!).allSatisfy { abs($0 - $1) < 0.003 })
        // The two chromas nothing reads stay behind.
        #expect(back.chroma == nil)
        #expect(back.start.chroma == nil)
        // And it hands over to the next track as the original does.
        let next = features(key: MusicalKey(tonic: 0, mode: .major))
        #expect(TrackTransition.flow(from: back, to: next) == TrackTransition.flow(from: original, to: next))
    }

    @Test("what a track lacks is still lacking, and every ending keeps its kind")
    func optionals() throws {
        let bare = features(bpm: nil, key: nil, loudness: nil, end: .fade, chord: nil)
        let cold = features(end: .cold)
        let read = try #require(tracks(FeaturePack.pack([
            PackedTrack(track: 1, album: 1, features: bare), PackedTrack(track: 2, album: 1, features: cold),
        ], epoch: 0)))
        #expect(read[0].features.bpm == nil)
        #expect(read[0].features.bpmConfidence == nil)
        #expect(read[0].features.key == nil)
        #expect(read[0].features.keyStrength == nil)
        #expect(read[0].features.loudness == nil)
        #expect(read[0].features.end.kind == .fade)
        #expect(read[0].features.end.chroma == nil)
        #expect(read[1].features.end.kind == .cold)
        #expect(read[1].features.key == MusicalKey(tonic: 9, mode: .minor))
    }

    @Test("a tempo stays on its side of the line it is shown from", arguments: [0.0999, 0.1, 0.101, 0.098])
    func steadyTempo(confidence: Double) throws {
        let read = try #require(tracks(FeaturePack.pack(
            [PackedTrack(track: 1, album: 1, features: features(confidence: confidence))], epoch: 0
        )))
        #expect((read[0].features.bpmConfidence! >= 0.1) == (confidence >= 0.1))
    }

    @Test("a later build's pack is left alone, and an older analysis or anything else is replaced")
    func foreign() throws {
        let pack = try #require(FeaturePack.pack([PackedTrack(track: 1, album: 1, features: features())], epoch: 0))
        var later = pack
        later[0] = FeaturePack.format + 1
        #expect(FeaturePack.read(later) == .newer)
        var newerAnalysis = pack
        newerAnalysis[1] = UInt8(TrackFeatures.currentVersion + 1)
        #expect(FeaturePack.read(newerAnalysis) == .newer)
        var olderAnalysis = pack
        olderAnalysis[1] = UInt8(TrackFeatures.currentVersion - 1)
        #expect(FeaturePack.read(olderAnalysis) == .stale)
        // This build's header over something that isn't its records.
        #expect(FeaturePack.read(pack.prefix(11) + Data("not a pack at all".utf8)) == .stale)
        #expect(FeaturePack.read(pack.prefix(20)) == .stale)
        #expect(FeaturePack.read(Data()) == .stale)
        #expect(FeaturePack.pack([], epoch: 0) == nil)
    }

    @Test("iCloud's copy of a track stands, this device's are added, and whole albums are left out over the limit")
    func merges() {
        func track(_ track: UInt32, album: UInt32, bpm: Double = 100) -> PackedTrack {
            PackedTrack(track: track, album: album, features: features(bpm: bpm))
        }
        let cloud = [track(1, album: 10), track(2, album: 10)]
        let merged = FeaturePack.merged(cloud, adding: [track(2, album: 10, bpm: 140), track(9, album: 5), track(3, album: 10)])
        #expect(merged.map(\.track) == [9, 1, 2, 3])
        #expect(merged[2].features.bpm == 100)
        // Nothing to add leaves it as iCloud has it.
        #expect(FeaturePack.merged(cloud, adding: [track(1, album: 10, bpm: 140)]) == cloud)

        // Album 30 doesn't fit after 10 and 20; the smaller 40 still does.
        let three = (1...3).map { track($0, album: 10) } + (4...6).map { track($0, album: 20) }
            + (7...10).map { track($0, album: 30) } + [track(11, album: 40)]
        let limited = FeaturePack.merged(Array(three.reversed()), adding: [], limit: 7)
        #expect(limited.map(\.track) == [1, 2, 3, 4, 5, 6, 11])
        // Whichever device does it, and whichever side holds what.
        #expect(FeaturePack.merged(Array(three.prefix(5)), adding: Array(three.dropFirst(5)), limit: 7) == limited)
    }

    @Test("a full pack is a small value, and albums spread over the packs")
    func size() throws {
        var generator = SystemRandomNumberGenerator()
        let full = (0..<FeaturePack.bucketLimit).map { index in
            PackedTrack(track: UInt32(50_000 + index), album: UInt32(4_000 + index / 12), features: features(
                bpm: Double.random(in: 60...180, using: &generator), confidence: Double.random(in: 0...1, using: &generator),
                key: MusicalKey(tonic: Int.random(in: 0..<12, using: &generator), mode: .major),
                loudness: Double.random(in: -20 ... -5, using: &generator),
                chord: (0..<12).map { _ in Float.random(in: 0...0.3, using: &generator) }
            ))
        }
        let pack = try #require(FeaturePack.pack(full, epoch: 0))
        // 32 of them a server, in a store that holds 1 MB for the app.
        #expect(pack.count < 22_000)
        #expect(tracks(pack)?.count == FeaturePack.bucketLimit)
        #expect(Set((0..<200).map { FeaturePack.bucket(album: $0) }).count == FeaturePack.buckets)
        #expect(FeaturePack.bucket(album: 4_000_000_000) < FeaturePack.buckets)
    }
}
