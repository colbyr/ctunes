import CarPlay
import CoreMedia
import Observation
import PlexKit
import SwiftUI
import UIKit

/// Drives the car screen from the shared model and player. Templates, not
/// views: an audio app gets lists, a tab bar and the system's Now Playing,
/// which is drawn from the same `MPNowPlayingInfoCenter` and remote
/// commands the lock screen already uses, so transport, shuffle and repeat
/// come for free. The lists fetch through `model.library` the way a screen
/// does, drop the active listeners' vetoes, and hand taps to `AudioPlayer`.
/// Offline, only a track with a file enters the queue, as in the item menus.
@MainActor
final class CarPlayController: NSObject, CPNowPlayingTemplateObserver {
    private let interface: CPInterfaceController
    private let model: AppModel
    private let player: AudioPlayer
    private let purchases: Purchases
    /// CarPlay is part of the full app. Read when the car connects and
    /// only ever raised after that: a trial that runs out mid-drive
    /// keeps the screen it has until the next time the car connects.
    private var unlocked: Bool

    /// The root tabs, filled once the library answers and refilled when it
    /// is swapped. Kept across swaps so a phone that walks from Wi-Fi to
    /// cellular mid-browse doesn't lose its place in the stack.
    private let mixesList = CPListTemplate(title: "Mixes", sections: [])
    private let rotationList = CPListTemplate(title: "On Rotation", sections: [])
    private let artistsList = CPListTemplate(title: "Artists", sections: [])
    private let playlistsList = CPListTemplate(title: "Playlists", sections: [])
    /// No tab of its own: the row at the head of Playlists pushes it, as
    /// the Favorites tile leads the playlists on the phone. One list kept
    /// filled like a tab, so a heart or a veto lands on it while it is up.
    private let favoritesList = CPListTemplate(title: "Favorites", sections: [])
    private var tabBar: CPTabBarTemplate?

    private var albums: [PlexAlbum] = []
    /// By `PlexAlbum.artistKey`: what an artist pick has left to play.
    private var albumsByArtist: [String: [PlexAlbum]] = [:]
    private var artists: [PlexArtist] = []
    private var favorites: [PlexTrack] = []
    private var rotation: Rotation = .none
    /// The library generation the lists were fetched from; nil until then.
    private var loadedGeneration: Int?
    private var loading: Task<Void, Never>?
    private var observers: [Task<Void, Never>] = []

    /// SPIKE: the Now Playing page we draw (`drawsNowPlaying`), its
    /// header, and the cover the header shows with the thumb it is for.
    private var playingPage: CPListTemplate?
    private var playingHeader: CPListTemplateDetailsHeader?
    private var playingArt: (thumb: String?, image: UIImage)?

    /// What the root should be for the model's state. A message is a list
    /// with nothing in it but the empty-view text (and a "Try again" row
    /// when there is something to retry).
    private enum Root: Equatable {
        case message(title: String, subtitle: String, retry: Bool)
        case library
    }
    private var root: Root?

    /// A car screen holds about eight rows; sixty albums is already a scroll.
    private static let albumLimit = min(60, Int(CPListTemplate.maximumItemCount))
    /// How much of what was played lately follows the pins.
    private static let recentLimit = 10

    /// What a mix's row carries in `userInfo`, where a track's row carries
    /// its rating key, so `markPlaying` can tell which queue it started.
    private struct MixRow {
        let key: String
    }

    init(interfaceController: CPInterfaceController, runtime: AppRuntime) {
        interface = interfaceController
        model = runtime.model
        player = runtime.player
        purchases = runtime.purchases
        unlocked = runtime.purchases.isFull
        super.init()
        configureLists()
        configureNowPlaying()
        followModel()
        followMixes()
        followPlayer()
    }

    /// The scene is gone: stop following the model, and stop being the Now
    /// Playing observer, which is a shared object that outlives the scene.
    func disconnect() {
        observers.forEach { $0.cancel() }
        observers = []
        loading?.cancel()
        CPNowPlayingTemplate.shared.remove(self)
    }

    // MARK: - Root

    private func configureLists() {
        mixesList.tabImage = UIImage(systemName: "square.stack")
        rotationList.tabImage = UIImage(systemName: "arrow.trianglehead.2.clockwise")
        artistsList.tabImage = UIImage(systemName: "music.microphone")
        playlistsList.tabImage = UIImage(systemName: "music.note.list")
        for list in tabs + [favoritesList] {
            list.emptyViewTitleVariants = ["Loading…"]
        }
    }

    /// Four tabs, most used first. Five were too many: a small screen
    /// draws the bar as titles alone and cut three of them short, the
    /// widest being Recently Added, which On Rotation already covers.
    /// Mixes lead because a row there starts music in one tap; the
    /// favorites are a pin among them and the first row of Playlists.
    private var tabs: [CPListTemplate] {
        Array([mixesList, rotationList, artistsList, playlistsList].prefix(CPTabBarTemplate.maximumTabCount))
    }

    /// Re-evaluates the root on every state, library, section or veto
    /// change. `Observations` fires once for the current values, so the
    /// first pass sets the root at connect time.
    private func followModel() {
        let model = model, purchases = purchases
        observers.append(Task { @MainActor [weak self] in
            let changes = Observations {
                (
                    state: model.state,
                    generation: model.libraryRevision,
                    section: model.selectedSection?.key,
                    hidden: model.roster.hidden,
                    playlists: model.playlists,
                    full: purchases.isFull
                )
            }
            for await change in changes {
                guard let self else { return }
                // Bought or started on the phone with the car connected.
                if change.full { self.unlocked = true }
                self.apply(generation: change.generation)
            }
        })
    }

    /// The Mixes tab alone follows the pins and what was played, so a mix
    /// started anywhere moves to the head of Recent without the other
    /// three lists refilling under whoever is scrolling them.
    private func followMixes() {
        let model = model
        observers.append(Task { @MainActor [weak self] in
            let changes = Observations { (pins: model.shortcuts, recents: model.recentMixes) }
            for await _ in changes {
                guard let self else { return }
                self.renderMixes()
            }
        })
    }

    private func apply(generation: Int) {
        let desired = desiredRoot()
        if desired != root {
            root = desired
            setRoot(desired)
        }
        guard desired == .library else { return }
        if loadedGeneration != generation {
            reload(generation: generation)
        } else {
            render()
        }
    }

    private func desiredRoot() -> Root {
        switch model.state {
        case .loading, .connecting:
            return .message(title: "Connecting…", subtitle: "Looking for your Plex server.", retry: false)
        case .signedOut, .linking:
            return .message(
                title: "Sign in on your iPhone",
                subtitle: "Open Disc Changer on your phone to link your Plex account.",
                retry: false
            )
        case .connectFailed:
            return .message(
                title: "Can't reach your server",
                subtitle: model.errorMessage ?? "No Plex server answered.",
                retry: true
            )
        case .signedIn:
            guard model.selectedSection != nil else {
                return .message(
                    title: "Choose a library on your iPhone",
                    subtitle: "This server has more than one music library.",
                    retry: false
                )
            }
            guard unlocked else {
                let started = purchases.access != .notStarted
                return .message(
                    title: "Unlock on your iPhone",
                    subtitle: started
                        ? "Your free trial has ended. Open Disc Changer on your phone to unlock CarPlay."
                        : "CarPlay is part of the full app. Open Disc Changer on your phone to try it free.",
                    retry: false
                )
            }
            return .library
        }
    }

    private func setRoot(_ root: Root) {
        switch root {
        case .message(let title, let subtitle, let retry):
            tabBar = nil
            interface.setRootTemplate(messageTemplate(title: title, subtitle: subtitle, retry: retry), animated: true, completion: nil)
        case .library:
            let bar = CPTabBarTemplate(templates: tabs)
            tabBar = bar
            interface.setRootTemplate(bar, animated: true, completion: nil)
        }
    }

    private func messageTemplate(title: String, subtitle: String, retry: Bool) -> CPListTemplate {
        let list = CPListTemplate(title: "Disc Changer", sections: [])
        list.emptyViewTitleVariants = [title]
        list.emptyViewSubtitleVariants = [subtitle]
        guard retry else { return list }
        // A list with rows shows no empty view, so the message becomes a
        // row of its own above the action.
        let notice = CPListItem(text: title, detailText: subtitle)
        notice.isEnabled = false
        let again = CPListItem(text: "Try again", detailText: nil, image: UIImage(systemName: "arrow.clockwise"))
        again.handler = { [weak self] _, completion in
            Task { @MainActor in
                await self?.model.connect()
                completion()
            }
        }
        list.updateSections([CPListSection(items: [notice, again])])
        return list
    }

    // MARK: - Library

    /// The same reads the browse root and Favorites make, the playlist
    /// list through the model since a car can launch the app with no
    /// window to load it. A miss the library can't fetch leaves the
    /// lists with whatever they had.
    private func reload(generation: Int) {
        loading?.cancel()
        guard let library = model.library, let section = model.selectedSection else { return }
        let model = model
        loading = Task { @MainActor [weak self] in
            do {
                async let plays = library.playHistory(inSection: section.key, since: .now - Rotation.window)
                async let favorites = library.favoriteTracks(inSection: section.key)
                async let artists = library.artists(inSection: section.key)
                async let playlists: () = model.loadPlaylists()
                let albums = try await library.albums(inSection: section.key)
                // Optional: On Rotation falls back to play counts without it.
                let history = (try? await plays) ?? []
                let (favoriteTracks, artistList) = try await (favorites, artists)
                await playlists
                guard let self, !Task.isCancelled else { return }
                self.albums = albums
                self.albumsByArtist = Dictionary(grouping: albums, by: \.artistKey)
                self.artists = artistList
                self.favorites = favoriteTracks
                self.rotation = Rotation(history: history, albums: albums)
                self.loadedGeneration = generation
                self.render()
            } catch {}
        }
    }

    /// Fills the four tabs from what was fetched, minus what the active
    /// listeners veto. Cheap enough to run again when a veto flips.
    private func render() {
        guard loadedGeneration != nil else { return }
        let hidden = model.roster.hidden
        let visible = albums.filter { !hidden.hides($0) }

        renderMixes()

        let onRotation = AlbumView.mostPlayed.sorted(visible, rotation: rotation).prefix(Self.albumLimit)
        rotationList.emptyViewTitleVariants = ["Nothing played yet"]
        rotationList.updateSections([CPListSection(items: onRotation.map(albumItem))])

        artistsList.emptyViewTitleVariants = ["No artists"]
        artistsList.updateSections(artistSections(artists.filter { !hidden.artists.contains($0.ratingKey) }))

        let hearted = favorites.filter { !hidden.hides($0) }
        favoritesList.emptyViewTitleVariants = ["No favorites yet"]
        favoritesList.emptyViewSubtitleVariants = ["Heart a track on your iPhone and it shows up here."]
        favoritesList.updateSections(favoriteSections(hearted))

        // The favorites lead, as their tile does on the phone, then the
        // playlists A to Z: the car has no arrange chip.
        let playlists = AlbumView.artist.sorted(model.playlists).prefix(Int(CPListTemplate.maximumItemCount) - 1)
        playlistsList.updateSections([CPListSection(items: [favoritesItem(count: hearted.count)] + playlists.map(playlistItem))])
    }

    /// The phone's row of mix cards as a list: the pins in their order,
    /// then what was played lately, the last played first. A row plays
    /// in one tap. One whose every pick is hidden for the people
    /// listening is left out, as its card is on the phone.
    private func renderMixes() {
        guard loadedGeneration != nil else { return }
        let hidden = model.roster.hidden
        let shown = RecentMixItem.all(model, pinned: model.shortcuts).filter { mix in
            mix.picks.isEmpty || !mix.picks.allSatisfy { isHidden($0, by: hidden) }
        }
        let pins = shown.filter { $0.pinned != nil }
        let recents = shown.filter { $0.pinned == nil }.prefix(Self.recentLimit)
        var sections: [CPListSection] = []
        if !pins.isEmpty {
            sections.append(CPListSection(items: pins.map { mixItem($0, hidden: hidden) }))
        }
        if !recents.isEmpty {
            sections.append(CPListSection(items: recents.map { mixItem($0, hidden: hidden) }, header: "Recent", sectionIndexTitle: nil))
        }
        mixesList.emptyViewTitleVariants = ["No mixes yet"]
        mixesList.emptyViewSubtitleVariants = ["Pin a mix on your iPhone and it shows up here."]
        mixesList.updateSections(sections)
    }

    /// Whether a pick has nothing left for the people listening: an
    /// artist or album by its own veto or a wider one, an artist with
    /// every album vetoed, the favorites with every heart vetoed. A
    /// playlist's tracks aren't known here, and not knowing keeps the row.
    private func isHidden(_ pick: MixPick, by hidden: VetoSet) -> Bool {
        if pick.isHidden(by: hidden) { return true }
        switch pick {
        case .favorites:
            return !favorites.isEmpty && !favorites.contains { !hidden.hides($0) }
        case .artist(let key, _, _):
            let theirs = albumsByArtist[key] ?? []
            return !theirs.isEmpty && !theirs.contains { !hidden.hides($0) }
        case .playlist, .album:
            return false
        }
    }

    /// The line under a mix. For one pick, what it holds for the people
    /// listening, an album its artist and year; for several, what is in
    /// it, with the picks the listeners hide left out.
    private func detail(of mix: RecentMixItem, hidden: VetoSet) -> String? {
        guard mix.picks.count == 1 else {
            let shown = mix.picks.filter { !isHidden($0, by: hidden) }
            return SavedMix(name: "", picks: shown, style: mix.style).caption
        }
        switch mix.picks[0] {
        case .favorites:
            return PlexPlaylist.trackCount(favorites.filter { !hidden.hides($0) }.count)
        case .playlist(let key, _, _):
            return model.playlists.first { $0.ratingKey == key }?.subtitle
        case .artist(let key, _, _):
            let count = (albumsByArtist[key] ?? []).filter { !hidden.hides($0) }.count
            return count == 0 ? nil : "\(count) album\(count == 1 ? "" : "s")"
        case .album(let key, _, _, let artist, _):
            let album = albums.first { $0.ratingKey == key }
            let line = [album?.parentTitle ?? artist, album?.year.map(String.init)].compactMap { $0 }
            return line.isEmpty ? nil : line.joined(separator: " · ")
        }
    }

    /// Alphabetical, one section per initial with an index letter, capped
    /// at what the car will show.
    private func artistSections(_ artists: [PlexArtist]) -> [CPListSection] {
        let sorted = AlbumView.artist.sorted(artists).prefix(Int(CPListTemplate.maximumItemCount))
        var order: [String] = []
        var groups: [String: [CPListItem]] = [:]
        for artist in sorted {
            let initial = artist.title.first.map { $0.isLetter ? String($0).uppercased() : "#" } ?? "#"
            if groups[initial] == nil { order.append(initial) }
            groups[initial, default: []].append(artistItem(artist))
        }
        return order.map { CPListSection(items: groups[$0] ?? [], header: $0, sectionIndexTitle: $0) }
    }

    /// Newest heart first, the Favorites page's default order, under a
    /// Shuffle and a Play row.
    private func favoriteSections(_ tracks: [PlexTrack]) -> [CPListSection] {
        guard !tracks.isEmpty else { return [] }
        let ordered = tracks.enumerated().sorted { a, b in
            (a.element.lastRatedAt ?? -1, -a.offset) > (b.element.lastRatedAt ?? -1, -b.offset)
        }.map(\.element)
        let actions = CPListSection(items: [
            actionItem("Shuffle Favorites", symbol: "shuffle") { [weak self] in
                self?.play(ordered, as: .shuffle, of: [.favorites])
            },
            actionItem("Play", symbol: "play.fill") { [weak self] in
                self?.play(ordered, as: .play, of: [.favorites])
            },
        ])
        let rows = ordered.prefix(Int(CPListTemplate.maximumItemCount) - 2).map { track in
            trackItem(track, detail: track.grandparentTitle, in: ordered)
        }
        return [actions, CPListSection(items: rows)]
    }

    // MARK: - Drill-down

    /// The album's tracks under Play and Shuffle. The spinner on the tapped
    /// row runs until the fetch is back, which `completion` ends.
    private func showAlbum(_ album: PlexAlbum) async {
        let tracks = await tracks(of: album)
        let pick = MixPick(album: album)
        var sections: [CPListSection] = []
        if !tracks.isEmpty {
            sections.append(CPListSection(items: [
                actionItem("Play", symbol: "play.fill") { [weak self] in self?.play(tracks, as: .play, of: [pick]) },
                actionItem("Shuffle", symbol: "shuffle") { [weak self] in self?.play(tracks, as: .shuffle, of: [pick]) },
            ]))
            let rows = tracks.prefix(Int(CPListTemplate.maximumItemCount) - 2).map { track in
                trackItem(track, detail: track.trackArtist ?? Self.duration(track), in: tracks)
            }
            sections.append(CPListSection(items: rows, header: album.parentTitle, sectionIndexTitle: nil))
        }
        let list = CPListTemplate(title: album.title, sections: sections)
        list.emptyViewTitleVariants = [offline ? "Nothing here is downloaded." : "Nothing to play."]
        push(list)
    }

    /// The artist's albums by release date under Mix Albums and Shuffle,
    /// the artist page's two hero cards.
    private func showArtist(ratingKey: String, title: String) async {
        guard let library = model.library, let section = model.selectedSection else { return }
        guard let albums = try? await library.albums(forArtist: ratingKey, inSection: section.key) else { return }
        // The car has no dimmed tile, so a vetoed album is left out of the
        // artist's list rather than shown; the tracks are filtered too.
        let hidden = model.roster.hidden
        let shown = albums.filter { !hidden.hides($0, within: .artist) }
        let pick = MixPick.artist(ratingKey: ratingKey, title: title, thumb: artists.first { $0.ratingKey == ratingKey }?.thumb)
        var sections: [CPListSection] = []
        if !shown.isEmpty, !hidden.artists.contains(ratingKey) {
            sections.append(CPListSection(items: [
                actionItem("Mix Albums", symbol: "square.stack") { [weak self] in
                    guard let self else { return }
                    self.play(await self.tracks(ofArtist: ratingKey), as: .mixAlbums, of: [pick])
                },
                actionItem("Shuffle", symbol: "shuffle") { [weak self] in
                    guard let self else { return }
                    self.play(await self.tracks(ofArtist: ratingKey), as: .shuffle, of: [pick])
                },
            ]))
            sections.append(CPListSection(items: AlbumView.artist.sorted(shown).map(albumItem)))
        }
        let list = CPListTemplate(title: title, sections: sections)
        list.emptyViewTitleVariants = ["No albums"]
        push(list)
    }

    /// The playlist's tracks under Play and Shuffle, every veto dropped.
    private func showPlaylist(_ playlist: PlexPlaylist) async {
        let tracks = await tracks(of: playlist)
        let pick = MixPick(playlist: playlist)
        var sections: [CPListSection] = []
        if !tracks.isEmpty {
            sections.append(CPListSection(items: [
                actionItem("Play", symbol: "play.fill") { [weak self] in self?.play(tracks, as: .play, of: [pick]) },
                actionItem("Shuffle", symbol: "shuffle") { [weak self] in self?.play(tracks, as: .shuffle, of: [pick]) },
            ]))
            let rows = tracks.prefix(Int(CPListTemplate.maximumItemCount) - 2).map { track in
                trackItem(track, detail: track.trackArtist ?? track.grandparentTitle, in: tracks)
            }
            sections.append(CPListSection(items: rows))
        }
        let list = CPListTemplate(title: playlist.title, sections: sections)
        list.emptyViewTitleVariants = [offline ? "Nothing here is downloaded." : "Nothing to play."]
        push(list)
    }

    /// What follows the current track. A tap jumps the queue there and
    /// returns to Now Playing.
    private func showUpNext() {
        let entries = Array(player.upcoming.prefix(Int(CPListTemplate.maximumItemCount)))
        let items = entries.map { entry in
            let item = CPListItem(text: entry.item.title, detailText: entry.item.grandparentTitle)
            item.handler = { [weak self] _, completion in
                self?.player.jump(to: entry)
                self?.showNowPlaying()
                completion()
            }
            loadArtwork(entry.item.thumb, into: item)
            return item
        }
        let list = CPListTemplate(title: "Up Next", sections: items.isEmpty ? [] : [CPListSection(items: items)])
        list.emptyViewTitleVariants = ["Nothing up next"]
        push(list)
    }

    private func push(_ template: CPTemplate) {
        interface.pushTemplate(template, animated: true, completion: nil)
    }

    private func showNowPlaying() {
        if Self.drawsNowPlaying {
            showPlayingPage()
        } else {
            show(CPNowPlayingTemplate.shared)
        }
    }

    // MARK: - SPIKE: a Now Playing page we draw

    /// SPIKE (COL-117): whether Now Playing in the car is a list of ours
    /// and not the system's template. The system's template settles on
    /// one of the app's two players and reads the other engine's tracks
    /// as paused, or restarts the last Apple Music song. This page is
    /// drawn from `AudioPlayer`, so it is right for either engine: the
    /// cover, the names and play/pause in a details header (iOS 26.4),
    /// Up Next as the rows. A fallback, not the fix: the bar's own Now
    /// Playing button still opens the system's template, and nothing here
    /// has been seen on a car's screen.
    static var drawsNowPlaying: Bool {
        get { UserDefaults.standard.bool(forKey: "amSpike.carPage") }
        set { UserDefaults.standard.set(newValue, forKey: "amSpike.carPage") }
    }

    private func showPlayingPage() {
        if playingPage == nil {
            let page = CPListTemplate(title: "Now Playing", listHeader: nil, sections: [], assistantCellConfiguration: nil)
            page.emptyViewTitleVariants = ["Nothing up next"]
            playingPage = page
            followPlayingPage()
        }
        refreshPlayingPage()
        if let playingPage { show(playingPage) }
    }

    /// The header and the rows, from the player as it is now.
    private func refreshPlayingPage() {
        guard let page = playingPage else { return }
        guard let track = player.currentTrack else {
            page.listHeader = nil
            page.updateSections([])
            return
        }
        let header = playingHeader ?? makePlayingHeader()
        playingHeader = header
        header.title = track.title
        header.subtitle = [track.grandparentTitle, track.parentTitle].compactMap { $0 }.joined(separator: " · ")
        refreshPlayingClock()
        if playingArt?.thumb != track.thumb {
            let placeholder = glyphTile("music.note", color: .mix)
            playingArt = (track.thumb, placeholder)
            header.thumbnail = CPThumbnailImage(image: placeholder)
            loadPlayingArt(track.thumb)
        }
        if page.listHeader !== header { page.listHeader = header }

        let entries = Array(player.upcoming.prefix(Int(CPListTemplate.maximumItemCount)))
        let items = entries.map { entry in
            let item = CPListItem(text: entry.item.title, detailText: entry.item.grandparentTitle)
            item.handler = { [weak self] _, completion in
                self?.player.jump(to: entry)
                completion()
            }
            loadArtwork(entry.item.thumb, into: item)
            return item
        }
        page.updateSections(items.isEmpty ? [] : [CPListSection(items: items, header: "Up Next", sectionIndexTitle: nil)])
    }

    /// Play/pause, the position and the length. Written on every change
    /// and every few seconds of play: whether the header counts on by
    /// itself between writes has not been seen.
    private func refreshPlayingClock() {
        playingHeader?.playbackConfiguration = CPPlaybackConfiguration(
            preferredPresentation: .none,
            playbackAction: player.isPlaying ? .pause : .play,
            elapsedTime: CMTime(seconds: player.currentTime, preferredTimescale: 600),
            duration: CMTime(seconds: max(player.duration, 0), preferredTimescale: 600)
        )
    }

    /// The first button is the one the playback configuration redraws as
    /// play/pause; a press still comes to its handler.
    private func makePlayingHeader() -> CPListTemplateDetailsHeader {
        func button(_ symbol: String, _ action: @escaping @MainActor (AudioPlayer) -> Void) -> CPButton {
            CPButton(image: UIImage(systemName: symbol) ?? UIImage()) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    action(self.player)
                }
            }
        }
        let buttons = [
            button("playpause.fill") { $0.togglePlayPause() },
            button("backward.end.fill") { $0.previous() },
            button("forward.end.fill") { $0.next() },
        ]
        let header = CPListTemplateDetailsHeader(
            thumbnail: CPThumbnailImage(image: glyphTile("music.note", color: .mix)),
            title: nil,
            subtitle: nil,
            actionButtons: Array(buttons.prefix(CPListTemplateDetailsHeader.maximumActionButtonCount))
        )
        header.wantsAdaptiveBackgroundStyle = true
        return header
    }

    private func loadPlayingArt(_ thumb: String?) {
        guard let library = model.library, let url = library.artworkURL(thumb, size: 900) else { return }
        Task { @MainActor [weak self] in
            guard let image = await ImageLoader.shared.image(for: url) else { return }
            // The queue moved on while the cover was loading.
            guard let self, self.playingArt?.thumb == thumb else { return }
            self.playingArt = (thumb, image)
            self.playingHeader?.thumbnail = CPThumbnailImage(image: image)
        }
    }

    /// Redraws the page when the track, the transport or the queue
    /// changes, and keeps its clock while it is on screen.
    private func followPlayingPage() {
        let player = player
        observers.append(Task { @MainActor [weak self] in
            let changes = Observations {
                (track: player.currentTrack?.id, playing: player.isPlaying, running: player.playerIsRunning, upcoming: player.upcoming.count)
            }
            for await _ in changes {
                guard let self else { return }
                self.refreshPlayingPage()
            }
        })
        observers.append(Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                guard self.player.isPlaying, let page = self.playingPage,
                      self.interface.templates.contains(where: { $0 === page })
                else { continue }
                self.refreshPlayingClock()
            }
        })
    }

    /// Now Playing and the favorites are one template each: pushing one
    /// twice is an error, so an instance already in the stack is popped
    /// back to instead.
    private func show(_ template: CPTemplate) {
        if interface.templates.contains(where: { $0 === template }) {
            interface.pop(to: template, animated: true, completion: nil)
        } else {
            push(template)
        }
    }

    // MARK: - Rows

    private func albumItem(_ album: PlexAlbum) -> CPListItem {
        let item = CPListItem(text: album.title, detailText: album.parentTitle)
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                await self?.showAlbum(album)
                completion()
            }
        }
        loadArtwork(album.thumb, into: item)
        return item
    }

    /// A mix plays where it stands, in the style it was pinned or last
    /// played in, which its name starts with as on the widgets: there is
    /// no chevron because there is nothing to open. `userInfo` carries
    /// its key so `markPlaying` can find the row later.
    private func mixItem(_ mix: RecentMixItem, hidden: VetoSet) -> CPListItem {
        let item = CPListItem(text: "\(mix.style.verb) \(mix.name)", detailText: detail(of: mix, hidden: hidden))
        item.userInfo = MixRow(key: mix.key)
        item.playingIndicatorLocation = .trailing
        item.isPlaying = model.isPlaying(mix: mix.key, player: player)
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                await self?.play(mix)
                completion()
            }
        }
        loadArtwork(for: mix.picks, into: item)
        return item
    }

    /// The favorites at the head of Playlists, which open their own list.
    private func favoritesItem(count: Int) -> CPListItem {
        let item = CPListItem(text: "Favorites", detailText: PlexPlaylist.trackCount(count))
        item.accessoryType = .disclosureIndicator
        item.setImage(glyphTile("heart.fill", color: .heart))
        item.handler = { [weak self] _, completion in
            guard let self else { return completion() }
            self.show(self.favoritesList)
            completion()
        }
        return item
    }

    private func playlistItem(_ playlist: PlexPlaylist) -> CPListItem {
        let item = CPListItem(text: playlist.title, detailText: playlist.subtitle)
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                await self?.showPlaylist(playlist)
                completion()
            }
        }
        loadArtwork(playlist.composite, into: item)
        return item
    }

    private func artistItem(_ artist: PlexArtist) -> CPListItem {
        let item = CPListItem(text: artist.title, detailText: nil)
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                await self?.showArtist(ratingKey: artist.ratingKey, title: artist.title)
                completion()
            }
        }
        loadArtwork(artist.thumb, into: item)
        return item
    }

    /// A track row plays its list from that row. `userInfo` carries the
    /// rating key so `markPlaying` can find the row later.
    private func trackItem(_ track: PlexTrack, detail: String?, in list: [PlexTrack]) -> CPListItem {
        let item = CPListItem(text: track.title, detailText: detail)
        item.userInfo = track.ratingKey
        item.playingIndicatorLocation = .trailing
        item.isPlaying = player.currentTrack?.ratingKey == track.ratingKey
        item.handler = { [weak self] _, completion in
            self?.play(list, from: track)
            completion()
        }
        return item
    }

    /// A Play/Shuffle-style row with a symbol. The spinner runs until the
    /// action, which may fetch, is done.
    private func actionItem(_ title: String, symbol: String, action: @escaping @MainActor () async -> Void) -> CPListItem {
        let item = CPListItem(text: title, detailText: nil, image: UIImage(systemName: symbol))
        item.handler = { _, completion in
            Task { @MainActor in
                await action()
                completion()
            }
        }
        return item
    }

    private static func duration(_ track: PlexTrack) -> String? {
        track.durationSeconds.map { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) }
    }

    /// Follows the queue so the row of the playing track shows the
    /// indicator on every list in the stack, and loses it when the queue
    /// moves on.
    private func followPlayer() {
        let player = player
        observers.append(Task { @MainActor [weak self] in
            for await key in Observations({ player.currentTrack?.ratingKey }) {
                guard let self else { return }
                self.markPlaying(key)
            }
        })
    }

    private func markPlaying(_ key: String?) {
        // The favorites are kept filled whether or not they are up.
        var templates: [CPTemplate] = interface.templates + [favoritesList]
        if let tabBar { templates += tabBar.templates }
        for case let list as CPListTemplate in templates {
            for section in list.sections {
                for case let item as CPListItem in section.items {
                    if let rowKey = item.userInfo as? String {
                        item.isPlaying = rowKey == key
                    } else if let mix = item.userInfo as? MixRow {
                        item.isPlaying = model.isPlaying(mix: mix.key, player: player)
                    }
                }
            }
        }
    }

    // MARK: - Artwork

    /// Same URL the grids use, so this is normally a cache hit, drawn into
    /// the car's row size at the car's scale rather than handed over at
    /// 400px for the head unit to shrink.
    private func loadArtwork(_ thumb: String?, into item: CPListItem) {
        guard let library = model.library, let url = library.artworkURL(thumb) else { return }
        let size = CPListItem.maximumImageSize
        let scale = interface.carTraitCollection.displayScale
        Task { @MainActor [weak item] in
            guard let image = await ImageLoader.shared.image(for: url) else { return }
            let fitted = await Task.detached(priority: .userInitiated) {
                UIImage.tiled([image], in: size, scale: scale)
            }.value
            item?.setImage(fitted)
        }
    }

    /// A mix's art: its one pick's own cover, the favorites' heart, or up
    /// to four of the picks' covers tiled into the row's square, where
    /// the card on the phone lays them side by side. The mixer's glyph
    /// stands in until the covers load, and for a mix with none.
    private func loadArtwork(for picks: [MixPick], into item: CPListItem) {
        if picks == [.favorites] { return item.setImage(glyphTile("heart.fill", color: .heart)) }
        if picks.count == 1 { return loadArtwork(picks[0].thumb, into: item) }
        item.setImage(glyphTile("square.stack", color: .mix))
        guard let library = model.library, !picks.isEmpty else { return }
        let size = CPListItem.maximumImageSize
        let scale = interface.carTraitCollection.displayScale
        let shown = picks.prefix(4).map { pick in (favorites: pick.kind == .favorites, url: library.artworkURL(pick.thumb)) }
        let heart = shown.contains { $0.favorites } ? glyphTile("heart.fill", color: .heart) : nil
        Task { @MainActor [weak item] in
            var covers: [UIImage] = []
            for pick in shown {
                if pick.favorites {
                    if let heart { covers.append(heart) }
                } else if let url = pick.url, let image = await ImageLoader.shared.image(for: url) {
                    covers.append(image)
                }
            }
            guard !covers.isEmpty else { return }
            let tiled = await Task.detached(priority: .userInitiated) {
                UIImage.tiled(covers, in: size, scale: scale)
            }.value
            item?.setImage(tiled)
        }
    }

    /// Art for what the server has no picture of: a glyph in its accent
    /// on a wash of the same, as `FavoritesArt` draws the heart on the
    /// phone, in the colors of the car's appearance.
    private func glyphTile(_ symbol: String, color: Color) -> UIImage {
        let traits = interface.carTraitCollection
        let size = CPListItem.maximumImageSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = traits.displayScale
        let ground = UIColor(Color.parchmentTop).resolvedColor(with: traits)
        let ink = UIColor(color).resolvedColor(with: traits)
        let glyph = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: size.width * 0.4, weight: .semibold)
        )?.withTintColor(ink, renderingMode: .alwaysOriginal)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let square = CGRect(origin: .zero, size: size)
            ground.setFill()
            context.fill(square)
            ink.withAlphaComponent(0.16).setFill()
            context.fill(square, blendMode: .normal)
            guard let glyph else { return }
            glyph.draw(at: CGPoint(x: square.midX - glyph.size.width / 2, y: square.midY - glyph.size.height / 2))
        }
    }

    // MARK: - Playback

    private var offline: Bool { model.library.map { !$0.isConnected } ?? false }

    /// Only a track that plays right now enters the queue: with no
    /// server, the ones with a file.
    private func playable(_ tracks: [PlexTrack]) -> [PlexTrack] {
        tracks.filter(model.downloads.canPlay)
    }

    /// The whole list from the top, or from one of its tracks, then Now
    /// Playing. Nothing to play is an alert, never silence, and false.
    @discardableResult
    private func play(_ tracks: [PlexTrack], from track: PlexTrack? = nil, orSay nothing: String? = nil) -> Bool {
        guard let library = model.library else { return false }
        let tracks = playable(tracks)
        guard !tracks.isEmpty else {
            nothingToPlay(nothing)
            return false
        }
        let start = track.flatMap { track in tracks.firstIndex { $0.id == track.id } } ?? 0
        player.play(tracks, startingAt: start, library: library)
        showNowPlaying()
        return true
    }

    /// A whole collection in one of the styles (every shuffle is the
    /// spread shuffle, Mix Albums whole albums in shuffled order),
    /// recorded as a recent mix the way its page on the phone records
    /// it: what was put on in the car is there to play again, on the
    /// Mixes tab and on the phone.
    private func play(_ tracks: [PlexTrack], as style: PlayStyle, of picks: [MixPick], orSay nothing: String? = nil) {
        guard play(style.ordered(tracks), orSay: nothing) else { return }
        model.recordMix(picks, style: style, player: player)
    }

    /// A mix as its card on the phone plays it: fetched fresh, since
    /// hearts and playlists change, and minus every veto, since a mix is
    /// a mixed bag.
    private func play(_ mix: RecentMixItem) async {
        let fetched = await model.tracks(of: mix.picks)
        let hidden = model.roster.hidden
        let unhearted = fetched.isEmpty && mix.picks == [.favorites] && !offline
        play(
            fetched.filter { !hidden.hides($0) }, as: mix.style, of: mix.picks,
            orSay: unhearted ? "No favorites yet. Heart a track on your iPhone." : nil
        )
    }

    private func nothingToPlay(_ message: String? = nil) {
        let alert = CPAlertTemplate(
            titleVariants: [message ?? (offline ? "Nothing here is downloaded." : "Nothing to play.")],
            actions: [CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in
                self?.interface.dismissTemplate(animated: true, completion: nil)
            }]
        )
        interface.presentTemplate(alert, animated: true, completion: nil)
    }

    /// Every track of an album, minus the tracks the active listeners
    /// veto on their own.
    private func tracks(of album: PlexAlbum) async -> [PlexTrack] {
        guard let library = model.library,
              let tracks = try? await library.tracks(inAlbum: album.ratingKey) else { return [] }
        let hidden = model.roster.hidden
        return tracks.filter { !hidden.hides($0, within: .album) }
    }

    /// Every track of a playlist, minus whatever the active listeners
    /// veto by any means: the playlist is a mixed bag, so every veto
    /// applies.
    private func tracks(of playlist: PlexPlaylist) async -> [PlexTrack] {
        guard let library = model.library,
              let items = try? await library.items(inPlaylist: playlist.ratingKey) else { return [] }
        let hidden = model.roster.hidden
        return items.map(\.track).filter { !hidden.hides($0) }
    }

    /// Every track of an artist, minus their vetoed albums and tracks.
    private func tracks(ofArtist key: String) async -> [PlexTrack] {
        guard let library = model.library, let section = model.selectedSection,
              let tracks = try? await library.tracks(forArtist: key, inSection: section.key) else { return [] }
        let hidden = model.roster.hidden
        return tracks.filter { !hidden.hides($0, within: .artist) }
    }

    // MARK: - Now Playing

    /// Shuffle and repeat buttons drive the remote-command center, which
    /// the player already answers; Up Next and the artist button come here.
    private func configureNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.add(self)
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.isAlbumArtistButtonEnabled = true
        nowPlaying.updateNowPlayingButtons([CPNowPlayingShuffleButton(), CPNowPlayingRepeatButton()])
    }

    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in self.showUpNext() }
    }

    nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in
            guard let track = self.player.currentTrack,
                  let key = track.grandparentRatingKey, let title = track.grandparentTitle
            else { return }
            await self.showArtist(ratingKey: key, title: title)
        }
    }
}

private extension UIImage {
    /// Up to four images in `size` points at `scale`, each aspect-filled
    /// into its slot and cropped at the centre: one fills the square
    /// (covers are square, so that is a resize), two take a half each,
    /// three a half and two quarters, four a quarter each.
    static func tiled(_ images: [UIImage], in size: CGSize, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let half = CGSize(width: size.width / 2, height: size.height / 2)
        func slot(_ column: Int, _ row: Int, tall: Bool = false) -> CGRect {
            CGRect(x: CGFloat(column) * half.width, y: CGFloat(row) * half.height,
                   width: half.width, height: tall ? size.height : half.height)
        }
        let slots: [CGRect]
        switch images.count {
        case ...1: slots = [CGRect(origin: .zero, size: size)]
        case 2: slots = [slot(0, 0, tall: true), slot(1, 0, tall: true)]
        case 3: slots = [slot(0, 0, tall: true), slot(1, 0), slot(1, 1)]
        default: slots = [slot(0, 0), slot(1, 0), slot(0, 1), slot(1, 1)]
        }
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            for (image, slot) in zip(images, slots) {
                let ratio = max(slot.width / image.size.width, slot.height / image.size.height)
                let drawn = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
                context.cgContext.saveGState()
                context.cgContext.clip(to: slot)
                image.draw(in: CGRect(x: slot.midX - drawn.width / 2, y: slot.midY - drawn.height / 2,
                                      width: drawn.width, height: drawn.height))
                context.cgContext.restoreGState()
            }
        }
    }
}
