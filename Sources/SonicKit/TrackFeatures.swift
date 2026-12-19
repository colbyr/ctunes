import Foundation

/// What the analysis keeps about one track: a few hundred bytes.
public struct TrackFeatures: Codable, Sendable, Equatable {
    /// Bumped when the analysis changes enough that stored records
    /// should be redone.
    public static let currentVersion = 1

    public var version: Int
    /// Seconds analysed.
    public var duration: Double
    public var bpm: Double?
    /// 0…1, see `TempoEstimate.confidence`.
    public var bpmConfidence: Double?
    public var key: MusicalKey?
    /// -1…1, see `KeyEstimate.strength`.
    public var keyStrength: Double?
    /// Cents from A = 440.
    public var tuning: Double
    /// Integrated loudness, LUFS.
    public var loudness: Double?
    /// Spectral centroid in Hz: low for a bass-heavy or muffled track,
    /// high for cymbals and distortion. Measured under 8 kHz.
    public var brightness: Double
    /// Mean onset strength: how much keeps happening. With loudness and
    /// brightness, the raw material of "energy".
    public var activity: Double
    /// The whole track's pitch classes, C first, summing to 1.
    public var chroma: [Float]?
    public var start: TrackStart
    public var end: TrackEnd
}

public enum SonicAnalyzer {
    public static func analyze(_ url: URL, profile: KeyProfile = .krumhansl) throws -> TrackFeatures {
        analyze(try AudioDecoder.decode(url), profile: profile)
    }

    public static func analyze(_ audio: DecodedAudio, profile: KeyProfile = .krumhansl) -> TrackFeatures {
        let onsets = OnsetEnvelope(audio.samples, sampleRate: audio.sampleRate)
        let tempo = Tempo.estimate(onsets)
        let pitches = PitchFrames(audio.samples, sampleRate: audio.sampleRate)
        let tuning = pitches.tuning()
        let chroma = pitches.chroma(tuning: tuning)
        let key = chroma.flatMap { KeyFinder.estimate(chroma: $0, profile: profile) }
        let level = LevelEnvelope(audio.samples, sampleRate: audio.sampleRate)
        let edges = Edges.find(level: level, onsets: onsets, pitches: pitches, tuning: tuning)
        let activity = onsets.values.isEmpty
            ? 0 : Double(onsets.values.reduce(0, +)) / Double(onsets.values.count)
        return TrackFeatures(
            version: TrackFeatures.currentVersion,
            duration: audio.duration,
            bpm: tempo?.bpm,
            bpmConfidence: tempo?.confidence,
            key: key?.key,
            keyStrength: key?.strength,
            tuning: tuning,
            loudness: audio.loudness,
            brightness: onsets.centroid,
            activity: activity,
            chroma: chroma,
            start: edges.start,
            end: edges.end
        )
    }
}
