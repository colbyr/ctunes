import PlexKit
import SwiftUI

/// Pushed onto the navigation path to open an artist's page. Carries the
/// title so the bar reads right before anything loads; an album only knows
/// its artist's key and name, never the portrait.
struct ArtistRoute: Hashable {
    let ratingKey: String
    let title: String
}

/// One artist: portrait, who on the roster hears them, play and shuffle
/// over everything of theirs, then the listener chips and the arrange
/// button over their albums, newest release first until arranged
/// otherwise. Reached from the artist name in Now Playing, on an album,
/// or from the Artists view.
struct ArtistView: View {
    let model: AppModel
    let section: PlexSection
    let route: ArtistRoute
    @Binding var path: NavigationPath
    @Environment(AudioPlayer.self) private var player
    @Environment(NowPlayingPresentation.self) private var nowPlaying
    @Environment(LibraryNavigator.self) private var navigator

    @State private var albums: [PlexAlbum] = []
    /// Every artist in the section as the listener sheet wants them, for
    /// the chips; empty until the section's albums land.
    @State private var libraryArtists: [AlbumGroup] = []
    /// The portrait, looked up in the section's artist list; nil until it
    /// lands or when the artist has none.
    @State private var portrait: String?
    /// Whether that lookup has answered. The first cover stands in only
    /// for an artist with no portrait, never while the lookup is out, or
    /// the cover flashed before the portrait on every visit.
    @State private var portraitResolved = false
    /// Portraits already looked up, so a page opened again draws its
    /// portrait on the first frame instead of waiting on the artist list.
    @MainActor private static var portraits: [String: String] = [:]
    @State private var loaded = false
    /// Their albums on Apple Music that the library doesn't have.
    @State private var shelf: [PlexAlbum] = []
    @State private var loading: PlayStyle?
    /// The hidden picker the strip's AirPlay item taps.
    @State private var routePicker = RoutePickerHandle()
    /// Whether the action cards are on screen; once they scroll away the
    /// toolbar takes over with icon-only copies.
    @State private var actionsVisible = true
    @State private var scrollPosition = ScrollPosition()
    /// The subtitle: how many albums, once they load.
    private var albumCount: String {
        loaded ? "\(albums.count) album\(albums.count == 1 ? "" : "s")" : ""
    }
    /// The cards' icons in the bar: once the cards scroll away, or under
    /// a vertical bar, where the strip holds them from the start and the
    /// page shows no cards at all.
    private var iconsInBar: Bool { !actionsVisible || navigator.hasVerticalBar }
    @State private var nothingToPlay = false
    /// The page's own sort, release order by default; the layout is the
    /// app's. No play history is fetched here, so On Rotation reads the
    /// server's play counts.
    @AppStorage("artistView") private var view: AlbumView = .artist
    @AppStorage("artistLayout") private var layout: BrowseLayout = .grid

    private var offline: Bool { model.library.map { !$0.isConnected } ?? false }
    private var hidden: VetoSet { model.roster.hidden }
    private var scope: VetoScope { VetoScope(artistKey: route.ratingKey, title: route.title) }
    private var artworkURL: URL? {
        let known = portrait ?? Self.portraits[route.ratingKey]
        return model.library?.artworkURL(known ?? (portraitResolved ? albums.first?.thumb : nil), size: 600)
    }

    private static let margin: CGFloat = 16
    /// Same floor as the album browser: wider tiles on a regular width.
    private var columns: [GridItem] {
        BrowseTile.columns(forWidth: width)
    }
    /// Nothing hidden: an album a listening rider vetoed stays on the
    /// page, dimmed, since the page was opened on purpose.
    private var groups: [AlbumGroup] {
        AlbumBrowse.groups(albums, view: view, scope: .discography)
    }

    /// The page's width, for the tile floor.
    @State private var width: CGFloat = 0
    /// The portrait's centre, which a centred title sits over.
    @State private var portraitMidX: CGFloat?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                    // Half folded, the portrait and cards fill the top
                    // half and the rule and controls start at the crease.
                    .fillsToCrease(above: 8, below: 16)
                    .padding(.init(top: 8, leading: Self.margin, bottom: 16, trailing: Self.margin))
                Rectangle()
                    .fill(Color.divider)
                    .frame(height: 1)
                    .padding(.init(top: 8, leading: Self.margin, bottom: 0, trailing: Self.margin))
                AlbumBrowserControls(model: model, artists: libraryArtists, view: $view, layout: $layout, scope: .discography)
                    .padding(.top, 16)
                HiddenLine(model: model, count: hiddenCount)
                    .padding(.init(top: 6, leading: Self.margin, bottom: 6, trailing: Self.margin))
                // In the stack rather than an overlay, so it sits under the
                // header and the controls instead of over them.
                if loaded, albums.isEmpty {
                    ContentUnavailableView("No albums", systemImage: "square.stack")
                        .frame(maxWidth: .infinity)
                        .padding(.init(top: 32, leading: Self.margin, bottom: 0, trailing: Self.margin))
                }
                ForEach(groups) { group in
                    Section {
                        items(group.albums)
                            .padding(.init(top: group.name.isEmpty ? 14 : 2, leading: Self.margin, bottom: 0, trailing: Self.margin))
                    } header: {
                        if !group.name.isEmpty {
                            AlbumGroupHeader(group: group)
                                .padding(.leading, Self.margin)
                                .padding(.top, 14)
                                .padding(.bottom, 6)
                        }
                    }
                }
                // Under everything of theirs the library has, whatever
                // the sort: the page is the library's first.
                AppleMusicShelf(model: model, albums: shelf, layout: layout, columns: columns, path: $path)
                    .padding(.init(top: 32, leading: Self.margin, bottom: 0, trailing: Self.margin))
            }
        }
        .readsCrease()
        .artworkBackground(artworkURL)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .scrollPosition($scrollPosition)
        .scrollEdgeEffectStyle(.soft, for: .top)
        // Past the portrait and the cards.
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 280
        } action: { _, scrolledPast in
            withAnimation(.snappy) { actionsVisible = !scrolledPast }
        }
        .contentMargins(.bottom, 84, for: .scrollContent)
        .overlay {
            if !loaded { LoadingPlaceholder(model: model) }
        }
        .navigationTitle(route.title)
        .navigationSubtitle(navigator.centersTitle(overArt: true) ? "" : albumCount)
        .centeredStripTitle(route.title, subtitle: albumCount, overArt: true, artMidX: portraitMidX)
        .navigationBarTitleDisplayMode(.inline)
        .hostsRoutePicker(routePicker, when: navigator.hasVerticalBar)
        .toolbar {
            // Under a vertical bar, AirPlay right under back.
            StripAirPlayItem(picker: routePicker, shown: navigator.hasVerticalBar)
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ArtistMenu(model: model, ratingKey: route.ratingKey, title: route.title, showArtist: false, showPlayback: false)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
            // The cards' actions follow you down the grid as icons.
            if iconsInBar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Mix Albums", systemImage: "square.stack") { play(.mixAlbums) }
                        .disabled(albums.isEmpty || loading != nil)
                    Button("Shuffle", systemImage: "shuffle") { play(.shuffle) }
                        .disabled(albums.isEmpty || loading != nil)
                }
            }
        }
        // Keyed on the revision: a list landing from the server, or a
        // library switch, reads again from the saved copies.
        .task(id: model.libraryRevision) {
            await load()
            #if DEBUG
            if let y = ProcessInfo.processInfo.environment["CTUNES_DEV_SCROLL"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(1))
                scrollPosition.scrollTo(y: y)
            }
            #endif
        }
        // Once the library's albums are known, since the shelf is what
        // they leave out; again when Apple Music is switched on or off.
        .task(id: ShelfFetch(loaded: loaded, albums: albums.count, browsable: AppleMusic.shared.isBrowsable)) {
            guard AppleMusic.shared.isBrowsable else {
                shelf = []
                return
            }
            if let known = AppleMusic.shared.cachedShelf(for: route.ratingKey) { shelf = known }
            guard loaded else { return }
            if let fetched = try? await AppleMusic.shared.albums(missingFor: route, owned: albums), !Task.isCancelled {
                shelf = fetched
            }
        }
        .refreshable { await load() }
        .alert("Nothing to play", isPresented: $nothingToPlay) {
            Button("OK") {}
        } message: {
            Text(offline ? "None of this artist's tracks are downloaded." : "This artist has no tracks to play.")
        }
    }

    private struct ShelfFetch: Hashable {
        let loaded: Bool
        let albums: Int
        let browsable: Bool
    }

    /// Every album is theirs, so no Go to Artist in the menu. An album a
    /// listening rider vetoed stays on the page, dimmed.
    @ViewBuilder private func items(_ albums: [PlexAlbum]) -> some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(albums) { album in
                    Button { path.append(album) } label: {
                        AlbumTile(model: model, album: album, showArtist: false)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { AlbumMenu(model: model, album: album, showArtist: false) }
                    .modifier(HiddenDim(hidden: hidden.hides(album, within: .artist)))
                }
            }
        case .list:
            BrowseList(items: albums) { album in
                AlbumRow(model: model, album: album, showArtist: false) { path.append(album) } menu: {
                    AlbumMenu(model: model, album: album, showArtist: false)
                }
                .modifier(HiddenDim(hidden: hidden.hides(album, within: .artist)))
            }
        }
    }

    private struct HiddenDim: ViewModifier {
        let hidden: Bool

        func body(content: Content) -> some View {
            content
                .opacity(hidden ? 0.4 : 1)
                .accessibilityHint(hidden ? "Hidden for a listener" : "")
        }
    }

    /// What the active listeners veto among these albums. They stay on
    /// the page dimmed, so the line says how many rather than what went.
    private var hiddenCount: HiddenCount {
        HiddenCount(albums: albums.filter { hidden.hides($0, within: .artist) }.count)
    }

    /// The fetch: on appear, on a library swap, and on pull to refresh.
    /// The section's albums come too, for the listener sheet the chips
    /// open, which lists every artist with an album count.
    private func load() async {
        guard let library = model.library else { return }
        async let artists = library.artists(inSection: section.key)
        async let sectionAlbums = library.albums(inSection: section.key)
        if let fetched = try? await library.albums(forArtist: route.ratingKey, inSection: section.key) {
            albums = fetched
        }
        loaded = true
        portrait = (try? await artists)?.first { $0.ratingKey == route.ratingKey }?.thumb
        portraitResolved = true
        if let portrait { Self.portraits[route.ratingKey] = portrait }
        libraryArtists = AlbumBrowse.groups((try? await sectionAlbums) ?? [], view: .artist)
    }

    private var header: some View {
        VStack(spacing: 12) {
            Artwork(url: artworkURL, size: 200, corner: 100)
                .clipShape(.circle)
                .reportsMidX($portraitMidX)
                .artworkShadow()
                // The badge the tiles carry, or an arrow that downloads the
                // artist, pulled in toward the rim where a circle has room.
                .overlay(alignment: .bottomTrailing) {
                    // Nothing of an Apple Music artist's can be pinned.
                    if !AppleMusicID.isArtist(route.ratingKey) {
                        DownloadOverlay(state: model.downloads.state(artist: route.ratingKey), offline: offline) {
                            Task { await model.downloadArtist(key: route.ratingKey, title: route.title) }
                        } remove: {
                            model.downloads.unpinArtist(route.ratingKey)
                        }
                        .padding(8)
                    }
                }
                .contextMenu { ArtistMenu(model: model, ratingKey: route.ratingKey, title: route.title, showArtist: false, showPlayback: false) }
                .padding(.bottom, 8)
            HiddenRightNowLabel(model: model, scope: scope)
            // Under a vertical bar the strip has these from the start.
            if !navigator.hasVerticalBar {
                HStack(spacing: 12) {
                    MixActionCard(systemImage: "square.stack", title: "Mix Albums", subtitle: nil,
                                  enabled: !albums.isEmpty && loading == nil, loading: loading == .mixAlbums, tint: nil) { play(.mixAlbums) }
                    MixActionCard(systemImage: "shuffle", title: "Shuffle", subtitle: nil,
                                  enabled: !albums.isEmpty && loading == nil, loading: loading == .shuffle, tint: nil) { play(.shuffle) }
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Every track of theirs in one request, then ordered the way the mix
    /// builder does it: whole albums in a shuffled order, or every track
    /// spread-shuffled.
    private func play(_ mode: PlayStyle) {
        guard let library = model.library, loading == nil else { return }
        loading = mode
        Task {
            defer { loading = nil }
            let fetched = (try? await library.tracks(forArtist: route.ratingKey, inSection: section.key)) ?? []
            // The artist plays even when hidden whole; their vetoed
            // albums and tracks are skipped.
            let playable = fetched.filter { !hidden.hides($0, within: .artist) && model.downloads.canPlay($0) }
            guard !playable.isEmpty else {
                nothingToPlay = true
                return
            }
            player.play(mode.ordered(playable), startingAt: 0, library: library)
            model.recordMix([.artist(route.ratingKey, title: route.title)], style: mode, player: player)
            nowPlaying.isShown = true
        }
    }
}
