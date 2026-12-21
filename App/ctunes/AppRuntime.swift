import Observation
import PlexKit
import SwiftUI

/// The one model and player, shared by every scene. The phone window and
/// the CarPlay scene are peers: either can be the first to connect, and a
/// car can launch the app with the phone locked and no window at all. So
/// the wiring that used to hang off `ContentView` (bootstrap, the player's
/// rediscovery hook, the library hand-off, stopping on sign-out) lives here,
/// where it runs whichever scene comes up.
@MainActor
final class AppRuntime {
    static let shared = AppRuntime()

    let model: AppModel
    let player: AudioPlayer
    /// The section as the browse root loaded it, read by the search page
    /// and Siri's value query; here rather than on `LibraryView` because
    /// an intent can fire with no window and has to fill it itself.
    let catalog = LibraryCatalog()
    /// A `ctunes://` URL's route, parked until the library stack is up.
    let links = DeepLinks()
    /// What this Apple ID has paid for: the trial, the unlock. Here for
    /// the same reason as the model: the car and an intent ask it with
    /// no window up.
    let purchases = Purchases()
    /// Asks for an App Store rating once someone has listened enough.
    let reviews: ReviewRequests
    /// Tops the queue up when it is about to run out (`Autoplay.swift`).
    let autoplay: Autoplay

    private init() {
        // One cache with two roots, shared by the player (window prefetch)
        // and the offline store (pins), so a single pump decides what
        // downloads next.
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "ctunes/Offline")
        let cache = TrackCache(
            directory: caches.appending(path: "Tracks"),
            pinnedDirectory: support.appending(path: "Tracks"),
            limit: AudioPlayer.storedCacheLimit,
            session: AudioPlayer.downloadSession()
        )
        let store = OfflineStore(directory: support, cache: cache)
        player = AudioPlayer(cache: cache)
        model = AppModel(offline: store, cache: cache)
        reviews = ReviewRequests(model: model, purchases: purchases)
        autoplay = Autoplay(player: player, model: model, purchases: purchases)

        // The player's stream failures go through the same rediscovery as
        // a browse fetch. The library is handed over here, before the
        // player reloads, rather than left to the observation below.
        player.connectionLost = { [model, player] error in
            let recovered = await model.connectionLost(error)
            player.adopt(model.library)
            return recovered
        }
        player.queueKeyProvider = { [model] in model.storageKey("playQueue") }
        player.shuffleRefinement = { [model] tracks in model.seamOrder(tracks) }
        // A download, a mix or a listener asked for without the full app
        // raises the offer instead; set before bootstrap so nothing is
        // fetched for a pin, and no veto applies, on a launch that is
        // already locked.
        model.downloads.permit = { [purchases] in purchases.require(.downloads) }
        model.permit = { [purchases] in purchases.require($0) }
        model.locked = !purchases.isFull
        player.streamQualityLocked = !purchases.isFull
        model.collectionStarted = { [reviews] in reviews.collectionStarted() }
        model.hiddenChanged = { [model, player] before in
            QueueCleanup.offer(before: before, model: model, player: player)
        }
        followAccess()
        followModel()
        followSavedQueue()
        followPlaylists()
        followSonic()
        autoplay.follow()
        followSceneActivation()
        Task { await model.bootstrap() }
        #if DEBUG
        SiriDevHook.run()
        // `CTUNES_DEV_REVIEW=1` makes the rating request once launch has
        // settled, as if an album had just started: no hook can tap Play.
        if ReviewRequests.forced {
            let reviews = reviews
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                reviews.collectionStarted()
            }
        }
        // `CTUNES_DEV_URL` opens a `ctunes://` URL a few seconds after
        // launch, the way a widget's link would: `simctl openurl` from the
        // terminal is another app's link and stops at the "Open in…?"
        // prompt.
        if let spec = ProcessInfo.processInfo.environment["CTUNES_DEV_URL"], let url = URL(string: spec) {
            let links = links, model = model, catalog = catalog
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(6))
                links.open(url, model: model, catalog: catalog)
            }
        }
        #endif
    }

    /// Siri learns the playlist names from the App Shortcuts' parameter
    /// query when they register, so the registration is refreshed when
    /// the names change: a playlist made this morning is speakable by
    /// the afternoon drive.
    private func followPlaylists() {
        let model = model
        Task { @MainActor in
            var titles = model.playlists.map(\.title)
            for await current in Observations({ model.playlists.map(\.title) }) where current != titles {
                titles = current
                CtunesShortcuts.updateAppShortcutParameters()
            }
        }
    }

    /// Analysis follows the files (`SonicLibrary`): the queue's window is
    /// offered whenever the queue moves or a file lands, which is when a
    /// track just fetched has something to read, and the pins on the same
    /// beat, though those only run on power.
    private func followSonic() {
        let model = model, player = player
        Task { @MainActor in
            await model.sonic.open()
            #if DEBUG
            // `CTUNES_DEV_SONIC=reset` resets the analysis as the page's
            // button does; `reset-elsewhere` as another device's reset
            // lands here. Neither can be tapped or had with one device.
            if let ask = ProcessInfo.processInfo.environment["CTUNES_DEV_SONIC"] {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(12))
                    await model.sonic.developmentReset(elsewhere: ask == "reset-elsewhere")
                }
            }
            #endif
            for await (server, window) in Observations({ () -> (String?, [PlexTrack]) in
                _ = model.downloads.generation
                // Unlocked, what is playing and down is offered again.
                _ = model.locked
                let window = [player.currentTrack].compactMap { $0 } + player.queue.upcoming.prefix(3).map(\.item)
                return (model.library?.serverIdentifier, window)
            }) {
                guard let server else { continue }
                model.sonic.consider(window, server: server, playing: true)
                model.sonic.backfill(server: server)
            }
        }
    }

    /// The last session's queue, put back paused as soon as a library is
    /// open, from disk at launch before the server answers, so the column
    /// can offer to resume it and the mini player shows it. Again when the
    /// library changes, while nothing has been played: each library keeps
    /// its own queue.
    private func followSavedQueue() {
        let model = model, player = player
        Task { @MainActor in
            var restoredKey: String?
            for await key in Observations({ model.library == nil ? nil : model.storageKey("playQueue") }) {
                guard let key, key != restoredKey, let library = model.library else { continue }
                guard player.queue.isEmpty || player.isRestored else { continue }
                restoredKey = key
                let snapshot = await Task.detached(priority: .userInitiated) {
                    AudioPlayer.queueStore.load(key: key)
                }.value
                // Something may have started playing while the file was read.
                guard player.queue.isEmpty || player.isRestored else { continue }
                if let snapshot {
                    player.restore(snapshot, key: key, library: library)
                    #if DEBUG
                    // `CTUNES_DEV_RESUME=1` plays the restored queue once
                    // the server answers, so a screen shows a track playing.
                    if ProcessInfo.processInfo.environment["CTUNES_DEV_RESUME"] == "1" {
                        for _ in 0..<40 where model.library?.isConnected != true {
                            try? await Task.sleep(for: .milliseconds(500))
                        }
                        if player.isRestored { player.resume() }
                    }
                    #endif
                } else {
                    player.forgetRestored()
                }
            }
        }
    }

    /// Coming to the front is when to look for the server again. On the
    /// notification rather than a window's `scenePhase`, so the car's
    /// scene counts: launched from CarPlay with the phone locked there is
    /// no window, and nothing on activation looked for the server again.
    /// Never removed: the runtime lives as long as the process.
    private func followSceneActivation() {
        let model = model, purchases = purchases
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                model.refreshFromCloud()
                await model.sceneActivated()
            }
            // A trial that ran out while the app was away is settled
            // here, and a purchase made on another device is heard.
            Task { @MainActor in await purchases.refresh() }
        }
    }

    /// The full app opening or closing: the vetoes stop or apply again,
    /// the cache holds or releases the pin queue, streams go back to the
    /// original or to the quality chosen, and the widgets lock or free
    /// their mixes of several picks.
    private func followAccess() {
        let model = model, player = player, purchases = purchases
        Task { @MainActor in
            var full: Bool?
            for await current in Observations({ purchases.isFull }) where current != full {
                let unlocked = full == false && current
                full = current
                model.locked = !current
                player.streamQualityLocked = !current
                WidgetFeedWriter.setLocked(!current)
                if unlocked { await model.resumeDownloads() }
            }
        }
    }

    /// The player adopts the library when it is replaced and again when
    /// its connection attaches, moves or detaches: a queue that started
    /// with no server reports timelines once one answers, and one that
    /// started online keeps playing pinned files. And sign-out lives in
    /// the model, which doesn't know the player: stop playback and drop
    /// the cached audio when it happens.
    private func followModel() {
        let model = model, player = player, catalog = catalog, purchases = purchases
        Task { @MainActor in
            var generation = model.libraryGeneration
            var connection = model.connection
            var state = model.state
            var section = model.selectedSection?.key
            for await current in Observations({
                (state: model.state, generation: model.libraryRevision,
                 connection: model.connection, section: model.selectedSection?.key)
            }) {
                if current.generation != generation || current.connection != connection {
                    generation = current.generation
                    connection = current.connection
                    player.adopt(model.library)
                }
                // A library switch starts the catalog over with the root.
                if current.section != section {
                    section = current.section
                    catalog.reset()
                }
                if current.state != state {
                    let signedOut = current.state == .signedOut && state == .signedIn
                    state = current.state
                    // No library to present the offer over: one asked
                    // for by a widget's link as the app launched would
                    // otherwise rise unasked after the next sign-in.
                    if current.state == .signedOut { purchases.offer = nil }
                    if signedOut { await player.signOut() }
                }
            }
        }
    }
}
