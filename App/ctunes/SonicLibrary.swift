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
    /// Tracks waiting on the analyser, for the Storage page.
    private(set) var pending = 0

    private struct Job {
        let key: String
        /// The track's server and rating key, which every copy of it has.
        let local: String
        let file: URL
    }

    @ObservationIgnored private let offline: OfflineStore
    @ObservationIgnored private let cache: TrackCache
    @ObservationIgnored private var store: FeatureStore?
    /// A track's server and rating key to what it was filed under, where
    /// they differ: a list saved by a build that read no GUID carries
    /// none, and names the track only that way.
    @ObservationIgnored private var aliases: [String: String] = [:]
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
        aliases = await store?.aliases() ?? [:]
        features = await store?.all() ?? [:]
        opened = true
        log.info("opened with \(self.features.count) tracks")
    }

    func features(for track: PlexTrack, server: String?) -> TrackFeatures? {
        guard let server else { return nil }
        let local = track.localAnalysisKey(server: server)
        return features[track.analysisKey(server: server)] ?? features[local] ?? aliases[local].flatMap { features[$0] }
    }

    /// How `track` hands over to `next`, nil until both are analysed or
    /// when the pair has no key to go by.
    func flow(from track: PlexTrack, to next: PlexTrack, server: String?) -> TrackTransition.Flow? {
        guard let from = features(for: track, server: server), let to = features(for: next, server: server)
        else { return nil }
        return TrackTransition.flow(from: from, to: to)
    }

    /// Queues every download not analysed yet, when the backlog may run
    /// and has run dry. The pins are read at most every 30s: a download
    /// reports each file twice.
    func backfill(server: String) {
        guard opened, mayBackfill else { return }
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
                        key: track.analysisKey(server: server), local: track.localAnalysisKey(server: server), file: file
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
                let file = job.file
                let began = Date()
                let result = await Task.detached(priority: .utility) {
                    Result { try SonicAnalyzer.analyze(file) }
                }.value
                switch result {
                case .success(let features):
                    if job.local != job.key { self.aliases[job.local] = job.key }
                    self.features[job.key] = features
                    await self.store?.save(features, for: job.key, alias: job.local)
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
            self?.worker = nil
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
