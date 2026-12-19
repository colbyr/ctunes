import Accelerate

/// One real FFT size with its Hann window, reused across frames.
///
/// Power is scaled so a sine of amplitude `A` sitting on a bin reads `A²`
/// there, whatever the size: the features compare levels across two FFT
/// sizes and against fixed floors.
final class Spectrum {
    let size: Int
    /// Bins `0..<size/2`; the Nyquist bin is dropped.
    var binCount: Int { size / 2 }

    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private var frame: [Float]
    private var real: [Float]
    private var imag: [Float]

    init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        log2n = vDSP_Length(size.trailingZeroBitCount)
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(
            ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false
        )
        frame = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: size / 2)
        imag = [Float](repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Power per bin of the frame centred on sample `centre`, zero-padded
    /// where it runs off either end of `signal`. `out` holds `binCount`.
    func power(of signal: [Float], centredAt centre: Int, into out: inout [Float]) {
        precondition(out.count == binCount)
        let start = centre - size / 2
        let lo = max(start, 0)
        let hi = min(start + size, signal.count)
        if lo > start || hi < start + size {
            vDSP.fill(&frame, with: 0)
        }
        if hi > lo {
            signal.withUnsafeBufferPointer { source in
                frame.withUnsafeMutableBufferPointer { target in
                    (target.baseAddress! + (lo - start))
                        .update(from: source.baseAddress! + lo, count: hi - lo)
                }
            }
        }
        vDSP.multiply(frame, window, result: &frame)

        let half = vDSP_Length(size / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imag.withUnsafeMutableBufferPointer { imagPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imagPointer.baseAddress!)
                frame.withUnsafeBufferPointer { samples in
                    samples.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, half)
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                // The packed format keeps the Nyquist bin's real part here.
                split.imagp[0] = 0
                vDSP_zvmags(&split, 1, &out, 1, half)
            }
        }
        // zrip returns twice the DFT, and a Hann-windowed sine peaks at
        // A·N/4 in the DFT: (2·A·N/4)² · 4/N² = A².
        vDSP.multiply(4 / Float(size * size), out, result: &out)
    }
}

extension Array where Element == Float {
    /// Decibels of a power value, floored at -120.
    static func decibels(ofPower power: Float) -> Float {
        10 * log10(Swift.max(power, 1e-12))
    }
}
