import PlexKit
import SwiftUI

/// Browse root: every album in the library, or every artist, sorted,
/// grouped and laid out however the arrange button last left it. The
/// floating search pill opens the search page over it.
struct MusicView: View {
    let model: AppModel
    let section: PlexSection
    /// The albums and artists, loaded here and shared with the search page.
    let catalog: LibraryCatalog
    @Binding var path: NavigationPath
    @Environment(AudioPlayer.self) private var player

    private var albums: [PlexAlbum] { catalog.albums }
    /// Every artist in the section, for the Artists subject: the portraits
    /// and the artists' own play dates, which the albums don't carry.
    private var libraryArtists: [PlexArtist] { catalog.artists }
    /// Scored once when the plays land; `.none` before then or when the
    /// request fails, which leaves On Rotation on the server's play counts.
    private var rotation: Rotation { catalog.rotation }
    private var loaded: Bool { catalog.loaded }
    /// Fetched with the albums so the favorites shortcut can say how many
    /// tracks it would play; nil until the request lands.
    private var favorites: [PlexTrack]? { catalog.favorites }
    /// The tracks of every playlist a shortcut plays, keyed by the
    /// playlist, so the card can count what the listeners leave and
    /// stay off the screen when that is nothing. Fetched beside the
    /// albums and again when the shortcuts change.
    @State private var playlistTracks: [String: [PlexTrack]] = [:]
    @State private var showingListeners = false
    @State private var showingSettings = false
    /// The hidden picker the strip's AirPlay item taps.
    @State private var routePicker = RoutePickerHandle()
    @Environment(NowPlayingPresentation.self) private var nowPlaying
    @Environment(LibraryNavigator.self) private var navigator
    @Environment(MixDraft.self) private var draft
    @AppStorage("albumView") private var view: AlbumView = .mostPlayed
    @AppStorage("albumDownloadedOnly") private var wantsDownloadedOnly = false
    /// The filter is part of downloads: with the full app locked the
    /// page shows the whole library whatever was chosen, and the chip's
    /// tap raises the offer.
    private var downloadedOnly: Bool { wantsDownloadedOnly && !model.downloads.locked }
    @AppStorage("browseSubject") private var subject: BrowseSubject = .albums
    @AppStorage("browseLayout") private var layout: BrowseLayout = .grid

    /// Off the runtime rather than the environment, like the offer's hosts.
    private var purchases: Purchases { AppRuntime.shared.purchases }

    /// Nothing answers: tiles with no file dim. A search still out is
    /// not offline; the banner says so once it has run a while.
    private var offline: Bool { model.connection == .unreachable }
    private var connected: Bool { model.isConnected }
    /// The first row when the server is away, slow to be found, or slow
    /// to answer a page; nothing when it answers.
    private var bannerMode: OfflineBanner.Mode? {
        if offline { return .offline }
        if model.searchingSlow { return .searching }
        if connected, model.slowConnection { return .slow }
        return nil
    }
    private var hidden: VetoSet { model.roster.hidden }
    /// Filtered before the pure grouping and search, so those stay pure.
    /// Anything with a file to play, so an album still downloading shows.
    private var browsable: [PlexAlbum] {
        downloadedOnly ? albums.filter { model.downloads.hasDownloads($0) } : albums
    }
    /// What the grids are made from. Reading it is what registers the
    /// body's observation of each input, so a redraw served from `memo`
    /// still comes when any of them changes; the download generation
    /// counts only under Downloaded only, the one time it filters.
    private var browseInputs: BrowseInputs {
        BrowseInputs(catalog: catalog.revision, view: view, hidden: hidden,
                     downloads: downloadedOnly ? model.downloads.generation : nil)
    }
    /// Sorted and grouped once per change of `browseInputs`, not on every
    /// redraw: the root redraws on every frame of a window resize, every
    /// connection flip and every mix played, and grouping a few thousand
    /// albums is a frame or more each time.
    @State private var memo = ViewMemo()
    private var groups: [AlbumGroup] {
        memo("albums", key: browseInputs) {
            AlbumBrowse.groups(browsable, view: view, hiding: hidden, rotation: rotation)
        }
    }
    /// The Artists subject's list. Under Downloaded only, the artists with
    /// a downloaded album, read off the album list rather than rolling up
    /// every artist's state.
    private var browsableArtists: [PlexArtist] {
        guard downloadedOnly else { return libraryArtists }
        let downloaded = Set(browsable.map(\.artistKey))
        return libraryArtists.filter { downloaded.contains($0.ratingKey) }
    }
    private var artistGroups: [ArtistGroup] {
        memo("artists", key: browseInputs) {
            AlbumBrowse.groups(browsableArtists, view: view, hiding: hidden, rotation: rotation)
        }
    }
    /// How many albums an artist has in the section, for the line under
    /// their name.
    private func albumTotal(_ artistKey: String) -> Int? {
        catalog.albumsByArtistKey[artistKey]?.count
    }
    /// Every artist in the library, for the listeners sheet.
    private var artists: [AlbumGroup] { catalog.byArtist }
    /// The Playlists subject's list, the model's, in the view's order.
    /// Under Downloaded only, the playlists with a saved item on disk,
    /// which leaves out any never opened.
    private var playlists: [PlexPlaylist] {
        let all = model.playlists
        return view.sorted(downloadedOnly ? all.filter { model.downloads.hasDownloads($0) } : all)
    }
    /// Counted over this section's albums, so a veto from another
    /// section doesn't count here. Browsing artists, only the artists;
    /// playlists are not veto targets, so nothing there.
    private var hiddenCount: HiddenCount {
        switch subject {
        case .albums: .over(albums, hidden: hidden)
        case .artists: HiddenCount(artists: libraryArtists.filter { hidden.artists.contains($0.ratingKey) }.count)
        case .playlists: HiddenCount()
        }
    }
    /// Whether the browser has nothing to show under the filter.
    private var filteredOut: Bool {
        switch subject {
        case .albums: groups.isEmpty
        case .artists: artistGroups.isEmpty
        case .playlists: playlists.isEmpty && !showsFavorites
        }
    }
    private var columns: [GridItem] {
        BrowseTile.columns(forWidth: width)
    }

    /// Tiles push onto the path by hand: a NavigationLink in a List row makes
    /// the whole row a link too, so one tap pushed two albums and back landed
    /// on the wrong one.
    @ViewBuilder private func albumItems(_ albums: [PlexAlbum], showArtist: Bool) -> some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(albums) { album in
                    Button { path.append(album) } label: {
                        AlbumTile(model: model, album: album, showArtist: showArtist)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { AlbumMenu(model: model, album: album) }
                }
            }
        case .list:
            BrowseList(items: albums) { album in
                AlbumRow(model: model, album: album, showArtist: showArtist) { path.append(album) } menu: {
                    AlbumMenu(model: model, album: album)
                }
            }
        }
    }

    @ViewBuilder private func artistItems(_ artists: [PlexArtist]) -> some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(artists) { artist in
                    Button { path.append(ArtistRoute(ratingKey: artist.ratingKey, title: artist.title)) } label: {
                        ArtistTile(model: model, artist: artist, subtitle: Self.albumCount(albumTotal(artist.ratingKey)))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { ArtistMenu(model: model, ratingKey: artist.ratingKey, title: artist.title) }
                }
            }
        case .list:
            BrowseList(items: artists) { artist in
                ArtistRow(model: model, artist: artist, subtitle: Self.albumCount(albumTotal(artist.ratingKey))) {
                    path.append(ArtistRoute(ratingKey: artist.ratingKey, title: artist.title))
                } menu: {
                    ArtistMenu(model: model, ratingKey: artist.ratingKey, title: artist.title)
                }
            }
        }
    }

    /// "12 albums"; nil for an artist with none in the section.
    private static func albumCount(_ count: Int?) -> String? {
        count.map { "\($0) album\($0 == 1 ? "" : "s")" }
    }

    /// The favorites lead the playlists.
    private var showsFavorites: Bool {
        !downloadedOnly || model.isFavoritesPinned
    }

    @ViewBuilder private func playlistItems(_ playlists: [PlexPlaylist]) -> some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                // Online only, like every playlist write.
                if connected {
                    Button { navigator.composing = [] } label: { NewPlaylistTile() }
                        .buttonStyle(.plain)
                }
                if showsFavorites {
                    Button { path.append(FavoritesRoute()) } label: {
                        FavoritesTile(count: favorites?.count, download: model.downloads.favoritesState)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { FavoritesMenu(model: model) }
                }
                ForEach(playlists) { playlist in
                    Button { path.append(playlist) } label: {
                        PlaylistTile(model: model, playlist: playlist)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { PlaylistMenu(model: model, playlist: playlist) }
                }
            }
        case .list:
            // One stack, so the section's padding is the list's and not
            // each row's and rule's.
            VStack(spacing: 0) {
                if connected {
                    NewPlaylistRow { navigator.composing = [] }
                    Rectangle()
                        .fill(Color.divider)
                        .frame(height: 1)
                        .padding(.leading, BrowseRow<EmptyView, EmptyView>.artSize + 12)
                }
                if showsFavorites {
                    FavoritesRow(count: favorites?.count, download: model.downloads.favoritesState) { path.append(FavoritesRoute()) }
                        .rowContextMenu { FavoritesMenu(model: model) }
                    Rectangle()
                        .fill(Color.divider)
                        .frame(height: 1)
                        .padding(.leading, BrowseRow<EmptyView, EmptyView>.artSize + 12)
                }
                BrowseList(items: playlists) { playlist in
                    PlaylistRow(model: model, playlist: playlist) { path.append(playlist) } menu: {
                        PlaylistMenu(model: model, playlist: playlist)
                    }
                }
            }
        }
    }

    /// The group headings and their items, either subject. Under the
    /// Artists view an album heading is the artist, and opens their page.
    @ViewBuilder private var sections: some View {
        switch subject {
        case .albums:
            ForEach(groups) { group in
                Section {
                    albumItems(group.albums, showArtist: view != .artist)
                        .padding(.init(top: group.name.isEmpty ? 14 : 2, leading: Self.margin, bottom: 0, trailing: Self.margin))
                } header: {
                    if !group.name.isEmpty {
                        if view == .artist, let key = group.albums.first?.parentRatingKey {
                            Button { path.append(ArtistRoute(ratingKey: key, title: group.name)) } label: {
                                AlbumGroupHeader(group: group)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open \(group.name)")
                            .contextMenu { ArtistMenu(model: model, ratingKey: key, title: group.name) }
                            .padding(.leading, Self.margin)
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                        } else {
                            AlbumGroupHeader(group: group)
                                .padding(.leading, Self.margin)
                                .padding(.top, 14)
                                .padding(.bottom, 6)
                        }
                    }
                }
            }
        case .artists:
            ForEach(artistGroups) { group in
                Section {
                    artistItems(group.artists)
                        .padding(.init(top: group.name.isEmpty ? 14 : 2, leading: Self.margin, bottom: 0, trailing: Self.margin))
                } header: {
                    if !group.name.isEmpty {
                        AlbumGroupHeader(name: group.name)
                            .padding(.leading, Self.margin)
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                    }
                }
            }
        case .playlists:
            // One nameless section: every sort over playlists is flat.
            playlistItems(playlists)
                .padding(.init(top: 14, leading: Self.margin, bottom: 0, trailing: Self.margin))
        }
    }

    /// The band of mixes ends at the grid's edge on the Duo, closed or
    /// open, in every pose: short of a vertical strip, and alike without
    /// one so the band doesn't change shape as the device turns.
    private var stripBand: Bool { navigator.hasVerticalBar || navigator.hasFold }
    /// Matches the nav bar's large title and the bottom pills.
    private static let margin: CGFloat = 16
    /// The screen's width, for the hero cards' layout and the tile floor.
    @State private var width: CGFloat = 0

    @State private var scrollPosition = ScrollPosition()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Who is listening, and the download filter, under the
                // title: they decide the mixes as well as the grid.
                VStack(alignment: .leading, spacing: 0) {
                    // The trial's countdown, or the way to the offer,
                    // right under the title; nothing once unlocked, and
                    // only its ring in the bar once closed.
                    TrialBanner(margin: Self.margin)
                    ListenerChips(model: model, artists: artists, downloadedOnly: $wantsDownloadedOnly)
                        .padding(.bottom, 8)
                    if let mode = bannerMode {
                        OfflineBanner(mode: mode) {
                            Task { await model.reconnect(force: true) }
                        }
                        .padding(.init(top: 8, leading: Self.margin, bottom: 4, trailing: Self.margin))
                    }
                    // The mixes: the mixer's button, the pinned ones, then
                    // what was played here, a row that scrolls.
                    let mixes = RecentMixItem.all(model, pinned: visibleShortcuts).filter { $0.picks.isEmpty || !$0.picks.allSatisfy(isHidden) }
                    // On a band the width of the screen, so the white cards
                    // stand off the ground and the browser starts below it.
                    // Beside a vertical strip the band stops at the grid's
                    // edge instead, its trailing corners rounded, and the
                    // cards are cut off there, so the strip keeps a lane of
                    // its own and the row still shows it scrolls.
                    MixesRow(model: model, items: mixes, margin: Self.margin, open: open)
                        .padding(.vertical, 18)
                        .frame(maxWidth: .infinity)
                        .mixBand(endsAt: stripBand ? Self.margin : nil, on: navigator.verticalBarEdge ?? .trailing,
                                 underColumn: nowPlaying.isColumn)
                        .padding(.top, 8)
                }
                // The browser starts here: the chips with the arrange
                // button, then the hidden-artist line when any are.
                // The listeners and the download filter are in the top bar;
                // what they leave is said here, beside the arrange chips.
                HStack {
                    HiddenLine(model: model, count: hiddenCount, downloadedOnly: downloadedOnly)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    ArrangeChip(view: $view, layout: $layout, scope: subject.scope, subject: $subject,
                                subjects: BrowseSubject.allCases)
                }
                .padding(.init(top: 16, leading: Self.margin, bottom: 6, trailing: Self.margin))
                // In the stack rather than an overlay, so it sits under the
                // cards and the controls instead of over them.
                if loaded, albums.isEmpty {
                    ContentUnavailableView("No albums", systemImage: "square.stack")
                        .frame(maxWidth: .infinity)
                        .padding(.init(top: 32, leading: Self.margin, bottom: 0, trailing: Self.margin))
                } else if loaded, filteredOut, downloadedOnly {
                    ContentUnavailableView("No downloads", systemImage: "arrow.down.circle",
                                           description: Text("Turn off Downloaded only to see the whole library."))
                        .frame(maxWidth: .infinity)
                        .padding(.init(top: 32, leading: Self.margin, bottom: 0, trailing: Self.margin))
                } else if loaded, subject == .playlists, model.playlists.isEmpty, !showsFavorites {
                    ContentUnavailableView {
                        Label("No playlists", systemImage: "music.note.list")
                    } description: {
                        Text("Make one from any track, album or artist's menu.")
                    } actions: {
                        if connected {
                            Button("New Playlist") { navigator.composing = [] }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.init(top: 32, leading: Self.margin, bottom: 0, trailing: Self.margin))
                }
                sections
            }
        }
        .parchment()
        .scrollPosition($scrollPosition)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
            layoutLog.notice("root width \(Int(new))")
            width = new
        }
        // Explicit so every screen fades the same way. `.hard` kept the
        // collapsed title crisper over artwork, but on iOS 27 it paints its
        // backdrop at rest too, leaving a line under the large title.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollDismissesKeyboard(.immediately)
        // Room to scroll the last row clear of the floating bottom pills.
        .contentMargins(.bottom, 84, for: .scrollContent)
        .overlay {
            if !loaded { LoadingPlaceholder(model: model) }
        }
        .navigationTitle("Infinite Disc Changer")
        // Beside the Now Playing column the bar's large title sits flush
        // on the divider with no margin; the inline title is centred.
        .navigationBarTitleDisplayMode(nowPlaying.isColumn ? .inline : .automatic)
        .toolbar {
            // With the strip down the left edge (the Duo split, the app on
            // the left) the bar's large title sits flush on the strip
            // with no margin, as it does on the Now Playing column, while
            // the page's content keeps its own; drawn by hand there, it
            // is padded in line with the content.
            if navigator.verticalBarEdge == .leading, !nowPlaying.isColumn {
                ToolbarItem(placement: .largeTitle) {
                    Text("Infinite Disc Changer")
                        .font(.largeTitle.bold())
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.leading, Self.margin)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // A closed trial banner's ring, ahead of Settings.
            TrialChipItem(purchases: purchases, access: purchases.access.settled(), shown: purchases.bannerHidden)
            // Under a vertical strip the strip stacks it at its head.
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showingSettings = true }
            }
            // AirPlay under it there, a button of its own.
            StripAirPlayItem(picker: routePicker, shown: navigator.hasVerticalBar, leading: false)
        }
        .hostsRoutePicker(routePicker, when: navigator.hasVerticalBar)
        // Keyed on the revision: a list landing from the server, or a
        // library switch, reads again from the saved copies.
        .task(id: model.libraryRevision) {
            await load()
            #if DEBUG
            // As a tap on the chips' plus would: locked, the offer.
            if ProcessInfo.processInfo.environment["CTUNES_DEV_LISTENERS_SHEET"] != nil,
               model.permitted(.listeners) {
                showingListeners = true
            }
            if ProcessInfo.processInfo.environment["CTUNES_DEV_SETTINGS"] != nil {
                showingSettings = true
            }
            if let y = ProcessInfo.processInfo.environment["CTUNES_DEV_SCROLL"].flatMap(Double.init) {
                // Let the grid lay out, then scroll so the collapsed
                // title sits over artwork.
                try? await Task.sleep(for: .seconds(1))
                scrollPosition.scrollTo(y: y)
            }
            #endif
        }
        .refreshable { await load() }
        // A mix played from Quick Mix's bar: home, at the top, where its
        // card is (the row scrolls to it).
        .onChange(of: draft.landed) { _, key in
            guard key != nil else { return }
            withAnimation(.snappy) { scrollPosition.scrollTo(edge: .top) }
        }
        // A playlist shortcut added in Settings needs its tracks counted
        // too; keyed on the playlists the shortcuts name, not the list
        // itself, so restyling one doesn't refetch.
        .task(id: PlaylistShortcutsKey(keys: playlistShortcutKeys, generation: model.libraryRevision)) {
            await loadPlaylistTracks()
        }
        // The widgets draw these cards: written as they settle, a beat
        // after the last change so a page of counts landing is one write.
        .task(id: WidgetFeedKey(cards: visibleShortcuts.map { ($0, subtitle(for: $0)) }, generation: model.libraryRevision)) {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let library = model.library else { return }
            await WidgetFeedWriter.publish(visibleShortcuts.map { (mix: $0, subtitle: subtitle(for: $0)) }, library: library)
        }
        // Handed the environment explicitly, like the Now Playing cover:
        // on the Mac a sheet's hosting controller is built without the
        // inherited environment and Settings' `@Environment(AudioPlayer.self)`
        // trapped while its sign-out dialog was evaluated.
        .sheet(isPresented: $showingListeners) {
            ListenersSheet(model: model, artists: artists)
                .environment(player)
                .environment(nowPlaying)
                .environment(navigator)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(model: model, artists: artists)
                .environment(player)
                .environment(nowPlaying)
                .environment(navigator)
        }
    }

    /// "32 tracks for you & Laura"; just the count with no listeners set up,
    /// just the listeners until the count arrives, nothing with neither.
    /// The fetch: on appear, on a library swap, and on pull to refresh.
    /// The library answers each list from its saved copy and asks the
    /// server behind it, so this is cheap to run again on every revision;
    /// a miss it can't fetch leaves the catalog as it was.
    private func load() async {
        guard let library = model.library else { return }
        do {
            async let favoriteTracks = library.favoriteTracks(inSection: section.key)
            // Optional: the grid falls back to play counts without it.
            async let plays = library.playHistory(inSection: section.key, since: .now - Rotation.window)
            // Optional too: the Artists subject is empty until it lands,
            // and the Playlists subject keeps the last list.
            async let artistList = library.artists(inSection: section.key)
            async let playlistList: () = model.loadPlaylists()
            catalog.albums = try await library.albums(inSection: section.key)
            catalog.loaded = true
            catalog.rotation = Rotation(history: (try? await plays) ?? [], albums: albums)
            catalog.artists = (try? await artistList) ?? []
            if let hearted = try? await favoriteTracks { catalog.favorites = hearted }
            await playlistList
        } catch {
            catalog.loaded = true
        }
    }

    /// The playlists the shortcuts play, in shortcut order.
    private var playlistShortcutKeys: [String] {
        var keys: [String] = []
        for mix in model.shortcuts {
            for case .playlist(let key, _, _) in mix.picks where !keys.contains(key) { keys.append(key) }
        }
        return keys
    }

    private struct PlaylistShortcutsKey: Hashable {
        let keys: [String]
        let generation: Int
    }

    private struct WidgetFeedKey: Hashable {
        let mixes: [SavedMix]
        let subtitles: [String?]
        let generation: Int

        init(cards: [(SavedMix, String?)], generation: Int) {
            mixes = cards.map(\.0)
            subtitles = cards.map(\.1)
            self.generation = generation
        }
    }

    /// The items of every playlist a shortcut plays, concurrently and
    /// each optional: a playlist that fails to load keeps its card, with
    /// the list's own count under it.
    private func loadPlaylistTracks() async {
        guard let library = model.library else { return }
        let keys = playlistShortcutKeys
        playlistTracks = playlistTracks.filter { keys.contains($0.key) }
        let missing = keys.filter { playlistTracks[$0] == nil }
        let fetched = await withTaskGroup(of: (String, [PlexTrack]?).self) { group in
            for key in missing {
                group.addTask { (key, try? await library.items(inPlaylist: key).map(\.track)) }
            }
            var all: [String: [PlexTrack]] = [:]
            for await (key, tracks) in group {
                if let tracks { all[key] = tracks }
            }
            return all
        }
        playlistTracks.merge(fetched) { _, new in new }
    }

    /// The shortcuts with something left to play for the people
    /// listening. One is dropped when every pick is hidden: an artist or
    /// album by its own or a wider veto, an artist with every album
    /// vetoed, the favorites or a playlist once their tracks are known
    /// and none survive. Not knowing keeps the card, and a mix of the
    /// whole library is never hidden.
    private var visibleShortcuts: [SavedMix] {
        model.shortcuts.filter { $0.picks.isEmpty || !$0.picks.allSatisfy(isHidden) }
    }

    private func isHidden(_ pick: MixPick) -> Bool {
        if pick.isHidden(by: hidden) { return true }
        switch pick {
        case .favorites:
            guard let favorites, !favorites.isEmpty else { return false }
            return !favorites.contains { !hidden.hides($0) }
        case .playlist(let key, _, _):
            guard let tracks = playlistTracks[key], !tracks.isEmpty else { return false }
            return !tracks.contains { !hidden.hides($0) }
        case .artist(let key, _, _):
            let theirs = catalog.albumsByArtistKey[key] ?? []
            return !theirs.isEmpty && !theirs.contains { !hidden.hides($0) }
        case .album:
            return false
        }
    }

    /// The line under a card. For one pick, what it would play for the
    /// people listening ("32 tracks for you & Laura"): just the count with
    /// no listeners set up, just the listeners until the count arrives,
    /// nothing with neither; an album says its artist and year instead,
    /// since its tracks aren't counted here. For a real mix, what is in
    /// it, with the picks the listeners hide left out.
    private func subtitle(for mix: SavedMix) -> String? {
        guard mix.picks.count == 1 else {
            let shown = mix.picks.filter { !isHidden($0) }
            return SavedMix(name: "", picks: shown, style: mix.style).caption
        }
        let count: String?
        switch mix.picks[0] {
        case .favorites:
            count = favorites.map { PlexPlaylist.trackCount(allowed($0).count) }
        case .playlist(let key, _, _):
            if let tracks = playlistTracks[key] {
                count = PlexPlaylist.trackCount(allowed(tracks).count)
            } else if let listed = model.playlists.first(where: { $0.ratingKey == key }), !listed.smart {
                count = PlexPlaylist.trackCount(listed.leafCount ?? 0)
            } else {
                count = nil
            }
        case .artist(let key, _, _):
            count = loaded ? Self.albumCount((catalog.albumsByArtistKey[key] ?? []).filter { !hidden.hides($0) }.count) : nil
        case .album(let key, _, _, let artist, _):
            let album = albums.first { $0.ratingKey == key }
            let line = [album?.parentTitle ?? artist, album?.year.map(String.init)].compactMap { $0 }
            return line.isEmpty ? nil : line.joined(separator: " · ")
        }
        let names = model.roster.activeNames
        let who = model.roster.listeners.count <= 1
            ? nil
            : "for " + (names.isEmpty ? "no one" : ListenerRoster.joinNames(names))
        let parts = [count, who].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Offline, also only tracks with a file: an unplayable track must
    /// never enter the queue.
    private func allowed(_ tracks: [PlexTrack]) -> [PlexTrack] {
        tracks.filter {
            !hidden.hides($0) && model.downloads.canPlay($0)
        }
    }

    /// A single pick's own page, from its card's menu.
    private func open(_ pick: MixPick) {
        switch pick {
        case .favorites:
            navigator.open(.favorites)
        case .playlist(let key, let title, _):
            navigator.open(.playlist(model.playlists.first { $0.ratingKey == key } ?? PlexPlaylist(ratingKey: key, title: title)))
        case .artist(let key, let title, _):
            navigator.open(.artist(ArtistRoute(ratingKey: key, title: title)))
        case .album(let key, let title, let artistKey, let artist, let thumb):
            navigator.open(.album(albums.first { $0.ratingKey == key }
                ?? PlexAlbum(ratingKey: key, title: title, parentRatingKey: artistKey, parentTitle: artist, year: nil, thumb: thumb)))
        }
    }
}

/// First row of the browse root while the server is away, still being
/// looked for, or slow to answer. Same chrome as the shuffle card, so it
/// reads as part of the page rather than an alert.
struct OfflineBanner: View {
    enum Mode {
        /// Discovery is still out: a spinner and no button, since one is
        /// already running.
        case searching
        /// Connected, but a page has waited on the server past a few
        /// seconds; what shows is the saved library.
        case slow
        /// Nothing answered: downloads play, and the button looks again.
        case offline
    }

    let mode: Mode
    let retry: () -> Void

    private var title: String {
        switch mode {
        case .searching: "Looking for your server"
        case .slow: "Slow connection"
        case .offline: "Offline"
        }
    }

    private var detail: String {
        switch mode {
        case .searching, .slow: "Showing your saved library"
        case .offline: "Playing downloaded music"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: mode == .offline ? "network.slash" : "network")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(.fill.tertiary, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if mode != .offline {
                ProgressView()
            } else {
                Button("Try again", action: retry)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 24)
    }
}

/// The inputs the browse root's grids are sorted and grouped from.
struct BrowseInputs: Equatable {
    let catalog: Int
    let view: AlbumView
    let hidden: VetoSet
    let downloads: Int?
}

private extension View {
    /// The band behind the mixes: the screen's width, or with `endsAt`,
    /// stopping that far short of the strip's edge (`on`, the trailing
    /// one where there is no strip) with those corners rounded and what
    /// scrolls past cut off there; the other end runs off the window.
    /// Full width it is a plain color, which runs into the safe area as a
    /// clip can't.
    ///
    /// The band is sunk into the page: shaded inward all the way round
    /// (`BandShade`), over the cards, so they slip under an end rather
    /// than being sliced off. `underColumn` leaves the leading end to the
    /// Now Playing column's own shadow, which already falls there; the
    /// two together read as a smudge.
    @ViewBuilder func mixBand(endsAt inset: CGFloat?, on edge: HorizontalEdge, underColumn: Bool) -> some View {
        let open: HorizontalEdge.Set = underColumn ? .leading : []
        if let inset {
            let leading = edge == .leading
            let band = leading
                ? UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 24)
                : UnevenRoundedRectangle(bottomTrailingRadius: 24, topTrailingRadius: 24)
            background(Color.band, in: band)
                .overlay { BandShade(band: band, open: open) }
                .clipShape(band)
                .padding(leading ? .leading : .trailing, inset)
        } else {
            background(Color.band)
                .overlay {
                    BandShade(band: Rectangle(), open: open)
                        .ignoresSafeArea(.container, edges: .horizontal)
                }
        }
    }
}

/// The shadow just inside the band's edge, which is what makes it a
/// recess rather than a stripe: a line along the edge, blurred, and cut
/// to the band. It is dropped a little, as if lit from above, so the top
/// edge shades deepest and the foot barely.
private struct BandShade<Band: Shape>: View {
    let band: Band
    /// Ends that get no shade of their own: the line runs on past them,
    /// outside the cut.
    var open: HorizontalEdge.Set = []

    private var overrun: CGFloat { 48 }

    var body: some View {
        Color.clear
            .overlay {
                band.stroke(Color.bandShade, lineWidth: 6)
                    .padding(.leading, open.contains(.leading) ? -overrun : 0)
                    .padding(.trailing, open.contains(.trailing) ? -overrun : 0)
                    .blur(radius: 6)
                    .offset(y: 1.5)
            }
            .clipShape(band)
            .allowsHitTesting(false)
    }
}
