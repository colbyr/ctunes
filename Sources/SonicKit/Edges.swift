import Accelerate
import Foundation

/// How a track begins: what a listener hears first, and how soon.
public struct TrackStart: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// At full level within a second and a half.
        case cold
        /// A fade-in or a quiet introduction.
        case gradual
    }

    public var kind: Kind
    /// Seconds of silence before the first sound.
    public var silence: Double
    /// Seconds from the first sound to full level.
    public var ramp: Double
    /// The pitch classes of the first three seconds, C first, summing to
    /// 1; nil when they hold no pitch (a count-in, a drum fill).
    public var chroma: [Float]?
}

/// How a track ends: what is still sounding when the next one starts.
public struct TrackEnd: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// Stops at full level: a hard stop or a short last hit.
        case cold
        /// A last chord or note left to die away.
        case ringOut
        /// The music keeps going while the level falls.
        case fade
    }

    public var kind: Kind
    /// Seconds of silence after the last sound.
    public var silence: Double
    /// Seconds from the last moment at full level to silence.
    public var ramp: Double
    /// The pitch classes of what is held at the end: the last two seconds
    /// of a cold ending, the first three of a ring-out. Nil for a fade,
    /// which leaves nothing in particular behind, or with no pitch.
    public var chroma: [Float]?
}

/// RMS level every 50 ms, in dBFS.
struct LevelEnvelope {
    static let hop = 800

    var decibels: [Float]
    var frameRate: Double
    /// The level of the track's loud passages: the 80th percentile.
    var body: Float
    /// Under this a frame is silence: 45 dB below the body, and never
    /// above -30 or below -70 dBFS.
    var quiet: Float { min(-30, max(body - 45, -70)) }
    /// At or above this a frame is at full level.
    var full: Float { body - 10 }

    init(_ signal: [Float], sampleRate: Double) {
        frameRate = sampleRate / Double(Self.hop)
        let count = signal.count / Self.hop
        var decibels = [Float](repeating: -120, count: count)
        signal.withUnsafeBufferPointer { pointer in
            for frame in 0..<count {
                var meanSquare: Float = 0
                vDSP_measqv(pointer.baseAddress! + frame * Self.hop, 1, &meanSquare, vDSP_Length(Self.hop))
                decibels[frame] = 10 * log10(max(meanSquare, 1e-12))
            }
        }
        self.decibels = decibels
        let sorted = decibels.sorted()
        body = sorted.isEmpty ? -120 : sorted[min(sorted.count - 1, sorted.count * 8 / 10)]
    }

    func seconds(_ frame: Int) -> Double { Double(frame) / frameRate }
}

enum Edges {
    /// A tail shorter than this is a cold ending or a cold start.
    static let coldRamp = 1.5
    /// A fade is at least this long; a shorter tail with music in it is
    /// a ring-out with a stray hit.
    static let shortestFade = 3.0
    /// Strong onsets a second in the tail for it to be a fade: frames of
    /// the onset envelope above the 90th percentile of the thirty seconds
    /// before it, which by construction run at ten a second there. Songs
    /// with known endings put a ringing chord under 1 and a fade with the
    /// band still playing at 1.8 and up (notes/sonic-analysis.md).
    static let fadeAttacks = 1.5

    static func find(
        level: LevelEnvelope, onsets: OnsetEnvelope, pitches: PitchFrames, tuning: Double
    ) -> (start: TrackStart, end: TrackEnd) {
        let frames = level.decibels
        let duration = level.seconds(frames.count)
        guard let first = frames.firstIndex(where: { $0 >= level.quiet }),
              let last = frames.lastIndex(where: { $0 >= level.quiet }),
              let firstFull = frames.firstIndex(where: { $0 >= level.full }),
              let lastFull = frames.lastIndex(where: { $0 >= level.full })
        else {
            return (
                TrackStart(kind: .cold, silence: duration, ramp: 0, chroma: nil),
                TrackEnd(kind: .cold, silence: duration, ramp: 0, chroma: nil)
            )
        }
        let audibleStart = level.seconds(first)
        let audibleEnd = level.seconds(last + 1)
        let reference = pitches.referencePower

        let startRamp = level.seconds(firstFull) - audibleStart
        let start = TrackStart(
            kind: startRamp < coldRamp ? .cold : .gradual,
            silence: audibleStart,
            ramp: startRamp,
            chroma: pitches.chroma(
                in: pitches.frameRange(audibleStart...(audibleStart + 3)), tuning: tuning, reference: reference
            )
        )

        let lastFullEnd = level.seconds(lastFull + 1)
        let endRamp = max(0, audibleEnd - lastFullEnd)
        let kind: TrackEnd.Kind
        if endRamp < coldRamp {
            kind = .cold
        } else if endRamp >= shortestFade,
                  attacks(onsets, in: lastFullEnd...audibleEnd, against: max(audibleStart, lastFullEnd - 30)...lastFullEnd)
                    >= fadeAttacks {
            kind = .fade
        } else {
            kind = .ringOut
        }
        let held: ClosedRange<Double>? = switch kind {
        case .cold: max(audibleStart, audibleEnd - 2)...audibleEnd
        case .ringOut: max(audibleStart, lastFullEnd - 0.5)...min(audibleEnd, lastFullEnd + 3)
        case .fade: nil
        }
        let end = TrackEnd(
            kind: kind,
            silence: max(0, duration - audibleEnd),
            ramp: endRamp,
            chroma: held.flatMap {
                pitches.chroma(in: pitches.frameRange($0), tuning: tuning, reference: reference)
            }
        )
        return (start, end)
    }

    /// Onsets a second in `tail` as strong as the strongest tenth of
    /// `body`'s. The envelope is in decibels, so a hit halfway down a
    /// fade counts like one at full level.
    private static func attacks(
        _ onsets: OnsetEnvelope, in tail: ClosedRange<Double>, against body: ClosedRange<Double>
    ) -> Double {
        func frames(_ seconds: ClosedRange<Double>) -> ArraySlice<Float> {
            let low = max(0, Int(seconds.lowerBound * onsets.frameRate))
            let high = min(onsets.values.count, Int(seconds.upperBound * onsets.frameRate))
            return low < high ? onsets.values[low..<high] : []
        }
        let reference = frames(body).sorted()
        let tail = frames(tail)
        guard !reference.isEmpty, !tail.isEmpty else { return 0 }
        let strong = reference[min(reference.count - 1, reference.count * 9 / 10)]
        let count = tail.reduce(0) { $0 + ($1 > strong ? 1 : 0) }
        return Double(count) / (Double(tail.count) / onsets.frameRate)
    }
}
