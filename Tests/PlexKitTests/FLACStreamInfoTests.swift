import Foundation
import Testing
@testable import PlexKit

@Suite struct FLACStreamInfoTests {
    /// The first 26 bytes of "Mean Mr Mustard (2019 mix)" as the server
    /// holds it: 44.1kHz, 2,931,180 samples.
    private let header = Data([
        0x66, 0x4C, 0x61, 0x43, 0x00, 0x00, 0x00, 0x22, 0x12, 0x00, 0x12, 0x00,
        0x00, 0x05, 0x2F, 0x00, 0x3A, 0xED, 0x0A, 0xC4, 0x42, 0xF0, 0x00, 0x2C,
        0xB9, 0xEC,
    ])

    @Test func readsTheRateAndTheSampleCount() {
        let info = FLACStreamInfo(header: header)
        #expect(info?.sampleRate == 44_100)
        #expect(info?.totalSamples == 2_931_180)
    }

    @Test func refusesAnythingElse() {
        #expect(FLACStreamInfo(header: Data("ID3".utf8) + header) == nil)
        #expect(FLACStreamInfo(header: header.prefix(20)) == nil)
        // Written by an encoder that didn't know the length.
        var unknown = header
        unknown.replaceSubrange(21...25, with: [0xF0, 0, 0, 0, 0])
        #expect(FLACStreamInfo(header: unknown) == nil)
    }
}
