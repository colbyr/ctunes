import Foundation
import SQLite3

/// Every analysed track's features in one SQLite file, keyed by whatever
/// the caller files a track under (the app uses the Plex GUID). A record
/// is a few hundred bytes of JSON, so ten thousand tracks load whole in
/// one read and every lookup after that is the caller's dictionary.
///
/// A record can have other names (`names`): the app also knows a track
/// by its server and rating key, which is all a list saved by an older
/// build carries. A name can say what it belongs to (the app: the
/// track's album), so the records can be counted against a library.
///
/// Records from another `TrackFeatures.currentVersion` are left where
/// they are and not returned: the track is analysed again and overwrites.
public actor FeatureStore {
    public enum Failure: Error {
        case cannotOpen(String)
    }

    /// Where another name for a record leads, and what it belongs to.
    public struct Name: Sendable, Equatable {
        public var key: String
        public var group: String?

        public init(key: String, group: String?) {
            self.key = key
            self.group = group
        }
    }

    /// A record with the name it goes by, for filing many at once.
    public struct Record: Sendable {
        public var key: String
        public var alias: String?
        public var group: String?
        public var features: TrackFeatures

        public init(key: String, alias: String?, group: String?, features: TrackFeatures) {
            self.key = key
            self.alias = alias
            self.group = group
            self.features = features
        }
    }

    private nonisolated(unsafe) let database: OpaquePointer
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL) throws {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle
        else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no handle"
            sqlite3_close(handle)
            throw Failure.cannotOpen(message)
        }
        database = handle
        let schema = """
            CREATE TABLE IF NOT EXISTS features (
                key TEXT PRIMARY KEY,
                version INTEGER NOT NULL,
                analyzed_at REAL NOT NULL,
                payload BLOB NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS aliases (
                alias TEXT PRIMARY KEY,
                key TEXT NOT NULL,
                grouping TEXT
            ) WITHOUT ROWID;
            """
        guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_close(handle)
            throw Failure.cannotOpen(message)
        }
        // A file from the first build has the table without the group;
        // on any other this fails as a duplicate column, which is fine.
        sqlite3_exec(handle, "ALTER TABLE aliases ADD COLUMN grouping TEXT", nil, nil, nil)
    }

    deinit { sqlite3_close(database) }

    /// Every record of the current version.
    public func all() -> [String: TrackFeatures] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            database, "SELECT key, payload FROM features WHERE version = ?", -1, &statement, nil
        ) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(TrackFeatures.currentVersion))
        var records: [String: TrackFeatures] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let key = sqlite3_column_text(statement, 0), let bytes = sqlite3_column_blob(statement, 1) else { continue }
            let payload = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
            if let features = try? decoder.decode(TrackFeatures.self, from: payload) {
                records[String(cString: key)] = features
            }
        }
        return records
    }

    /// Every other name a record goes by.
    public func names() -> [String: Name] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT alias, key, grouping FROM aliases", -1, &statement, nil) == SQLITE_OK
        else { return [:] }
        defer { sqlite3_finalize(statement) }
        var names: [String: Name] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let alias = sqlite3_column_text(statement, 0), let key = sqlite3_column_text(statement, 1) else { continue }
            let group = sqlite3_column_text(statement, 2).map { String(cString: $0) }
            names[String(cString: alias)] = Name(key: String(cString: key), group: group)
        }
        return names
    }

    /// SQLite copies a bound value before the call returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Files `features` under `key`, with `alias` as a name for it. The
    /// alias may be the key itself: that is how a record with no other
    /// name still says what it belongs to.
    public func save(_ features: TrackFeatures, for key: String, alias: String? = nil, group: String? = nil) {
        guard let payload = try? encoder.encode(features) else { return }
        if let alias { name(alias, as: Name(key: key, group: group)) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            database,
            "INSERT OR REPLACE INTO features (key, version, analyzed_at, payload) VALUES (?, ?, ?, ?)",
            -1, &statement, nil
        ) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        let transient = Self.transient
        sqlite3_bind_text(statement, 1, key, -1, transient)
        sqlite3_bind_int(statement, 2, Int32(features.version))
        sqlite3_bind_double(statement, 3, Date().timeIntervalSince1970)
        payload.withUnsafeBytes { bytes in
            _ = sqlite3_bind_blob(statement, 4, bytes.baseAddress, Int32(bytes.count), transient)
        }
        sqlite3_step(statement)
    }

    /// Many at once, as one write: another device's records arrive by
    /// the thousand.
    public func save(_ records: [Record]) {
        sqlite3_exec(database, "BEGIN", nil, nil, nil)
        for record in records {
            save(record.features, for: record.key, alias: record.alias, group: record.group)
        }
        sqlite3_exec(database, "COMMIT", nil, nil, nil)
    }

    /// Names a record already filed, or says again what it belongs to.
    public func name(_ alias: String, as name: Name) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            database, "INSERT OR REPLACE INTO aliases (alias, key, grouping) VALUES (?, ?, ?)", -1, &statement, nil
        ) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, alias, -1, Self.transient)
        sqlite3_bind_text(statement, 2, name.key, -1, Self.transient)
        if let group = name.group {
            sqlite3_bind_text(statement, 3, group, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        sqlite3_step(statement)
    }

    /// Forgets every record and name.
    public func removeAll() {
        sqlite3_exec(database, "DELETE FROM features; DELETE FROM aliases;", nil, nil, nil)
    }

    /// Forgets every record filed before `date`, and the names that led
    /// to one: a reset made on another device.
    public func removeAll(before date: Date) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "DELETE FROM features WHERE analyzed_at < ?", -1, &statement, nil) == SQLITE_OK
        else { return }
        sqlite3_bind_double(statement, 1, date.timeIntervalSince1970)
        sqlite3_step(statement)
        sqlite3_finalize(statement)
        sqlite3_exec(database, "DELETE FROM aliases WHERE key NOT IN (SELECT key FROM features)", nil, nil, nil)
    }
}
