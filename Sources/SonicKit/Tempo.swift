import Accelerate
import Foundation

/// How strongly something new starts in each 10 ms of the signal: the rise
/// in level summed over 40 mel bands, in decibels so a quiet passage's
/// onsets count like a loud one's. The tempo is read off its periodicity
/// and the edge detection uses it to tell a fade from a ringing chord.
struct OnsetEnvelope {
    var values: [Float]
    /// Frames per second.
    var frameRate: Double
    /// Mean spectral centroid in Hz, weighted by power: the brightness.
    var centroid: Double

    static let fftSize = 1_024
    static let hop = 160
    static let bands = 40
    /// Frames between the two spectra compared. The 64 ms window takes
    /// ~16 ms to rise to half height over an onset.
    static let lag = 2

    init(_ signal: [Float], sampleRate: Double) {
        frameRate = sampleRate / Double(Self.hop)
        let frameCount = signal.count / Self.hop
        guard frameCount > Self.lag else {
            values = []
            centroid = 0
            return
        }
        let spectrum = Spectrum(size: Self.fftSize)
        let bins = spectrum.binCount
        let filters = Self.melFilters(bins: bins, sampleRate: sampleRate)
        let binHz = Float(sampleRate) / Float(Self.fftSize)
        let frequencies = (0..<bins).map { Float($0) * binHz }

        var power = [Float](repeating: 0, count: bins)
        var mel = [Float](repeating: 0, count: frameCount * Self.bands)
        var weighted = 0.0, total = 0.0
        mel.withUnsafeMutableBufferPointer { melPointer in
            for frame in 0..<frameCount {
                spectrum.power(of: signal, centredAt: frame * Self.hop, into: &power)
                vDSP_mmul(
                    filters, 1, power, 1, melPointer.baseAddress! + frame * Self.bands, 1,
                    vDSP_Length(Self.bands), 1, vDSP_Length(bins)
                )
                weighted += Double(vDSP.dot(power, frequencies))
                total += Double(vDSP.sum(power))
            }
        }
        centroid = total > 0 ? weighted / total : 0

        // Decibels, floored 80 under the loudest band of the track so the
        // noise under a silence doesn't read as onsets.
        var floor: Float = 1e-10
        vDSP.add(floor, mel, result: &mel)
        var count = Int32(mel.count)
        vvlog10f(&mel, mel, &count)
        vDSP.multiply(10, mel, result: &mel)
        floor = vDSP.maximum(mel) - 80
        vDSP.threshold(mel, to: floor, with: .clampToThreshold, result: &mel)

        var flux = [Float](repeating: 0, count: frameCount)
        var difference = [Float](repeating: 0, count: Self.bands)
        mel.withUnsafeBufferPointer { melPointer in
            for frame in Self.lag..<frameCount {
                let now = UnsafeBufferPointer(rebasing: melPointer[(frame * Self.bands)..<((frame + 1) * Self.bands)])
                let before = UnsafeBufferPointer(
                    rebasing: melPointer[((frame - Self.lag) * Self.bands)..<((frame - Self.lag + 1) * Self.bands)]
                )
                vDSP.subtract(now, before, result: &difference)
                vDSP.threshold(difference, to: 0, with: .clampToThreshold, result: &difference)
                flux[frame] = vDSP.sum(difference) / Float(Self.bands)
            }
        }
        values = flux
    }

    /// Triangular filters evenly spaced in mel from 30 Hz to Nyquist, as
    /// `bands` rows of `bins` for `vDSP_mmul`.
    private static func melFilters(bins: Int, sampleRate: Double) -> [Float] {
        func mel(_ hz: Double) -> Double { 2595 * log10(1 + hz / 700) }
        func hz(_ mel: Double) -> Double { 700 * (pow(10, mel / 2595) - 1) }
        let low = mel(30), high = mel(sampleRate / 2)
        let edges = (0..<(bands + 2)).map { hz(low + (high - low) * Double($0) / Double(bands + 1)) }
        let binHz = sampleRate / Double(fftSize)
        var filters = [Float](repeating: 0, count: bands * bins)
        for band in 0..<bands {
            let (left, centre, right) = (edges[band], edges[band + 1], edges[band + 2])
            for bin in 0..<bins {
                let frequency = Double(bin) * binHz
                guard frequency > left, frequency < right else { continue }
                let weight = frequency <= centre
                    ? (frequency - left) / (centre - left)
                    : (right - frequency) / (right - centre)
                filters[band * bins + bin] = Float(weight)
            }
        }
        return filters
    }
}

public struct TempoEstimate: Sendable, Equatable {
    public var bpm: Double
    /// 0…1: the envelope's autocorrelation at the beat period. A drum
    /// machine is ~0.6 and up, rubato piano near 0.
    public var confidence: Double
}

enum Tempo {
    static let range = 50.0...210.0

    /// The beat period that best explains the onset envelope: its
    /// autocorrelation summed at one to four periods, weighted by how
    /// likely the tempo is on its own (log-normal about 115 BPM, the
    /// peak of tapped tempos), then sharpened on the four-beat peak.
    ///
    /// Nil under eight seconds or with no periodicity at all.
    static func estimate(_ envelope: OnsetEnvelope) -> TempoEstimate? {
        let fps = envelope.frameRate
        let longest = 60 / range.lowerBound * fps
        let shortest = 60 / range.upperBound * fps
        let maxLag = Int(longest * 4) + 2
        guard envelope.values.count > maxLag * 2 else { return nil }

        var x = envelope.values
        vDSP.add(-vDSP.mean(x), x, result: &x)
        let energy = vDSP.sumOfSquares(x)
        guard energy > 0 else { return nil }

        // Unbiased autocorrelation, 1 at lag 0.
        var acf = [Float](repeating: 0, count: maxLag + 1)
        x.withUnsafeBufferPointer { pointer in
            for lag in 0...maxLag {
                let n = pointer.count - lag
                var sum: Float = 0
                vDSP_dotpr(pointer.baseAddress!, 1, pointer.baseAddress! + lag, 1, &sum, vDSP_Length(n))
                acf[lag] = sum / Float(n) / (energy / Float(pointer.count))
            }
        }
        func at(_ lag: Double) -> Double {
            let low = Int(lag)
            guard low + 1 < acf.count else { return 0 }
            let fraction = lag - Double(low)
            return Double(acf[low]) * (1 - fraction) + Double(acf[low + 1]) * fraction
        }

        var best = (period: 0.0, score: -Double.infinity)
        var period = shortest
        while period <= longest {
            let comb = (at(period) + at(period * 2) + at(period * 3) + at(period * 4)) / 4
            let bpm = 60 * fps / period
            let octaves = log2(bpm / 115)
            let prior = exp(-0.5 * octaves * octaves / (0.9 * 0.9))
            let score = comb * prior
            if score > best.score { best = (period, score) }
            period += 0.25
        }
        guard best.score > 0 else { return nil }

        // The grid is a quarter frame, ~0.5% at 120 BPM. The peak near
        // four periods pins it four times finer.
        var refined = best.period
        for multiple in [4.0, 2.0, 1.0] {
            let centre = best.period * multiple
            let reach = max(2, Int(centre * 0.03))
            let low = max(1, Int(centre.rounded()) - reach)
            let high = min(acf.count - 2, Int(centre.rounded()) + reach)
            guard low < high, let peak = (low...high).max(by: { acf[$0] < acf[$1] }) else { continue }
            guard peak > low, peak < high, acf[peak] > 0 else { continue }
            let (a, b, c) = (Double(acf[peak - 1]), Double(acf[peak]), Double(acf[peak + 1]))
            let denominator = a - 2 * b + c
            let offset = denominator < 0 ? 0.5 * (a - c) / denominator : 0
            refined = (Double(peak) + offset) / multiple
            break
        }

        return TempoEstimate(
            bpm: 60 * fps / refined,
            confidence: min(1, max(0, at(refined)))
        )
    }
}
