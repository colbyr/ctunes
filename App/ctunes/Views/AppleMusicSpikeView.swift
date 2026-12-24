import MusicKit
import PlexKit
import SwiftUI

/// SPIKE (COL-117): search the Apple Music catalog and put songs into the
/// player's queue beside Plex tracks, to see the handoff between the two
/// engines on a real phone, the lock screen and the car. Reached from the
/// foot of Settings → Apple Music: always in a debug build, and in a
/// release one once unlocked (`NowPlayingPublisher.unlockKey`).
struct AppleMusicSpikeView: View {
    let model: AppModel
    @Environment(AudioPlayer.self) private var player
    @State private var authorization = MusicAuthorization.currentStatus
    @State private var canPlayCatalog: Bool?
    @State private var query = ""
    @State private var results: [Song] = []
    @State private var error: String?
    @State private var writesNowPlaying = AudioPlayer.writesNowPlayingForAppleMusic
    @State private var releasesSession = AppleMusicEngine.releasesSession
    @State private var padsQueue = AppleMusicEngine.padsQueue
    @State private var mixableSession = AppleMusicEngine.holdsMixableSession
    @State private var sessionFirst = AppleMusicEngine.takesSessionFirst
    @State private var guardsStrayPlay = AppleMusicEngine.guardsStrayPlay
    @State private var mediaSession = NowPlayingPublisher.isOnNextLaunch
    @State private var systemPrimary = NowPlayingPublisher.asksForSystemPrimary
    @State private var bounces = NowPlayingPublisher.bouncesAtHandoffs
    @State private var bounceStyle = NowPlayingPublisher.bounceStyle
    @State private var drawsCarPage = CarPlayController.drawsNowPlaying

    var body: some View {
        List {
            Section("Status") {
                LabeledContent("Authorization", value: "\(authorization)")
                LabeledContent("Can play catalog", value: canPlayCatalog.map { $0 ? "yes" : "no" } ?? "…")
                if authorization != .authorized {
                    Button("Request access") {
                        Task {
                            authorization = await MusicAuthorization.request()
                            await refreshSubscription()
                        }
                    }
                }
                Toggle("We write lock screen info", isOn: $writesNowPlaying)
                    .onChange(of: writesNowPlaying) { _, on in
                        AudioPlayer.writesNowPlayingForAppleMusic = on
                    }
                Toggle("Release our audio session first", isOn: $releasesSession)
                    .onChange(of: releasesSession) { _, on in
                        AppleMusicEngine.releasesSession = on
                    }
                Toggle("Hold our session mixable (overrides release)", isOn: $mixableSession)
                    .onChange(of: mixableSession) { _, on in
                        AppleMusicEngine.holdsMixableSession = on
                    }
                Toggle("Take the session back first when in front", isOn: $sessionFirst)
                    .onChange(of: sessionFirst) { _, on in
                        AppleMusicEngine.takesSessionFirst = on
                    }
                Toggle("Pad MusicKit's queue (lock screen next/previous)", isOn: $padsQueue)
                    .onChange(of: padsQueue) { _, on in
                        AppleMusicEngine.padsQueue = on
                    }
            }
            Section {
                Toggle("Guard against MusicKit playing over Plex", isOn: $guardsStrayPlay)
                    .onChange(of: guardsStrayPlay) { _, on in
                        AppleMusicEngine.guardsStrayPlay = on
                    }
                Button("Press play on MusicKit's player") { player.appleMusic.poke() }
            } header: {
                Text("After the handoff back")
            } footer: {
                Text("The car's Now Playing can stay on MusicKit's player after the queue has moved on to a Plex track, and its play button then starts the Apple Music song again. Guarded, MusicKit is paused at once and the press plays or pauses the Plex track. To try it without a car: play an Apple Music song, skip on to a Plex track, then press the button here. Logs: lines starting \"guard\" and \"idle\".")
            }
            Section {
                Toggle("Publish through MediaSession", isOn: $mediaSession)
                    .onChange(of: mediaSession) { _, on in
                        NowPlayingPublisher.isOnNextLaunch = on
                    }
                LabeledContent("This launch", value: NowPlayingPublisher.isOn ? "MediaSession" : "MediaPlayer")
                if let nowPlaying = player.nowPlaying {
                    Toggle("Ask for system primary", isOn: $systemPrimary)
                        .onChange(of: systemPrimary) { _, on in
                            NowPlayingPublisher.asksForSystemPrimary = on
                        }
                    Toggle("Bounce the active player at handoffs", isOn: $bounces)
                        .onChange(of: bounces) { _, on in
                            NowPlayingPublisher.bouncesAtHandoffs = on
                        }
                    Picker("Bounce", selection: $bounceStyle) {
                        Text("One turn, early").tag(NowPlayingPublisher.BounceStyle.turn)
                        Text("There and back").tag(NowPlayingPublisher.BounceStyle.thereAndBack)
                    }
                    .onChange(of: bounceStyle) { _, style in
                        NowPlayingPublisher.bounceStyle = style
                    }
                    if let session = nowPlaying.session {
                        LabeledContent("App primary", value: session.isApplicationPrimary ? "yes" : "no")
                        LabeledContent("System primary", value: session.isSystemPrimary ? "yes" : "no")
                        Button("Ask now") { nowPlaying.claim("spike page") }
                        if nowPlaying.mirror != nil {
                            LabeledContent("Active player", value: nowPlaying.leading)
                            Button("Bounce now") { nowPlaying.bounce("spike page") }
                        }
                    } else {
                        LabeledContent("Session", value: "none until a queue plays")
                    }
                }
            } header: {
                Text("Now Playing session (iOS 27)")
            } footer: {
                Text("One session for both engines, with a declared play state, in place of the lock screen info and remote commands. Read at launch: quit and reopen after changing it. \"We write lock screen info\" does nothing under it. The bounce changes which of two players of ours is the active one, which is what tells the car to pick its player again; the switch is read when a queue starts, the style at each bounce. There and back is the one seen working 12-23, about a second behind each handoff. One turn asks earlier and once, with spare players registered behind it so the system works out the playing state again. \"Take the session back first\" (under Status) is the hand-back to a Plex track: on, with the app or the car's screen in front, our audio session is exclusive before the track loads; off, it plays under the mixable one first and the car follows about 0.3s later. Logs: category AppleMusic, lines starting \"session\".")
            }
            Section {
                Toggle("Draw Now Playing ourselves", isOn: $drawsCarPage)
                    .onChange(of: drawsCarPage) { _, on in
                        CarPlayController.drawsNowPlaying = on
                    }
            } header: {
                Text("In the car")
            } footer: {
                Text("The fallback. Playing from a list in the car opens a page of ours (cover, names, play/pause, Up Next) where the system's Now Playing would open. It is drawn from our own player, so it is right for either engine. The bar's Now Playing button still opens the system's. Takes effect the next time something is played from the car.")
            }
            Section {
                TextField("Search Apple Music", text: $query)
                    .onSubmit { Task { await search() } }
                    .autocorrectionDisabled()
                if let error { Text(error).foregroundStyle(.red) }
            } footer: {
                Text("Start a Plex album first, then Play Next a song here: the queue hands Plex → Apple Music → Plex. Logs: category AppleMusic.")
            }
            Section("Results") {
                ForEach(results) { song in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(song.title)
                            Text("\(song.artistName) · \(song.albumTitle ?? "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("Play Now") { enqueue(song, .now) }
                            Button("Play Next") { enqueue(song, .next) }
                            Button("Add to Queue") { enqueue(song, .end) }
                            Divider()
                            Button("Prewarm MusicKit with this") {
                                player.appleMusic.prewarm(song)
                            }
                            Button("Raw MusicKit (pauses Plex, no queue)") {
                                player.pause()
                                player.appleMusic.rawPlay(song)
                            }
                        } label: {
                            Image(systemName: "plus.circle")
                        }
                    }
                }
            }
        }
        .navigationTitle("Apple Music Spike")
        .task { await refreshSubscription() }
    }

    private enum Placement { case now, next, end }

    private func enqueue(_ song: Song, _ placement: Placement) {
        guard let library = model.library else {
            error = "No library open"
            return
        }
        let track = AppleMusic.shared.track(song, artists: [])
        switch placement {
        case .now: player.play([track], startingAt: 0, library: library)
        case .next: player.playNext([track], library: library)
        case .end: player.addToQueue([track], library: library)
        }
    }

    private func refreshSubscription() async {
        guard MusicAuthorization.currentStatus == .authorized else { return }
        do {
            canPlayCatalog = try await MusicSubscription.current.canPlayCatalogContent
        } catch {
            self.error = "\(error)"
        }
    }

    private func search() async {
        guard !query.isEmpty else { return }
        error = nil
        do {
            var request = MusicCatalogSearchRequest(term: query, types: [Song.self])
            request.limit = 15
            results = Array(try await request.response().songs)
        } catch {
            self.error = "\(error)"
        }
    }
}

/// SPIKE (COL-117): runs `AppleMusicLibraryProbe` and shows its report,
/// to copy or share off the phone.
struct AppleMusicLibraryProbeView: View {
    @State private var report: String?
    @State private var running = false

    var body: some View {
        List {
            Section {
                Button(running ? "Reading the library…" : "Run") {
                    running = true
                    Task {
                        if MusicAuthorization.currentStatus == .notDetermined {
                            _ = await MusicAuthorization.request()
                        }
                        report = await AppleMusicLibraryProbe.run(catalog: AppRuntime.shared.catalog)
                        running = false
                    }
                }
                .disabled(running)
                if let report {
                    ShareLink("Share Report", item: report)
                    Button("Copy Report") { UIPasteboard.general.string = report }
                }
            } footer: {
                Text("Reads every album, artist, song and playlist in the Music library and reports ids, artwork, timings, play counts and downloads. Open the browse root first so the Plex comparison has its lists. Worth running again on a second device, in airplane mode, and after playing an Apple Music song through the app.")
            }
            if let report {
                Section("Report") {
                    Text(report)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Library Probe")
    }
}

/// SPIKE (COL-117): the autoplay probe's page (`AppleMusicAutoplayProbe`).
struct AppleMusicAutoplayProbeView: View {
    @State private var seeds = ""
    @State private var report: String?
    @State private var running = false

    var body: some View {
        List {
            Section {
                TextField("Seed artists, separated by |", text: $seeds)
                    .autocorrectionDisabled()
                Button(running ? "Asking Apple Music…" : "Run") {
                    running = true
                    Task {
                        if MusicAuthorization.currentStatus == .notDetermined {
                            _ = await MusicAuthorization.request()
                        }
                        let spec = seeds.trimmingCharacters(in: .whitespaces)
                        report = await AppleMusicAutoplayProbe.run(spec: spec.isEmpty ? "rotation" : spec, catalog: AppRuntime.shared.catalog)
                        running = false
                    }
                }
                .disabled(running)
                if let report {
                    ShareLink("Share Report", item: report)
                    Button("Copy Report") { UIPasteboard.general.string = report }
                }
            } footer: {
                Text("Asks Apple Music for the artists similar to a set of seeds and ranks them by how many seeds name them. Seeds from the queue when there is one, then from On Rotation unless names are given. Open the browse root first, and play a mix before running to see what its queue would lead to.")
            }
            if let report {
                Section("Report") {
                    Text(report)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Autoplay Probe")
    }
}
