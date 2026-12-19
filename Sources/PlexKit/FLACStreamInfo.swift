import Foundation

/// The exact length of a FLAC file, read from its STREAMINFO block.
///
/// AVFoundation reports a FLAC's duration rounded up to a whole packet
/// (up to ~100ms long), and after any seek it stops noticing the end of
/// the audio at all: the clock runs on past it and no end is announced
/// (measured: 7s past and counting on a 66s track; M4A and MP3 end on
/// time). An item told its exact end (`forwardPlaybackEndTime`) ends on
/// that sample whether or not it was seeked, which is also what lets the
/// next track start with no gap. `notes/gapless.md`.
public struct FLACStreamInfo: Equatable, Sendable {
    public let sampleRate: Int32
    public let totalSamples: Int64

    /// Nil for anything that isn't a FLAC starting with its marker (one
    /// behind an ID3 tag included), or one written without a sample count.
    public init?(header: Data) {
        let bytes = [UInt8](header.prefix(26))
        guard bytes.count == 26, bytes[0...3].elementsEqual("fLaC".utf8),
              bytes[4] & 0x7F == 0
        else { return nil }
        // 20 bits of sample rate, 3 of channels, 5 of depth, 36 of samples.
        let packed = bytes[18...25].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let rate = Int32(packed >> 44)
        let samples = Int64(packed & (1 << 36 - 1))
        guard rate > 0, samples > 0 else { return nil }
        sampleRate = rate
        totalSamples = samples
    }

    public init?(fileAt url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 26) else { return nil }
        self.init(header: header)
    }
}
