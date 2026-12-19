import Foundation

/// Integrated loudness in LUFS, ITU-R BS.1770-4: K-weighting, 400 ms
/// blocks every 100 ms, an absolute gate at -70 and a relative one 10 LU
/// under what is left.
///
/// Fed the file's own channels at its own rate, before the downmix: a
/// mono mix of a wide stereo track reads up to 3 dB low. A one-channel
/// file is counted twice, as it plays from both speakers.
struct LoudnessMeter {
    private var filters: [KWeighting]
    private let stepLength: Int
    private var filled = 0
    private var partial = 0.0
    /// Sum over the channels of each 100 ms step's mean square.
    private var steps: [Double] = []
    private var scratch: [Double] = []

    init(sampleRate: Double, channelCount: Int) {
        filters = (0..<channelCount).map { _ in KWeighting(sampleRate: sampleRate) }
        stepLength = max(1, Int((sampleRate / 10).rounded()))
    }

    /// One buffer per channel, all the same length.
    mutating func process(_ channels: [UnsafeBufferPointer<Float>]) {
        guard let count = channels.first?.count, count > 0 else { return }
        if scratch.count < count { scratch = [Double](repeating: 0, count: count) }
        for index in 0..<count { scratch[index] = 0 }
        for (channel, samples) in channels.enumerated() where channel < filters.count {
            filters[channel].addSquares(of: samples, to: &scratch)
        }
        for index in 0..<count {
            partial += scratch[index]
            filled += 1
            if filled == stepLength {
                steps.append(partial / Double(stepLength))
                partial = 0
                filled = 0
            }
        }
    }

    /// Nil for a file shorter than one block or silent throughout.
    var integrated: Double? {
        guard steps.count >= 4 else { return nil }
        let dualMono = filters.count == 1 ? 2.0 : 1.0
        var blocks: [Double] = []
        blocks.reserveCapacity(steps.count - 3)
        var window = steps[0] + steps[1] + steps[2] + steps[3]
        blocks.append(window / 4 * dualMono)
        for index in 4..<steps.count {
            window += steps[index] - steps[index - 4]
            blocks.append(max(window, 0) / 4 * dualMono)
        }
        let absolute = blocks.filter { Self.lufs($0) > -70 }
        guard !absolute.isEmpty else { return nil }
        let relativeGate = Self.lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { Self.lufs($0) > relativeGate }
        guard !gated.isEmpty else { return nil }
        return Self.lufs(gated.reduce(0, +) / Double(gated.count))
    }

    private static func lufs(_ power: Double) -> Double {
        -0.691 + 10 * log10(max(power, 1e-20))
    }
}

/// The BS.1770 pre-filter: a high shelf for the head, then a high pass.
/// The standard prints coefficients for 48 kHz only; these are the same
/// two filters designed for any rate (the form libebur128 uses), which
/// give the printed numbers back at 48 kHz.
struct KWeighting {
    struct Biquad {
        var b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0

        @inline(__always)
        mutating func step(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    var shelf: Biquad
    var highPass: Biquad

    init(sampleRate: Double) {
        do {
            let f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
            let k = tan(.pi * f0 / sampleRate)
            let vh = pow(10, gain / 20)
            let vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            shelf = Biquad(
                b0: (vh + vb * k / q + k * k) / a0,
                b1: 2 * (k * k - vh) / a0,
                b2: (vh - vb * k / q + k * k) / a0,
                a1: 2 * (k * k - 1) / a0,
                a2: (1 - k / q + k * k) / a0
            )
        }
        do {
            let f0 = 38.13547087602444, q = 0.5003270373238773
            let k = tan(.pi * f0 / sampleRate)
            let a0 = 1 + k / q + k * k
            highPass = Biquad(
                b0: 1, b1: -2, b2: 1,
                a1: 2 * (k * k - 1) / a0,
                a2: (1 - k / q + k * k) / a0
            )
        }
    }

    mutating func addSquares(of samples: UnsafeBufferPointer<Float>, to sums: inout [Double]) {
        var shelf = shelf, highPass = highPass
        for index in 0..<samples.count {
            let weighted = highPass.step(shelf.step(Double(samples[index])))
            sums[index] += weighted * weighted
        }
        self.shelf = shelf
        self.highPass = highPass
    }
}
