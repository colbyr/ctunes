import Accelerate
import Foundation

public struct MusicalKey: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable {
        case major, minor
    }

    /// Pitch class of the tonic: 0 is C, 9 is A.
    public var tonic: Int
    public var mode: Mode

    public init(tonic: Int, mode: Mode) {
        self.tonic = ((tonic % 12) + 12) % 12
        self.mode = mode
    }

    /// "A minor", "E♭ major": each key under its usual spelling.
    public var name: String {
        let names = mode == .major
            ? ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
            : ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"]
        return "\(names[tonic]) \(mode.rawValue)"
    }

    /// The seven pitch classes of the key's scale (natural minor).
    public var scale: Set<Int> {
        let steps = mode == .major ? [0, 2, 4, 5, 7, 9, 11] : [0, 2, 3, 5, 7, 8, 10]
        return Set(steps.map { (tonic + $0) % 12 })
    }
}

public struct KeyEstimate: Sendable, Equatable {
    public var key: MusicalKey
    /// The correlation with the key's profile, -1…1. Under ~0.5 the track
    /// has no clear key (drums and noise, or it moves through several).
    public var strength: Double
}

/// Spectral peaks per frame, kept as pitches so a tuning offset can be
/// measured before they are folded into the twelve pitch classes.
struct PitchFrames {
    struct Frame {
        /// Fractional MIDI note numbers at A = 440 Hz, with each peak's power.
        var peaks: [(pitch: Float, power: Float)]
        /// The frame's power over the range the peaks are taken from.
        var power: Float
    }

    static let fftSize = 8_192
    static let hop = 2_048
    /// Fundamentals and the first few harmonics of everything from a bass
    /// guitar's low E up. The top is essentia's default for key work.
    static let band: ClosedRange<Double> = 60...3_500
    static let maxPeaks = 60

    var frames: [Frame]
    var sampleRate: Double

    /// Seconds at the centre of frame `index`.
    func time(of index: Int) -> Double { Double(index * Self.hop) / sampleRate }

    func frameRange(_ seconds: ClosedRange<Double>) -> Range<Int> {
        let low = max(0, Int((seconds.lowerBound * sampleRate / Double(Self.hop)).rounded(.up)))
        let high = min(frames.count, Int((seconds.upperBound * sampleRate / Double(Self.hop)).rounded(.down)) + 1)
        return low < high ? low..<high : low..<low
    }

    init(_ signal: [Float], sampleRate: Double) {
        self.sampleRate = sampleRate
        let spectrum = Spectrum(size: Self.fftSize)
        let binHz = sampleRate / Double(Self.fftSize)
        let lowBin = max(1, Int(Self.band.lowerBound / binHz))
        let highBin = min(spectrum.binCount - 2, Int(Self.band.upperBound / binHz))
        var power = [Float](repeating: 0, count: spectrum.binCount)
        var frames: [Frame] = []
        let count = signal.count / Self.hop
        frames.reserveCapacity(count)
        var candidates: [(bin: Int, power: Float)] = []

        for index in 0..<count {
            spectrum.power(of: signal, centredAt: index * Self.hop, into: &power)
            var total: Float = 0
            var loudest: Float = 0
            for bin in lowBin...highBin {
                total += power[bin]
                loudest = max(loudest, power[bin])
            }
            candidates.removeAll(keepingCapacity: true)
            // Peaks within 50 dB of the frame's loudest; -100 dBFS is the
            // floor for a frame that is all noise.
            let threshold = max(loudest * 1e-5, 1e-10)
            for bin in lowBin...highBin
            where power[bin] > threshold && power[bin] > power[bin - 1] && power[bin] >= power[bin + 1] {
                candidates.append((bin, power[bin]))
            }
            if candidates.count > Self.maxPeaks {
                candidates.sort { $0.power > $1.power }
                candidates.removeLast(candidates.count - Self.maxPeaks)
            }
            let peaks = candidates.map { candidate -> (pitch: Float, power: Float) in
                // A parabola through the peak and its neighbours in dB
                // places the partial between bins.
                let a = 10 * log10(max(power[candidate.bin - 1], 1e-20))
                let b = 10 * log10(candidate.power)
                let c = 10 * log10(max(power[candidate.bin + 1], 1e-20))
                let denominator = a - 2 * b + c
                let offset = denominator < 0 ? 0.5 * (a - c) / denominator : 0
                let frequency = (Double(candidate.bin) + Double(offset)) * binHz
                return (Float(69 + 12 * log2(frequency / 440)), candidate.power)
            }
            frames.append(Frame(peaks: peaks, power: total))
        }
        self.frames = frames
    }

    /// How far the recording sits from A = 440, in cents (-50…50): the
    /// circular mean of every peak's distance from the nearest semitone,
    /// weighted by its amplitude. An old tape transfer or a guitar tuned
    /// by ear is often 20 or 30 off, enough to smear every note across
    /// two pitch classes.
    func tuning() -> Double {
        var sine = 0.0, cosine = 0.0
        for frame in frames {
            for peak in frame.peaks {
                let angle = 2 * Double.pi * Double(peak.pitch - peak.pitch.rounded(.down))
                let weight = Double(peak.power).squareRoot()
                sine += weight * sin(angle)
                cosine += weight * cos(angle)
            }
        }
        guard sine != 0 || cosine != 0 else { return 0 }
        return atan2(sine, cosine) / (2 * .pi) * 100
    }

    /// The twelve pitch classes over `range`, C first, summing to 1; nil
    /// when nothing in it is loud enough to count.
    ///
    /// Each frame is folded on its own, scaled so its strongest class is
    /// 1, and the frames are averaged: a chorus twice as loud doesn't
    /// outvote the verse. Frames 40 dB under `reference` are left out.
    func chroma(in range: Range<Int>? = nil, tuning: Double, reference: Float? = nil) -> [Float]? {
        let range = range ?? frames.indices
        let floor = (reference ?? referencePower) * 1e-4
        var sum = [Float](repeating: 0, count: 12)
        var counted = 0
        var one = [Float](repeating: 0, count: 12)
        for frame in frames[range] where frame.power > floor && !frame.peaks.isEmpty {
            for index in 0..<12 { one[index] = 0 }
            for peak in frame.peaks {
                let pitch = peak.pitch - Float(tuning / 100)
                let nearest = pitch.rounded()
                let distance = abs(pitch - nearest)
                // cos² over half a semitone either side: a partial a
                // quarter tone out counts for nothing.
                let weight = cos(Float.pi * distance)
                let pitchClass = ((Int(nearest) % 12) + 12) % 12
                one[pitchClass] += weight * weight * peak.power.squareRoot()
            }
            let strongest = vDSP.maximum(one)
            guard strongest > 0 else { continue }
            vDSP.add(sum, vDSP.multiply(1 / strongest, one), result: &sum)
            counted += 1
        }
        let total = vDSP.sum(sum)
        guard counted > 0, total > 0 else { return nil }
        return vDSP.multiply(1 / total, sum)
    }

    /// The level the chroma's floor hangs from: the 80th percentile of the
    /// frames' power, i.e. the track's loud passages.
    var referencePower: Float {
        let sorted = frames.map(\.power).sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, sorted.count * 8 / 10)]
    }
}

public enum KeyProfile: String, Sendable, CaseIterable {
    /// Krumhansl and Kessler's probe-tone ratings (1982).
    case krumhansl
    /// Temperley's revision for the MIREX 2005 key task.
    case temperley
    /// Sha'ath's, tuned on pop and dance for KeyFinder (2011).
    case shaath

    var major: [Double] {
        switch self {
        case .krumhansl: [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        case .temperley: [5.0, 2.0, 3.5, 2.0, 4.5, 4.0, 2.0, 4.5, 2.0, 3.5, 1.5, 4.0]
        case .shaath: [6.6, 2.0, 3.5, 2.3, 4.6, 4.0, 2.5, 5.2, 2.4, 3.8, 2.3, 3.4]
        }
    }

    var minor: [Double] {
        switch self {
        case .krumhansl: [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        case .temperley: [5.0, 2.0, 3.5, 4.5, 2.0, 4.0, 2.0, 4.5, 3.5, 2.0, 1.5, 4.0]
        case .shaath: [6.5, 2.8, 3.5, 5.4, 2.7, 3.5, 2.5, 5.1, 4.0, 2.7, 4.3, 3.2]
        }
    }
}

public enum KeyFinder {
    /// The key whose profile, turned to its tonic, correlates best with
    /// the chroma (Krumhansl–Schmuckler).
    public static func estimate(chroma: [Float], profile: KeyProfile = .krumhansl) -> KeyEstimate? {
        guard chroma.count == 12, chroma.contains(where: { $0 > 0 }) else { return nil }
        let values = chroma.map(Double.init)
        var best: KeyEstimate?
        for mode in [MusicalKey.Mode.major, .minor] {
            let weights = mode == .major ? profile.major : profile.minor
            for tonic in 0..<12 {
                let turned = (0..<12).map { weights[(($0 - tonic) % 12 + 12) % 12] }
                let strength = correlation(values, turned)
                if strength > (best?.strength ?? -.infinity) {
                    best = KeyEstimate(key: MusicalKey(tonic: tonic, mode: mode), strength: strength)
                }
            }
        }
        return best
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let meanA = a.reduce(0, +) / Double(a.count)
        let meanB = b.reduce(0, +) / Double(b.count)
        var cross = 0.0, squareA = 0.0, squareB = 0.0
        for index in a.indices {
            let (x, y) = (a[index] - meanA, b[index] - meanB)
            cross += x * y
            squareA += x * x
            squareB += y * y
        }
        let scale = (squareA * squareB).squareRoot()
        return scale > 0 ? cross / scale : 0
    }
}
