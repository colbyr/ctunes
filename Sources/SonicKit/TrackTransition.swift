import Foundation

/// How one track hands over to the next, by ear: whether what is still
/// ringing at the end sits inside the key the next one is in.
public enum TrackTransition {
    public enum Flow: String, Codable, Sendable {
        /// The ending lands on the next key's tonic chord or near it.
        case smooth
        /// In the next key's scale, or too little pitch to say.
        case neutral
        /// Notes the next key doesn't have.
        case clash
    }

    /// What each pitch class is worth, counted in semitones up from the
    /// next key's tonic: the tonic, fifth and third strong, the rest of
    /// the scale mild, anything outside it against.
    static func weights(_ mode: MusicalKey.Mode) -> [Double] {
        let third = mode == .major ? 4 : 3
        let scale = MusicalKey(tonic: 0, mode: mode).scale
        return (0..<12).map { degree in
            switch degree {
            case 0: 1
            case 7: 0.8
            case third: 0.6
            case _ where scale.contains(degree): 0.25
            default: -1
            }
        }
    }

    /// -1…1 for a chroma (summing to 1) against a key.
    public static func score(chroma: [Float], into key: MusicalKey) -> Double {
        guard chroma.count == 12 else { return 0 }
        let weights = weights(key.mode)
        return (0..<12).reduce(0) { sum, pitchClass in
            sum + Double(chroma[pitchClass]) * weights[((pitchClass - key.tonic) % 12 + 12) % 12]
        }
    }

    /// The tonic chord as a chroma, standing in for an ending that left
    /// no chord of its own (a fade, a drum hit).
    static func triad(_ key: MusicalKey) -> [Float] {
        var chroma = [Float](repeating: 0, count: 12)
        chroma[key.tonic] = 0.5
        chroma[(key.tonic + (key.mode == .major ? 4 : 3)) % 12] = 0.25
        chroma[(key.tonic + 7) % 12] = 0.25
        return chroma
    }

    /// Nil when the next track has no key to land in, or the first has
    /// neither an ending chord nor a key.
    public static func score(from: TrackFeatures, to: TrackFeatures) -> Double? {
        guard let next = to.key else { return nil }
        if let ending = from.end.chroma {
            return score(chroma: ending, into: next)
        }
        guard let key = from.key else { return nil }
        return score(chroma: triad(key), into: next)
    }

    /// At or above this the handover reads as smooth; under `clashBelow`
    /// as a clash. Between two tonic chords that makes the same key, a
    /// fourth or fifth apart and the relative key smooth, and a tritone,
    /// a semitone down or a major third's drop a clash; across the pairs
    /// albums put back to back it is about a quarter smooth, half
    /// neutral and a quarter clash (`notes/sonic-analysis.md`).
    public static let smoothFrom = 0.3
    public static let clashBelow = -0.5

    public static func flow(_ score: Double) -> Flow {
        if score >= smoothFrom { return .smooth }
        return score < clashBelow ? .clash : .neutral
    }

    public static func flow(from: TrackFeatures, to: TrackFeatures) -> Flow? {
        score(from: from, to: to).map(flow)
    }
}
