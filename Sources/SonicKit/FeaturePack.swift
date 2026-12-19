import Foundation

/// A track's record as it crosses devices: the server's own keys for the
/// track and its album, which every device has, and what was read.
public struct PackedTrack: Sendable, Equatable {
    public var track: UInt32
    public var album: UInt32
    public var features: TrackFeatures

    public init(track: UInt32, album: UInt32, features: TrackFeatures) {
        self.track = track
        self.album = album
        self.features = features
    }
}

/// Analysed tracks packed small enough for iCloud's key-value store,
/// which holds 1 MB for the whole app and already carries the listeners
/// and the mixes. A track is 45 bytes before compression, where its JSON
/// is about a kilobyte: every number at the precision anything reads it
/// to, and of the three chromas only the ending's, the one the handover
/// score goes by. The whole track's and the opening's stay on the device
/// that read them.
///
/// A server's tracks are spread over `buckets` packs by album, so one
/// more album read rewrites one small value, and each pack stops at
/// `bucketLimit` tracks: about 15,000 tracks a server, the lowest album
/// keys first. Past that a device reads the rest for itself.
public enum FeaturePack {
    public static let format: UInt8 = 1
    public static let buckets = 32
    public static let bucketLimit = 500

    public enum Reading: Sendable, Equatable {
        /// This build's records, and the reset they were written after
        /// (seconds since 1970, 0 for never).
        case tracks([PackedTrack], epoch: Double)
        /// Written by a later build: to be left alone.
        case newer
        /// An older analysis, or not a pack at all: to be replaced.
        case stale
    }

    public static func bucket(album: UInt32) -> Int {
        Int(album % UInt32(buckets))
    }

    /// What a pack should hold: iCloud's records, whose copy of a track
    /// stands so two devices that read the same one don't trade writes,
    /// and this device's beside them. Over the limit whole albums are
    /// left out, the highest keys first, which every device agrees on.
    public static func merged(_ cloud: [PackedTrack], adding local: [PackedTrack], limit: Int = bucketLimit) -> [PackedTrack] {
        var byTrack: [UInt32: PackedTrack] = [:]
        for track in local { byTrack[track.track] = track }
        for track in cloud { byTrack[track.track] = track }
        let albums = Dictionary(grouping: byTrack.values, by: \.album)
        var kept: [PackedTrack] = []
        for album in albums.keys.sorted() {
            guard let tracks = albums[album], kept.count + tracks.count <= limit else { continue }
            kept += tracks.sorted { $0.track < $1.track }
        }
        return kept
    }

    // MARK: - Bytes

    private static let headerSize = 11
    private static let recordSize = 45

    private enum Flag {
        static let tempo: UInt8 = 1
        static let key: UInt8 = 2
        static let loudness: UInt8 = 4
        static let endChroma: UInt8 = 8
        static let gradualStart: UInt8 = 16
        static let endShift: UInt8 = 5
    }

    /// The format, the analysis version and the epoch in the clear, then
    /// the records compressed. Nil when there is nothing to pack.
    public static func pack(_ tracks: [PackedTrack], epoch: Double) -> Data? {
        guard !tracks.isEmpty else { return nil }
        var records = Data(capacity: tracks.count * recordSize)
        for track in tracks { append(track, to: &records) }
        guard let compressed = try? (records as NSData).compressed(using: .zlib) as Data else { return nil }
        var data = Data([format])
        data.append(integer: UInt16(clamping: TrackFeatures.currentVersion))
        data.append(integer: epoch.bitPattern)
        data.append(compressed)
        return data
    }

    public static func read(_ data: Data) -> Reading {
        guard data.count > headerSize else { return .stale }
        var header = Reader(bytes: Array(data.prefix(headerSize)))
        let format: UInt8 = header.next()
        let version: UInt16 = header.next()
        let epoch = Double(bitPattern: header.next())
        if format > Self.format || Int(version) > TrackFeatures.currentVersion { return .newer }
        guard format == Self.format, Int(version) == TrackFeatures.currentVersion,
              let records = try? (data.dropFirst(headerSize) as NSData).decompressed(using: .zlib) as Data,
              records.count % recordSize == 0
        else { return .stale }
        var reader = Reader(bytes: Array(records))
        return .tracks((0..<records.count / recordSize).map { _ in track(&reader, version: Int(version)) }, epoch: epoch)
    }

    private static func append(_ packed: PackedTrack, to data: inout Data) {
        let features = packed.features
        var flags: UInt8 = 0
        if features.bpm != nil { flags |= Flag.tempo }
        if features.key != nil { flags |= Flag.key }
        if features.loudness != nil { flags |= Flag.loudness }
        if features.end.chroma?.count == 12 { flags |= Flag.endChroma }
        if features.start.kind == .gradual { flags |= Flag.gradualStart }
        let end: UInt8 = switch features.end.kind {
        case .cold: 0
        case .ringOut: 1
        case .fade: 2
        }
        flags |= end << Flag.endShift

        data.append(integer: packed.track)
        data.append(integer: packed.album)
        data.append(integer: flags)
        data.append(integer: features.key.map { UInt8($0.tonic + ($0.mode == .minor ? 12 : 0)) } ?? 0)
        data.append(integer: scaled(features.duration, by: 10) as UInt16)
        data.append(integer: scaled(features.bpm ?? 0, by: 100) as UInt16)
        data.append(integer: scaled(features.bpmConfidence ?? 0, by: 255) as UInt8)
        data.append(integer: scaled(features.keyStrength ?? 0, by: 127) as Int8)
        data.append(integer: scaled(features.tuning, by: 1) as Int8)
        data.append(integer: scaled(features.loudness ?? 0, by: 100) as Int16)
        data.append(integer: scaled(features.brightness, by: 1) as UInt16)
        data.append(integer: Float(features.activity).bitPattern)
        data.append(integer: scaled(features.start.silence, by: 100) as UInt16)
        data.append(integer: scaled(features.start.ramp, by: 100) as UInt16)
        data.append(integer: scaled(features.end.silence, by: 100) as UInt16)
        data.append(integer: scaled(features.end.ramp, by: 100) as UInt16)
        let chroma = features.end.chroma.flatMap { $0.count == 12 ? $0 : nil } ?? [Float](repeating: 0, count: 12)
        for value in chroma { data.append(integer: scaled(Double(value), by: 255) as UInt8) }
    }

    private static func track(_ reader: inout Reader, version: Int) -> PackedTrack {
        let track: UInt32 = reader.next()
        let album: UInt32 = reader.next()
        let flags: UInt8 = reader.next()
        let key: UInt8 = reader.next()
        let duration: UInt16 = reader.next()
        let bpm: UInt16 = reader.next()
        let bpmConfidence: UInt8 = reader.next()
        let keyStrength: Int8 = reader.next()
        let tuning: Int8 = reader.next()
        let loudness: Int16 = reader.next()
        let brightness: UInt16 = reader.next()
        let activity: UInt32 = reader.next()
        let startSilence: UInt16 = reader.next()
        let startRamp: UInt16 = reader.next()
        let endSilence: UInt16 = reader.next()
        let endRamp: UInt16 = reader.next()
        let chroma = (0..<12).map { _ in Float(reader.next() as UInt8) / 255 }

        let hasTempo = flags & Flag.tempo != 0, hasKey = flags & Flag.key != 0
        let end: TrackEnd.Kind = switch flags >> Flag.endShift & 3 {
        case 1: .ringOut
        case 2: .fade
        default: .cold
        }
        return PackedTrack(track: track, album: album, features: TrackFeatures(
            version: version,
            duration: Double(duration) / 10,
            bpm: hasTempo ? Double(bpm) / 100 : nil,
            bpmConfidence: hasTempo ? Double(bpmConfidence) / 255 : nil,
            key: hasKey ? MusicalKey(tonic: Int(key % 12), mode: key < 12 ? .major : .minor) : nil,
            keyStrength: hasKey ? Double(keyStrength) / 127 : nil,
            tuning: Double(tuning),
            loudness: flags & Flag.loudness != 0 ? Double(loudness) / 100 : nil,
            brightness: Double(brightness),
            activity: Double(Float(bitPattern: activity)),
            chroma: nil,
            start: TrackStart(
                kind: flags & Flag.gradualStart != 0 ? .gradual : .cold,
                silence: Double(startSilence) / 100, ramp: Double(startRamp) / 100, chroma: nil
            ),
            end: TrackEnd(
                kind: end, silence: Double(endSilence) / 100, ramp: Double(endRamp) / 100,
                chroma: flags & Flag.endChroma != 0 ? chroma : nil
            )
        ))
    }

    /// `value * scale` to the nearest whole number the type can hold.
    private static func scaled<T: FixedWidthInteger>(_ value: Double, by scale: Double) -> T {
        let scaled = (value * scale).rounded()
        guard scaled.isFinite else { return 0 }
        return T(clamping: Int(min(max(scaled, -1e9), 1e9)))
    }

    /// Little-endian integers off a byte array whose length is checked
    /// before any is read.
    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func next<T: FixedWidthInteger>() -> T {
            defer { offset += MemoryLayout<T>.size }
            return bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(integer: T) {
        Swift.withUnsafeBytes(of: integer.littleEndian) { append(contentsOf: $0) }
    }
}
