import Foundation

/// An MP4 with an ID3v2 tag written in front of it: what a tagger leaves
/// behind when an M4A is named `.mp3`. The server reads past the tag and
/// plays the file; AVFoundation takes it for neither an MP3 nor an MP4 and
/// won't open it ("This media may be damaged", -11849), whatever MIME type
/// it is told. With the tag gone the same bytes play, under the same name.
public enum LeadingID3Tag {
    /// Removes the tag when the file starts with one and an MP4 `ftyp` box
    /// follows it. Anything else, a real MP3 included, is left alone. True
    /// when the file was rewritten.
    public static func strip(fileAt url: URL) -> Bool {
        guard let length = tagLength(inFileAt: url),
              let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > length
        else { return false }
        let manager = FileManager.default
        guard let scratch = try? manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true
        ) else { return false }
        defer { try? manager.removeItem(at: scratch) }
        let mended = scratch.appending(path: url.lastPathComponent)
        do {
            try data.dropFirst(length).write(to: mended)
            _ = try manager.replaceItemAt(url, withItemAt: mended)
            return true
        } catch {
            return false
        }
    }

    /// How many bytes of ID3v2 tag stand in front of an `ftyp` box; nil
    /// when the file isn't that.
    static func tagLength(inFileAt url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 10), header.count == 10,
              header.starts(with: Array("ID3".utf8))
        else { return nil }
        let bytes = [UInt8](header)
        // The size is four seven-bit bytes, and leaves out the header and
        // the footer that flag 0x10 says follows the tag.
        let size = bytes[6...9]
        guard size.allSatisfy({ $0 < 0x80 }) else { return nil }
        let length = 10 + size.reduce(0) { $0 << 7 | Int($1) } + (bytes[5] & 0x10 != 0 ? 10 : 0)
        guard (try? handle.seek(toOffset: UInt64(length))) != nil,
              let box = try? handle.read(upToCount: 8), box.count == 8,
              box.dropFirst(4).elementsEqual(Array("ftyp".utf8))
        else { return nil }
        return length
    }
}
