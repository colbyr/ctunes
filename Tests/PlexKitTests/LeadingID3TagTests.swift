import Foundation
import Testing
@testable import PlexKit

@Suite("Leading ID3 tag")
struct LeadingID3TagTests {
    private func file(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
        try Data(bytes).write(to: url)
        return url
    }

    /// A tag of `size` bytes: `ID3`, version 2.4, flags, the size in four
    /// seven-bit bytes, then padding.
    private func tag(size: Int, flags: UInt8 = 0) -> [UInt8] {
        let length = [21, 14, 7, 0].map { UInt8((size >> $0) & 0x7F) }
        return Array("ID3".utf8) + [4, 0, flags] + length + [UInt8](repeating: 0, count: size)
    }

    private let mp4: [UInt8] = [0, 0, 0, 0x1C] + Array("ftypM4A ".utf8) + [UInt8](repeating: 7, count: 40)

    @Test("an MP4 behind a tag loses the tag and nothing else")
    func strips() throws {
        let url = try file(tag(size: 300) + mp4)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(LeadingID3Tag.strip(fileAt: url))
        #expect(try [UInt8](Data(contentsOf: url)) == mp4)
        // Nothing left to take off.
        #expect(!LeadingID3Tag.strip(fileAt: url))
    }

    @Test("a footer after the tag goes with it")
    func footer() throws {
        let url = try file(tag(size: 130, flags: 0x10) + [UInt8](repeating: 0, count: 10) + mp4)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(LeadingID3Tag.strip(fileAt: url))
        #expect(try [UInt8](Data(contentsOf: url)) == mp4)
    }

    @Test("an MP3 keeps its tag, and a file with none is left alone")
    func leavesOthers() throws {
        let frames: [UInt8] = [0xFF, 0xFB, 0x90, 0x64] + [UInt8](repeating: 0, count: 60)
        for bytes in [tag(size: 300) + frames, mp4, frames, Array("ID3".utf8)] {
            let url = try file(bytes)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(!LeadingID3Tag.strip(fileAt: url))
            #expect(try [UInt8](Data(contentsOf: url)) == bytes)
        }
    }
}
