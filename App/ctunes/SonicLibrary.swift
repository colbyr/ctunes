import Observation
import os
import PlexKit
import SonicKit
import UIKit

/// What on-device analysis knows about the tracks (`notes/sonic-analysis.md`):
/// tempo, key, loudness and how each one starts and ends, worked out from
/// the files the track cache already holds and kept in
/// `Application Support/ctunes/Sonic.sqlite` under the track's Plex GUID.
///
/// Nothing is fetched for it. The queue's window (the playing track and
/// the next three, which the cache keeps on disk) is analysed as the files
/// land, a second or two each at utility priority; the downloads are
/// worked through only on power and with the phone cool. A track with no
/// file is simply not known yet, and every reader takes nil for that.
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

    enum Activity {
        case idle
        case working
        /// Downloads are waiting for power.
        case parked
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
    /// Queued, done or failed in this launch, by `Job.local`: never
    /// queued twice.
    @ObservationIgnored private var taken: Set<String> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// When the pins were last read for the backlog.
    @ObservationIgnored private var scanned = Date.distantPast
    @ObservationIgnored private let log = Logger(subsystem: "com.colbyr.ctunes", category: "Sonic")

    init(store offline: OfflineStore, cache: TrackCache) {
        self.offline = offline
        self.cache = cache
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.work() }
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
        names = await store?.names() ?? [:]
        features = await store?.all() ?? [:]
        opened = true
        log.info("opened with \(self.features.count) tracks")
    }

    func features(for track: PlexTrack, server: String?) -> TrackFeatures? {
        server.flatMap { filed(track, server: $0) }.flatMap { features[$0] }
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

    /// How `track` hands over to `next`, nil until both are analysed or
    /// when the pair has no key to go by.
    func flow(from track: PlexTrack, to next: PlexTrack, server: String?) -> TrackTransition.Flow? {
        guard let from = features(for: track, server: server), let to = features(for: next, server: server)
        else { return nil }
        return TrackTransition.flow(from: from, to: to)
    }

    /// Queues every download not analysed yet, once the backlog has run
    /// dry. On battery too, where it only waits (`next`): the Sound
    /// Analysis page says how many are waiting for power, and a track
    /// the first build read is filed under its album at once. The pins
    /// are read at most every 30s: a download reports each file twice.
    func backfill(server: String) {
        guard opened else { return }
        guard backlog.isEmpty else { return work() }
        guard Date().timeIntervalSince(scanned) > 30 else { return }
        scanned = Date()
        Task {
            consider(await offline.pinnedTracks(server: server), server: server, playing: false)
        }
    }

    /// Queues the tracks that have a file and no features yet. `playing`
    /// is done first and on battery: the queue's window, or a list
    /// someone is looking at the flow of. The rest waits for power.
    func consider(_ tracks: [PlexTrack], server: String, playing: Bool) {
        guard opened else { return }
        note(tracks, server: server)
        // A playing track already taken may be sitting in the backlog.
        let fresh = tracks.filter { track in
            features(for: track, server: server) == nil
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
                    // Parked for power, and now it plays: it jumps the wait.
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

    /// Forgets everything read. Tracks are read again as they play and
    /// as the downloads' turn comes round.
    func reset() async {
        window = []
        backlog = []
        taken = []
        pending = 0
        scanned = .distantPast
        names = [:]
        features = [:]
        await store?.removeAll()
    }

    /// Whether the backlog may run: on power (or a device with no battery
    /// to report, a Mac or the simulator), not in Low Power Mode, and not
    /// already warm.
    private var mayBackfill: Bool {
        let state = UIDevice.current.batteryState
        let powered = state == .charging || state == .full || state == .unknown
        let thermal = ProcessInfo.processInfo.thermalState
        return powered && !ProcessInfo.processInfo.isLowPowerModeEnabled && (thermal == .nominal || thermal == .fair)
    }

    private func next() -> Job? {
        if !window.isEmpty { return window.removeFirst() }
        if !backlog.isEmpty, mayBackfill { return backlog.removeFirst() }
        return nil
    }

    /// One track at a time, off the main actor.
    private func work() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let job = self.next() {
                self.activity = .working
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
            }
            self?.settle()
        }
    }

    private func settle() {
        worker = nil
        activity = backlog.isEmpty ? .idle : .parked
    }
}

/// One library's analysis in sum, for the Sound Analysis page: how much
/// of it has been read and what the readings look like together.
struct SonicOverview {
    /// Tracks of the library read, and how many it has (by its albums'
    /// counts; 0 until the album list has loaded).
    var analysed = 0
    var total = 0
    /// Records that belong to no album of this library: another
    /// library's, or read before their album was known.
    var elsewhere = 0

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
    /// The library whose albums these are, on `server`. Until the album
    /// list has loaded there is nothing to count against, and it sums
    /// everything read.
    func overview(server: String?, albums: [PlexAlbum]) -> SonicOverview {
        var overview = SonicOverview()
        var tempos: [Double] = []
        overview.total = albums.reduce(0) { $0 + ($1.leafCount ?? 0) }
        guard let server, overview.total > 0 else {
            for track in features.values { overview.add(track, tempos: &tempos) }
            overview.analysed = features.count
            overview.finish(tempos: tempos)
            return overview
        }
        let library = Set(albums.map { "\(server)/\($0.ratingKey)" })
        var counted: Set<String> = []
        for name in names.values {
            guard let group = name.group, library.contains(group), let track = features[name.key] else { continue }
            overview.analysed += 1
            counted.insert(name.key)
            overview.add(track, tempos: &tempos)
        }
        overview.elsewhere = features.count - counted.count
        overview.finish(tempos: tempos)
        return overview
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
