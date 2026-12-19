import Accelerate
import Foundation
@testable import SonicKit

/// Signals with a known tempo, key and ending, at the analysis rate.
enum Synth {
    static let rate = AudioDecoder.analysisRate

    static func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * rate))
    }

    /// MIDI note to Hz, with a tuning offset in cents.
    static func frequency(_ note: Int, cents: Double = 0) -> Double {
        440 * pow(2, (Double(note - 69) + cents / 100) / 12)
    }

    /// One note with four harmonics, a 10 ms attack and a decay in dB per
    /// second (0 holds it). Vectorised: a debug build runs these tests.
    static func note(_ midi: Int, seconds: Double, amplitude: Float = 0.2, decay: Double = 0, cents: Double = 0) -> [Float] {
        let count = Int(seconds * rate)
        guard count > 0 else { return [] }
        let base = frequency(midi, cents: cents)
        let time = vDSP.ramp(withInitialValue: Float(0), increment: Float(1 / rate), count: count)
        var out = [Float](repeating: 0, count: count)
        for harmonic in 1...4 {
            let phase = vDSP.multiply(Float(2 * .pi * base * Double(harmonic)), time)
            vDSP.add(out, vDSP.multiply(1 / Float(harmonic), vForce.sin(phase)), result: &out)
        }
        var envelope = vForce.exp(vDSP.multiply(Float(-decay * log(10) / 20), time))
        for index in 0..<min(count, Int(0.01 * rate)) {
            envelope[index] *= Float(index) / Float(0.01 * rate)
        }
        return vDSP.multiply(amplitude, vDSP.multiply(out, envelope))
    }

    static func chord(_ notes: [Int], seconds: Double, amplitude: Float = 0.2, decay: Double = 0, cents: Double = 0) -> [Float] {
        var mix = [Float](repeating: 0, count: Int(seconds * rate))
        for midi in notes {
            let one = note(midi, seconds: seconds, amplitude: amplitude / Float(notes.count), decay: decay, cents: cents)
            for index in mix.indices { mix[index] += one[index] }
        }
        return mix
    }

    /// Chords one after another, each `beat` seconds, re-struck.
    static func progression(_ chords: [[Int]], beat: Double, repeats: Int = 1, cents: Double = 0) -> [Float] {
        var out: [Float] = []
        for _ in 0..<repeats {
            for notes in chords {
                out += chord(notes, seconds: beat, decay: 6, cents: cents)
            }
        }
        return out
    }

    /// A 20 ms burst of noise on every beat.
    static func clicks(bpm: Double, seconds: Double, amplitude: Float = 0.5) -> [Float] {
        var out = silence(seconds)
        var generator = SystemRandomNumberGenerator()
        let period = 60 / bpm * rate
        var beat = 0.0
        while Int(beat) + 320 < out.count {
            for offset in 0..<320 {
                let fall = Float(320 - offset) / 320
                out[Int(beat) + offset] += amplitude * fall * Float.random(in: -1...1, using: &generator)
            }
            beat += period
        }
        return out
    }

    static func mix(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = a.count >= b.count ? a : b
        let other = a.count >= b.count ? b : a
        for index in other.indices { out[index] += other[index] }
        return out
    }

    /// Scales the last `seconds` from full level down by `depth` dB, even
    /// in dB like a mixing-desk fade.
    static func fadingOut(_ signal: [Float], over seconds: Double, depth: Double = 70) -> [Float] {
        var out = signal
        let count = min(out.count, Int(seconds * rate))
        let start = out.count - count
        for index in 0..<count {
            out[start + index] *= Float(pow(10, -depth * Double(index) / Double(count) / 20))
        }
        return out
    }

    // C major: I–IV–V–I. A minor: i–iv–v–i (natural minor).
    static let cMajor: [[Int]] = [[48, 60, 64, 67], [41, 60, 65, 69], [43, 59, 62, 67], [48, 60, 64, 67]]
    static let aMinor: [[Int]] = [[45, 57, 60, 64], [50, 57, 62, 65], [52, 59, 62, 64], [45, 57, 60, 64]]
}
