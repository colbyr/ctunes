import Foundation
import Observation
import os
import PlexKit
import SonicKit

/// What on-device analysis knows about the tracks (`notes/sonic-analysis.md`):
/// tempo, key, loudness and how each one starts and ends, worked out from
/// the files the track cache already holds and kept in
/// `Application Support/ctunes/Sonic.sqlite` under the track's Plex GUID.
///
/// Nothing is fetched for it. The queue's window (the playing track and
/// the next three, which the cache keeps on disk) is analysed as the files
/// land, a second or two each at utility priority; the downloads after
/// it, on battery too, held only by Low Power Mode or a warm phone. A
/// track with no file is simply not known yet, and every reader takes
/// nil for that.
///
/// What one device reads the others have: the records go through
/// iCloud's key-value store, beside the listeners and the mixes, packed
/// small (`FeaturePack`), so a track is read once however many devices
/// play it and a device knows tracks it has never held a file of.
@MainActor @Observable
final class SonicLibrary {
    /// By `PlexTrack.analysisKey(server:)`.
    private(set) var features: [String: TrackFeatures] = [:]
    /// Tracks with a file, waiting on the analyser.
    private(set) var pending = 0
    private(set) var activity = Activity.idle
    /// A track's server and rating key to what it was filed under, and
    /// the album it is on. The first because a list saved by a build
    /// that read no GUID carries none, and names the track only that
    /// way; the second so the records can be counted against a library.
    private(set) var names: [String: FeatureStore.Name] = [:]
    /// Whether shuffles and Mix Albums are steered round rough handovers
    /// (`SonicShuffle.swift`). On; the switch in Settings' Tester section
    /// turns it off, to hear the plain shuffle beside it.
    var smoothsShuffles = UserDefaults.standard.object(forKey: smoothKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(smoothsShuffles, forKey: Self.smoothKey) }
    }
    private static let smoothKey = "sonic.smoothShuffles"
    /// The Tester section's Debug Sound Analysis: Up Next wears the
    /// playlist editor's ear on a rough handover, for hearing what a
    /// shuffle left in, and a track's menu says its tempo and key. The key
    /// is from when it was the ear alone, so a tester's choice stands.
    var debugsAnalysis = UserDefaults.standard.bool(forKey: queueClashesKey) {
        didSet { UserDefaults.standard.set(debugsAnalysis, forKey: Self.queueClashesKey) }
    }
    private static let queueClashesKey = "sonic.queueClashes"
    /// The full app is locked (`AppModel.locked`), and sound analysis is
    /// part of it. Locked, nothing is read and nothing goes to or from
    /// iCloud, and no track reads as analysed, so no shuffle is steered
    /// and no menu or badge shows a reading. What was read is kept, here
    /// and in iCloud, and counts again unlocked.
    var locked = false {
        didSet {
            guard locked != oldValue, !locked else { return }
            work()
            sync()
        }
    }
    /// Whether a shuffle is steered at all.
    var steers: Bool { smoothsShuffles && !locked }

    enum Activity: Equatable {
        case idle
        case working
        /// Downloads are waiting on the phone.
        case parked(Hold)
    }

    /// What keeps the downloads waiting.
    enum Hold {
        case lowPower
        case heat
    }

    private struct Job {
        let key: String
        /// The track's server and rating key, which every copy of it has.
        let local: String
        let group: String?
        let file: URL
    }

    @ObservationIgnored private let offline: OfflineStore
    @ObservationIgnored private let cache: TrackCache
    @ObservationIgnored private var store: FeatureStore?
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var window: [Job] = []
    @ObservationIgnored private var backlog: [Job] = []
    /// The one being read now.
    private var current: Job?
    /// Queued, done or failed in this launch, by `Job.local`: never
    /// queued twice.
    @ObservationIgnored private var taken: Set<String> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// When the pins were last read for the backlog, and the server
    /// they were read for.
    @ObservationIgnored private var scanned = Date.distantPast
    @ObservationIgnored private var server: String?
    /// When everything was last reset, on any device: seconds since
    /// 1970, 0 for never. Nothing read before it counts.
    @ObservationIgnored private var epoch = 0.0
    @ObservationIgnored private var exchange: Task<Void, Never>?
    @ObservationIgnored private var exchangeAgain = false
    @ObservationIgnored private var exchanged = Date.distantPast
    @ObservationIgnored private let log = Logger(subsystem: "com.colbyr.ctunes", category: "Sonic")

    init(store offline: OfflineStore, cache: TrackCache) {
        self.offline = offline
        self.cache = cache
        // Out of Low Power Mode, or cool again: the downloads go on.
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.work() }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default, queue: .main
        ) { [weak self] note in
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            Task { @MainActor in
                if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                    self?.log.error("iCloud's key-value store is over its quota")
                }
                self?.sync()
            }
        }
    }

    /// Reads what earlier launches worked out. Until it returns nothing is
    /// queued, so a track is never analysed twice for want of the read.
    func open() async {
        guard !opened else { return }
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "ctunes/Sonic.sqlite")
        let store = try? FeatureStore(url: url)
        self.store = store
        // A reset made elsewhere while this device was away.
        epoch = NSUbiquitousKeyValueStore.default.double(forKey: Self.resetKey)
        if epoch > 0 { await store?.removeAll(before: Date(timeIntervalSince1970: epoch)) }
        names = await store?.names() ?? [:]
        features = await store?.all() ?? [:]
        opened = true
        log.info("opened with \(self.features.count) tracks")
        sync()
    }

    func features(for track: PlexTrack, server: String?) -> TrackFeatures? {
        guard !locked else { return nil }
        return server.flatMap { filed(track, server: $0) }.flatMap { features[$0] }
    }

    /// The key the track's features are under, if it has any: its GUID,
    /// its server and rating key, or whatever that pair was named as.
    private func filed(_ track: PlexTrack, server: String) -> String? {
        let key = track.analysisKey(server: server), local = track.localAnalysisKey(server: server)
        if features[key] != nil { return key }
        if features[local] != nil { return local }
        return names[local].flatMap { features[$0.key] == nil ? nil : $0.key }
    }

    /// What a track is counted under: its album on its server.
    private nonisolated static func group(_ track: PlexTrack, server: String) -> String? {
        track.parentRatingKey.map { "\(server)/\($0)" }
    }

    /// What is rough about `previous` handing over to `track`, by the
    /// shuffles' own measure: nil when it is fine, or until both are
    /// analysed.
    func clash(from previous: PlexTrack, to track: PlexTrack, server: String?) -> SeamClash? {
        guard let from = features(for: previous, server: server), let to = features(for: track, server: server)
        else { return nil }
        let reasons = Seam.reasons(from: from, to: to)
        guard !reasons.isEmpty else { return nil }
        return SeamClash(reasons: reasons, previous: previous.title, previousKey: from.key?.name, key: to.key?.name)
    }

    /// Queues every download not analysed yet, once the backlog has run
    /// dry. The pins are read at most every 30s: a download reports each
    /// file twice.
    func backfill(server: String) {
        self.server = server
        guard opened, !locked else { return }
        guard backlog.isEmpty else { return work() }
        guard Date().timeIntervalSince(scanned) > 30 else { return }
        scanned = Date()
        Task {
            consider(await offline.pinnedTracks(server: server), server: server, playing: false)
        }
    }

    /// Queues the tracks that have a file and no features yet. `playing`
    /// is done first and whatever the phone's state: the queue's window,
    /// or a list someone is looking at the flow of. The rest follows,
    /// unless something holds it (`hold`).
    func consider(_ tracks: [PlexTrack], server: String, playing: Bool) {
        guard opened, !locked else { return }
        note(tracks, server: server)
        // A playing track already taken may be sitting in the backlog.
        let fresh = tracks.filter { track in
            filed(track, server: server) == nil
                && (playing || !taken.contains(track.localAnalysisKey(server: server)))
        }
        guard !fresh.isEmpty else { return }
        let cache = cache
        Task {
            // The lookups stat the disk, a few per track.
            let jobs = await Task.detached(priority: .utility) {
                fresh.compactMap { track -> Job? in
                    guard let part = track.part, let file = cache.localURL(server: server, part: part) else { return nil }
                    return Job(
                        key: track.analysisKey(server: server), local: track.localAnalysisKey(server: server),
                        group: Self.group(track, server: server), file: file
                    )
                }
            }.value
            for job in jobs {
                if taken.insert(job.local).inserted {
                    if playing { window.append(job) } else { backlog.append(job) }
                } else if playing, let waiting = backlog.firstIndex(where: { $0.local == job.local }) {
                    // Behind the other downloads, and now it plays: it jumps the wait.
                    window.append(backlog.remove(at: waiting))
                }
            }
            pending = window.count + backlog.count
            work()
        }
    }

    /// Records the album of any track read before its album was known:
    /// by the first build, or through a list that carried none.
    private func note(_ tracks: [PlexTrack], server: String) {
        var noted: [(String, FeatureStore.Name)] = []
        for track in tracks {
            let local = track.localAnalysisKey(server: server)
            guard names[local]?.group == nil, let group = Self.group(track, server: server),
                  let key = filed(track, server: server)
            else { continue }
            let name = FeatureStore.Name(key: key, group: group)
            names[local] = name
            noted.append((local, name))
        }
        guard !noted.isEmpty, let store else { return }
        Task { for (local, name) in noted { await store.name(local, as: name) } }
    }

    /// Forgets everything read, here and through iCloud on every other
    /// device, which drops what it read before now when it hears. Tracks
    /// are read again as they play, and the downloads from the top.
    func reset() async {
        forgetQueues()
        names = [:]
        features = [:]
        let cloud = NSUbiquitousKeyValueStore.default
        epoch = Date().timeIntervalSince1970
        cloud.set(epoch, forKey: Self.resetKey)
        for key in cloud.dictionaryRepresentation.keys where Self.server(ofPack: key) != nil {
            cloud.removeObject(forKey: key)
        }
        await store?.removeAll()
        log.info("reset")
        sync()
        if let server { backfill(server: server) }
    }

    #if DEBUG
    /// `CTUNES_DEV_SONIC`: the reset, or only its date in iCloud, which
    /// is all of another device's reset that reaches this one.
    func developmentReset(elsewhere: Bool) async {
        guard elsewhere else { return await reset() }
        NSUbiquitousKeyValueStore.default.set(Date().timeIntervalSince1970, forKey: Self.resetKey)
        sync()
    }
    #endif

    private func forgetQueues() {
        window = []
        backlog = []
        taken = []
        pending = 0
        scanned = .distantPast
    }

    /// What holds the backlog, if anything: Low Power Mode, which is the
    /// phone's owner asking for less, or a phone already warm. Battery
    /// alone doesn't: a track is about a second of one core.
    private var hold: Hold? {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return .lowPower }
        let thermal = ProcessInfo.processInfo.thermalState
        return thermal == .nominal || thermal == .fair ? nil : .heat
    }

    private func next() -> Job? {
        // Locked, what is queued waits where it is.
        guard !locked else { return nil }
        if !window.isEmpty { return window.removeFirst() }
        if !backlog.isEmpty, hold == nil { return backlog.removeFirst() }
        return nil
    }

    /// One track at a time, off the main actor.
    private func work() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let job = self.next() {
                // Another device read it while it waited.
                if self.names[job.local].flatMap({ self.features[$0.key] }) != nil {
                    self.pending = self.window.count + self.backlog.count
                    continue
                }
                self.activity = .working
                self.current = job
                let file = job.file
                let began = Date()
                let result = await Task.detached(priority: .utility) {
                    Result { try SonicAnalyzer.analyze(file) }
                }.value
                switch result {
                case .success(let features):
                    self.names[job.local] = FeatureStore.Name(key: job.key, group: job.group)
                    self.features[job.key] = features
                    await self.store?.save(features, for: job.key, alias: job.local, group: job.group)
                    let took = Date().timeIntervalSince(began)
                    let summary = "\(features.summary ?? "no tempo or key"), ends \(features.end.kind.rawValue)"
                    self.log.info("analysed \(file.lastPathComponent, privacy: .public) in \(took, format: .fixed(precision: 1))s: \(summary, privacy: .public)")
                case .failure(let error):
                    // Left in `taken`: a file that won't decode, or an
                    // hour-long one, isn't tried again this launch.
                    self.log.info("skipped \(file.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                }
                self.pending = self.window.count + self.backlog.count
                // A long run of downloads goes up as it goes.
                if Date().timeIntervalSince(self.exchanged) > 120 { self.sync() }
            }
            self?.settle()
        }
    }

    private func settle() {
        worker = nil
        current = nil
        guard !locked, !backlog.isEmpty else {
            activity = .idle
            return sync()
        }
        // Let go between the last look and this one.
        guard let hold else { return work() }
        activity = .parked(hold)
        sync()
    }

    // MARK: - iCloud

    /// The packs are `sonic.<server>.<bucket>` (`FeaturePack`), and
    /// `sonic.reset` is when everything was last reset.
    private nonisolated static let cloudPrefix = "sonic."
    private nonisolated static let resetKey = "sonic.reset"
    /// What the packs may take of the store's 1 MB between them, so
    /// they can never crowd out the listeners and the mixes.
    private nonisolated static let cloudBudget = 700_000

    private nonisolated static func packKey(server: String, bucket: Int) -> String {
        "\(cloudPrefix)\(server).\(bucket)"
    }

    private nonisolated static func server(ofPack key: String) -> String? {
        guard key.hasPrefix(cloudPrefix), let dot = key.lastIndex(of: "."), dot >= key.index(key.startIndex, offsetBy: cloudPrefix.count),
              Int(key[key.index(after: dot)...]) != nil
        else { return nil }
        return String(key[key.index(key.startIndex, offsetBy: cloudPrefix.count)..<dot])
    }

    /// "server/123" as the server and the rating key.
    private nonisolated static func split(_ name: String) -> (server: String, key: UInt32)? {
        guard let slash = name.lastIndex(of: "/"), let key = UInt32(name[name.index(after: slash)...]) else { return nil }
        return (String(name[..<slash]), key)
    }

    private struct Exchange: Sendable {
        /// Another device's records this one lacks, by `server/track`
        /// with the album as `server/album`.
        var imports: [FeatureStore.Record] = []
        var writes: [String: Data] = [:]
        var removals: [String] = []
    }

    /// Brings this device and iCloud level: what another device read
    /// comes in, and what this one read that iCloud lacks goes up. One at
    /// a time, and once more after if asked meanwhile. Signed out of
    /// iCloud the store is only this device's, and nothing is lost.
    func sync() {
        guard opened, !locked else { return }
        guard exchange == nil else { return exchangeAgain = true }
        exchange = Task { [weak self] in
            repeat {
                self?.exchangeAgain = false
                await self?.exchangeOnce()
            } while self?.exchangeAgain == true
            self?.exchange = nil
        }
    }

    private func exchangeOnce() async {
        let cloud = NSUbiquitousKeyValueStore.default
        exchanged = Date()
        let reset = cloud.double(forKey: Self.resetKey)
        if reset > epoch {
            // Another device reset: what was read before it goes.
            epoch = reset
            await store?.removeAll(before: Date(timeIntervalSince1970: reset))
            names = await store?.names() ?? [:]
            features = await store?.all() ?? [:]
            forgetQueues()
            log.info("reset from another device, \(self.features.count) tracks kept")
            if let server { backfill(server: server) }
        }
        let epoch = epoch, names = names, features = features
        let packs = cloud.dictionaryRepresentation.compactMapValues { $0 as? Data }
            .filter { Self.server(ofPack: $0.key) != nil }
        let plan = await Task.detached(priority: .utility) {
            Self.plan(names: names, features: features, packs: packs, epoch: epoch)
        }.value
        // Reset while that ran: it was worked out from what is gone.
        guard epoch == self.epoch else { return }

        var known = self.features, named = self.names
        let fresh = plan.imports.filter { record in
            guard let alias = record.alias else { return false }
            return named[alias].flatMap { known[$0.key] } == nil
        }
        for record in fresh {
            guard let alias = record.alias else { continue }
            known[record.key] = record.features
            named[alias] = FeatureStore.Name(key: record.key, group: record.group)
        }
        if !fresh.isEmpty {
            self.features = known
            self.names = named
            await store?.save(fresh)
        }
        for (key, pack) in plan.writes { cloud.set(pack, forKey: key) }
        for key in plan.removals { cloud.removeObject(forKey: key) }
        if !fresh.isEmpty || !plan.writes.isEmpty || !plan.removals.isEmpty {
            log.info("iCloud: \(fresh.count) tracks in, \(plan.writes.count) packs out, \(plan.removals.count) removed")
        }
    }

    /// What to take from the packs and what to write back, worked out
    /// off the main actor from a copy of everything.
    private nonisolated static func plan(
        names: [String: FeatureStore.Name], features: [String: TrackFeatures], packs: [String: Data], epoch: Double
    ) -> Exchange {
        var plan = Exchange()
        // This device's records, by the pack each belongs in.
        var local: [String: [PackedTrack]] = [:]
        for (alias, name) in names {
            guard let record = features[name.key], let track = split(alias),
                  let album = name.group.flatMap(split), album.server == track.server
            else { continue }
            let key = packKey(server: track.server, bucket: FeaturePack.bucket(album: album.key))
            local[key, default: []].append(PackedTrack(track: track.key, album: album.key, features: record))
        }
        var size = packs.values.reduce(0) { $0 + $1.count }
        for key in Set(local.keys).union(packs.keys).sorted() {
            guard let server = server(ofPack: key) else { continue }
            // What iCloud holds there that still counts, if anything.
            var cloud: [PackedTrack]?
            var written = epoch
            if let pack = packs[key] {
                switch FeaturePack.read(pack) {
                case .newer: continue
                case .stale: break
                case .tracks(let tracks, let packed):
                    // From before the reset: as good as not there.
                    if packed >= epoch {
                        cloud = tracks
                        written = packed
                    }
                }
            }
            for track in cloud ?? [] {
                let alias = "\(server)/\(track.track)"
                guard names[alias].flatMap({ features[$0.key] }) == nil else { continue }
                plan.imports.append(.init(key: alias, alias: alias, group: "\(server)/\(track.album)", features: track.features))
            }
            let merged = FeaturePack.merged(cloud ?? [], adding: local[key] ?? [])
            guard merged != cloud else { continue }
            guard let pack = FeaturePack.pack(merged, epoch: written) else {
                // Nothing that counts, here or there.
                if let stale = packs[key] {
                    plan.removals.append(key)
                    size -= stale.count
                }
                continue
            }
            let grown = size - (packs[key]?.count ?? 0) + pack.count
            guard grown <= cloudBudget else { continue }
            size = grown
            plan.writes[key] = pack
        }
        return plan
    }
}

/// One library's analysis in sum, for the Sound Analysis page: how much
/// of it has been read and what the readings look like together.
/// Another library's tracks are in none of it.
struct SonicOverview {
    /// Tracks of the library read, and how many it has (by its albums'
    /// counts; 0 until the album list has loaded).
    var analysed = 0
    var total = 0
    /// Its tracks with a file, waiting their turn, and whether the one
    /// being read now is one of them.
    var waiting = 0
    var working = false

    /// Tracks per 10 BPM, the first bin starting at `tempoFloor`.
    var tempoBins = [Int](repeating: 0, count: 16)
    static let tempoFloor = 50
    static let tempoStep = 10
    /// The quartiles either side of the median: half the tracks sit
    /// between them. Nil with no steady tempo to count.
    var tempoMiddle: ClosedRange<Int>?

    /// Tracks per key, by the tonic's pitch class.
    var major = [Int](repeating: 0, count: 12)
    var minor = [Int](repeating: 0, count: 12)
    /// The three commonest keys, commonest first.
    var topKeys: [MusicalKey] = []

    var starts: [TrackStart.Kind: Int] = [:]
    var ends: [TrackEnd.Kind: Int] = [:]

    fileprivate mutating func add(_ track: TrackFeatures, tempos: inout [Double]) {
        if let bpm = track.bpm, (track.bpmConfidence ?? 0) >= TrackFeatures.steadyTempo {
            tempos.append(bpm)
            let bin = (Int(bpm) - Self.tempoFloor) / Self.tempoStep
            tempoBins[min(max(bin, 0), tempoBins.count - 1)] += 1
        }
        if let key = track.key {
            if key.mode == .major { major[key.tonic] += 1 } else { minor[key.tonic] += 1 }
        }
        starts[track.start.kind, default: 0] += 1
        ends[track.end.kind, default: 0] += 1
    }

    fileprivate mutating func finish(tempos: [Double]) {
        let sorted = tempos.sorted()
        if let low = sorted[safe: sorted.count / 4], let high = sorted[safe: sorted.count * 3 / 4] {
            tempoMiddle = Int(low.rounded())...Int(high.rounded())
        }
        let keys = (0..<12).flatMap { tonic in
            [(MusicalKey(tonic: tonic, mode: .major), major[tonic]), (MusicalKey(tonic: tonic, mode: .minor), minor[tonic])]
        }
        topKeys = keys.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension SonicLibrary {
    /// The library whose albums these are, on `server`: its tracks and
    /// no other library's. Until the album list has loaded there is
    /// nothing to count against, and it is empty.
    func overview(server: String?, albums: [PlexAlbum]) -> SonicOverview {
        var overview = SonicOverview()
        var tempos: [Double] = []
        guard let server else { return overview }
        overview.total = albums.reduce(0) { $0 + ($1.leafCount ?? 0) }
        let library = Set(albums.map { "\(server)/\($0.ratingKey)" })
        for name in names.values {
            guard let group = name.group, library.contains(group), let track = features[name.key] else { continue }
            overview.analysed += 1
            overview.add(track, tempos: &tempos)
        }
        // The queues aren't observed; the count of them is.
        _ = pending
        overview.waiting = (window + backlog).count { $0.group.map(library.contains) ?? false }
        overview.working = current?.group.map(library.contains) ?? false
        overview.finish(tempos: tempos)
        return overview
    }

    /// How many of that library's tracks have been read, for Settings'
    /// row.
    func analysed(server: String?, albums: [PlexAlbum]) -> Int {
        guard let server else { return 0 }
        let library = Set(albums.map { "\(server)/\($0.ratingKey)" })
        return names.values.count { name in
            name.group.map(library.contains) ?? false && features[name.key] != nil
        }
    }
}

extension TrackFeatures {
    /// Under this the tempo is a guess and isn't shown: of the 161 tracks
    /// checked against essentia, 12 fell under it and half of those were
    /// wrong, four of the seven with an unrelated tempo among them.
    static let steadyTempo = 0.1

    /// "118 BPM · E minor", with whichever half is known; nil with neither.
    var summary: String? {
        var parts: [String] = []
        if let bpm, (bpmConfidence ?? 0) >= Self.steadyTempo { parts.append("\(Int(bpm.rounded())) BPM") }
        if let key { parts.append(key.name) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
