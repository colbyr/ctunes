import PlexKit
import SwiftUI

/// Browse root. Shows the chosen music library, or asks which one to use when
/// the server has more than one and nothing has been picked yet.
struct LibraryView: View {
    let model: AppModel
    @State private var path = NavigationPath()
    @State private var query = ""
    /// The search pill is open. On the root and the deeper pages that
    /// means the search page is on top of the stack; under Quick Mix
    /// the pill filters the builder's pool instead.
    @State private var searching = false
    /// How deep the search page sits in the stack, nil while it isn't
    /// there. The page follows the pill: opening the pill pushes it,
    /// closing pops it, and a page pushed over it folds the pill.
    @State private var searchDepth: Int?
    /// The section's albums and artists, loaded by the browse root and
    /// read by the search page.
    let catalog: LibraryCatalog
    /// The `ctunes://` route a widget asked for, taken here since the
    /// URL can land before this stack exists.
    let links: DeepLinks
    /// Quick Mix's picks, and whether it is on top of the stack: the
    /// search pill then filters the builder's pool instead of opening the
    /// search page, and the mix bar takes the mini player's slot.
    @State private var mixDraft = MixDraft()
    private var buildingMix: Bool { mixDraft.building }
    @State private var nowPlaying = NowPlayingPresentation()
    /// Written by the bottom bar, read by Quick Mix, whose search
    /// results would otherwise sit under the keyboard.
    @State private var keyboard = KeyboardInset()
    /// Routes and notices posted by the item menus, which sit on screens
    /// with no path of their own.
    @State private var navigator = LibraryNavigator()
    /// The name field of the New Playlist and Rename alerts, and what
    /// they act on, captured when the request lands so the alert's
    /// action still has it after the presentation clears the request.
    @State private var playlistName = ""
    @State private var composingTracks: [PlexTrack] = []
    @State private var editingPlaylist: PlexPlaylist?
    @Environment(AudioPlayer.self) private var player
    /// Compact is a phone, where Now Playing covers the screen with its
    /// header scrolling; regular but too narrow for the column (an iPad in
    /// portrait, a small Mac window) covers it with a title bar instead.
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The size class the sheet and the cover are bound to: `sizeClass`
    /// one update behind. Bound to the environment itself, a flip of the
    /// size class with the sheet up (an iPhone Duo opened from its outer
    /// display) evaluated the body with the flag still set and the cover
    /// binding live, so a cover was presented in the pass that also
    /// dropped the flag: on screen, but one SwiftUI took as dismissed,
    /// which nothing could close. The flag drops first now, and the
    /// bindings follow.
    @State private var presentingIn: UserInterfaceSizeClass?
    /// The window's width, measured rather than read off the size class:
    /// see `NowPlayingPresentation.isColumn`.
    @State private var width: CGFloat = 0

    /// The window's height, beside the width, for the wide rule.
    @State private var height: CGFloat = 0
    /// Where a vertical fold runs, from the window's leading edge, on a
    /// device that has one (iOS 27.1 reports it flat as well as folded).
    /// The column ends there, so its edge is the crease: half the usable
    /// width stopped 50pt short of it, since the vertical bar's inset is
    /// all on the trailing side.
    @State private var foldX: CGFloat?
    /// Whether that fold is bent: the book pose rather than flat.
    @State private var folded = false
    /// Up to the fold while the device is bent like a book, so the player
    /// is the left page and the browser the right. Open flat it is one
    /// screen, and the split sits off centre the way Mail's does, the
    /// browser the wider side. Without a fold, half the window, capped,
    /// so a wider window keeps the browser the bigger side.
    private var columnWidth: CGFloat {
        if let foldX {
            return folded ? foldX - 0.5 : (width * Self.flatColumnShare).rounded()
        }
        return min(width / 2, 560)
    }
    /// The column's share of a flat Duo's usable width, about 390 of 850:
    /// Mail's list ends at 42% of the whole screen, which is 46% once the
    /// vertical bar's inset is taken off, and this width is measured
    /// inside it.
    private static let flatColumnShare: CGFloat = 0.46

    /// What the host measures: the window's usable size and the fold.
    private struct Geometry: Equatable {
        var size: CGSize
        var foldX: CGFloat?
        var folded = false
        /// Any fold at all, either way, active or not.
        var hasFold = false

        /// For the log: "850×669 fold 475 bent".
        var summary: String {
            let fold = foldX.map { " fold \(Int($0))\(folded ? " bent" : "")" } ?? (hasFold ? " fold across" : "")
            return "\(Int(size.width))×\(Int(size.height))\(fold)"
        }
    }

    /// The scene's phase, for holding the snapshot's layout passes back.
    @Environment(\.scenePhase) private var scenePhase
    /// The last geometry measured while in the background, applied when
    /// the scene comes back.
    @State private var pendingGeometry: Geometry?
    /// From launch or the trip to the background until a moment after the
    /// scene is active: geometry changes then are the window arriving,
    /// not a resize or rotation to animate.
    @State private var arriving = true

    // These two are methods for the type checker's sake: as closures in
    // `body` their log lines failed a Release build.
    private func logPhase() {
        layoutLog.notice("scene \(String(describing: scenePhase), privacy: .public)")
    }

    private func measured(_ geometry: Geometry) {
        // In the background the system lays the window out in the
        // other orientation for the app switcher's snapshot and back
        // again. Taken as they came, an open sheet was closed: only
        // the last one counts, applied when the scene is back.
        if scenePhase == .background, width > 0 {
            layoutLog.notice("held \(geometry.summary, privacy: .public)")
            pendingGeometry = geometry
        } else if arriving || width == 0 {
            // Coming on screen is never a change to animate: a launch
            // in a wide window, or a return in another orientation,
            // opens with the column in place rather than sliding it in.
            applyQuietly(geometry)
        } else {
            apply(geometry)
        }
    }

    private func applyQuietly(_ geometry: Geometry) {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { apply(geometry) }
    }

    private func apply(_ geometry: Geometry) {
        let size = geometry.size
        width = size.width
        height = size.height
        navigator.isLandscape = size.width > size.height
        navigator.hasFold = geometry.hasFold
        foldX = geometry.foldX
        folded = geometry.folded
        let column = NowPlayingPresentation.wantsColumn(size)
        layoutLog.notice("applied \(geometry.summary, privacy: .public) column \(nowPlaying.isColumn) → \(column)")
        guard column != nowPlaying.isColumn else { return }
        nowPlaying.isColumn = column
        // Crossing either way closes the presentation: into the column
        // it is redundant, out of it the column is gone and the stack
        // should be what's left, not a cover over it.
        nowPlaying.isShown = false
    }

    /// The cover while the window is narrow.
    private var presented: Binding<Bool> {
        Binding(
            get: { nowPlaying.isShown && !nowPlaying.isColumn },
            set: { nowPlaying.isShown = $0 }
        )
    }

    var body: some View {
        // Now Playing's one host: a leading column beside the stack in a
        // wide window, always there, and a presentation over the stack in
        // a narrow one. Not `.inspector`, which follows the size class: on
        // the Mac that only turns compact a hair above the window's minimum
        // width, so the column stayed however small the window got, and
        // its width was capped well under what a wide window can afford.
        // Leading, not trailing: on an iPhone Duo held open like a book
        // the fold runs down the middle, and the player reads as the left
        // page with the library on the right.
        HStack(spacing: 0) {
            if nowPlaying.isColumn {
                // Nothing playing this session: the last queue to pick up
                // and albums to start, rather than a blank player.
                Group {
                    if player.currentTrack == nil || player.isRestored {
                        NowPlayingIdleView(model: model, catalog: catalog)
                            .transition(.opacity)
                    } else {
                        NowPlayingView(model: model, style: .column)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: player.currentTrack == nil || player.isRestored)
                .frame(width: columnWidth)
                .transition(.move(edge: .leading))
            }
            stack
                // The pages meet on a soft shadow from the column rather
                // than a hairline, which read as a seam down the middle.
                .overlay(alignment: .leading) {
                    if nowPlaying.isColumn {
                        LinearGradient(colors: [Color.columnEdge, Color.columnEdge.opacity(0)],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: 18)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
        }
        // The Duo moving between book and flat moves the column's edge
        // from the crease to 46%: that jump springs. A window resize, or a
        // rotation the system animates itself, follows the size as it
        // comes; keyed on the width, every frame of a live resize started
        // a spring that laid out the column and the whole stack again.
        .animation(.snappy, value: folded)
        // Chrome is ink, not the accent: the back chevron, the toolbar buttons.
        // The accent is reserved for what acts, and those set it by hand.
        .tint(Color.ink)
        .animation(.snappy, value: nowPlaying.isColumn)
        .environment(nowPlaying)
        .environment(navigator)
        .environment(keyboard)
        .environment(mixDraft)
        // The cover is handed the observables by hand. When a Mac window
        // drags across the compact/regular boundary UIKit re-hosts the
        // open presentation, and that pass evaluates the content without
        // the environment it inherited from above: "No Observable object
        // of type AudioPlayer found", a trap, at 730pt every time.
        // On a phone it is a sheet, so dragging it down closes it the way
        // any sheet does; a regular width too narrow for the column gets
        // the cover, since a sheet there is a card floating mid-screen.
        .sheet(isPresented: presentingIn == .compact ? presented : .constant(false)) {
            PresentedNowPlaying(model: model, catalog: catalog, style: .phone)
                .environment(player)
                .environment(nowPlaying)
                .environment(navigator)
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: presentingIn == .compact ? .constant(false) : presented) {
            PresentedNowPlaying(model: model, catalog: catalog, style: .fullScreen)
                .environment(player)
                .environment(nowPlaying)
                .environment(navigator)
        }
        // Crossing compact/regular would swap the sheet for the cover
        // under the user; close instead, as the column threshold does.
        .onChange(of: sizeClass, initial: true) { _, new in
            nowPlaying.isShown = false
            presentingIn = new
        }
        // A route from a menu, or the artist tapped in Now Playing: the
        // cover has closed itself (or the column stays), and the page goes
        // onto the stack behind it.
        .onChange(of: links.route, initial: true) { _, route in
            guard let route else { return }
            navigator.open(route)
            links.route = nil
        }
        .background {
            if #available(iOS 27.1, *) {
                VerticalBarProbe(navigator: navigator)
            }
        }
        // A mix played from Quick Mix's bar goes home, where its card is.
        .onChange(of: mixDraft.landed) { _, key in
            guard key != nil, !path.isEmpty else { return }
            path = NavigationPath()
            searchDepth = nil
        }
        .onChange(of: navigator.requested) { _, route in
            guard let route else { return }
            switch route {
            case .artist(let artist): path.append(artist)
            case .album(let album): path.append(album)
            case .playlist(let playlist): path.append(playlist)
            case .mix(let route): path.append(route)
            case .mixer(let picks):
                // After the menu has closed: pushed while it closed, the
                // mixer opened and the stack fell straight back.
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    mixDraft.endEditing()
                    mixDraft.picks = picks
                    path.append(MixRoute())
                }
            case .favorites: path.append(FavoritesRoute())
            }
            navigator.requested = nil
        }
        .alert(navigator.notice ?? "", isPresented: Binding(
            get: { navigator.notice != nil },
            set: { if !$0 { navigator.notice = nil } }
        )) {
            Button("OK") {}
        }
        // "New Playlist…" from any menu, or the root's plus: a name, then
        // the new playlist's page. Rename and Delete come the same way,
        // since the menus that offer them sit on tiles with no host.
        .onChange(of: navigator.composing) { _, tracks in
            guard let tracks else { return }
            composingTracks = tracks
            playlistName = ""
        }
        .onChange(of: navigator.renaming) { _, playlist in
            guard let playlist else { return }
            editingPlaylist = playlist
            playlistName = playlist.title
        }
        .onChange(of: navigator.deleting) { _, playlist in
            if let playlist { editingPlaylist = playlist }
        }
        .alert("New Playlist", isPresented: Binding(
            get: { navigator.composing != nil },
            set: { if !$0 { navigator.composing = nil } }
        )) {
            TextField("Name", text: $playlistName)
            Button("Create") {
                let title = playlistName.trimmingCharacters(in: .whitespaces)
                let tracks = composingTracks
                Task {
                    if let created = await model.createPlaylist(title: title, tracks: tracks) {
                        path.append(created)
                    } else {
                        navigator.notice = "Couldn't create the playlist."
                    }
                }
            }
            .disabled(playlistName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = composingTracks.count
            Text(count == 0 ? "Add tracks from any track, album or artist's menu." : "Starts with \(PlexPlaylist.trackCount(count)).")
        }
        .alert("Rename Playlist", isPresented: Binding(
            get: { navigator.renaming != nil },
            set: { if !$0 { navigator.renaming = nil } }
        )) {
            TextField("Name", text: $playlistName)
            Button("Rename") {
                let title = playlistName.trimmingCharacters(in: .whitespaces)
                guard let playlist = editingPlaylist, title != playlist.title else { return }
                Task {
                    if await !model.rename(playlist, to: title) {
                        navigator.notice = "Couldn't rename \(playlist.title)."
                    }
                }
            }
            .disabled(playlistName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete “\(editingPlaylist?.title ?? "")”?",
            isPresented: Binding(
                get: { navigator.deleting != nil },
                set: { if !$0 { navigator.deleting = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Playlist", role: .destructive) {
                guard let playlist = editingPlaylist else { return }
                Task {
                    if await !model.delete(playlist) {
                        navigator.notice = "Couldn't delete \(playlist.title)."
                    }
                }
            }
        } message: {
            Text("This deletes the playlist from your Plex account. Its songs stay in your library.")
        }
        .removeDownloadConfirmation(Bindable(navigator).removing)
        .onGeometryChange(for: Geometry.self) { proxy in
            var foldX: CGFloat?
            var folded = false
            var hasFold = false
            if #available(iOS 27.1, *) {
                // The fold as a division region, inactive while flat but
                // still placed; only one running top to bottom is a page
                // boundary, the horizontal one of the laptop pose isn't.
                let folds = proxy.reservedRegions(kind: .division, options: .includeInactive)
                hasFold = !folds.isEmpty
                let fold = folds.first { $0.frame.height > $0.frame.width }
                foldX = fold?.frame.midX
                // Without `includeInactive` a fold is listed only while
                // the device is bent.
                if let fold {
                    folded = proxy.reservedRegions(kind: .division).contains { $0.id == fold.id }
                }
            }
            return Geometry(size: proxy.size, foldX: foldX, folded: folded, hasFold: hasFold)
        } action: { measured($0) }
        .task(id: scenePhase) {
            logPhase()
            switch scenePhase {
            case .background:
                arriving = true
            case .active:
                if let geometry = pendingGeometry {
                    pendingGeometry = nil
                    applyQuietly(geometry)
                }
                // The window's size at the new orientation lands a moment
                // after the scene is active, not with it.
                try? await Task.sleep(for: .seconds(1))
                arriving = false
            default:
                if let geometry = pendingGeometry {
                    pendingGeometry = nil
                    applyQuietly(geometry)
                }
            }
        }
        // The search page goes wherever the pill opens, on top of the
        // root or of an album page, so back returns to what was there.
        // Reopening the pill over a page pushed from a result pops back
        // to the results; closing it takes the page away.
        .onChange(of: searching) { _, active in
            guard !buildingMix else { return }
            if active {
                if let depth = searchDepth {
                    if path.count > depth { path.removeLast(path.count - depth) }
                } else {
                    path.append(SearchRoute())
                    searchDepth = path.count
                }
            } else if let depth = searchDepth, path.count == depth {
                path.removeLast()
                searchDepth = nil
                query = ""
            }
        }
        // A page pushed over the search page folds the pill to its icon
        // and keeps the query, so back lands on the same results; popping
        // past the page (the back button on it) closes the search.
        .onChange(of: path.count) { _, count in
            guard let depth = searchDepth else { return }
            if count < depth {
                searchDepth = nil
                searching = false
                query = ""
            } else {
                searching = count == depth
            }
        }
        // A builder's query filters its pool only; popping back to the root
        // shouldn't leave the root showing results for it.
        .onChange(of: buildingMix) { _, building in
            if !building {
                query = ""
                searching = false
            }
        }
        .task {
            if let album = Self.developmentAlbum {
                path.append(album)
            }
            #if DEBUG
            if let raw = ProcessInfo.processInfo.environment["CTUNES_DEV_ARTIST"], !raw.isEmpty {
                let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
                path.append(ArtistRoute(ratingKey: parts[0], title: parts.count > 1 ? parts[1] : "Artist"))
            }
            // `edit` opens the first pinned mix's editor. Both go through
            // the gate a tap would: locked, the offer goes up instead.
            if ProcessInfo.processInfo.environment["CTUNES_DEV_MIX"] == "edit", let mix = model.shortcuts.first,
               model.permitted(.mixes) {
                path.append(MixRoute(mixID: mix.id))
            }
            // `artist` or `album` opens the builder on that pool.
            if let raw = ProcessInfo.processInfo.environment["CTUNES_DEV_MIX"],
               let kind = MixPickKind(rawValue: String(raw.prefix { $0 != ":" })),
               model.permitted(.mixes) {
                let subject: BrowseSubject = switch kind {
                case .artist: .artists
                case .album: .albums
                case .playlist, .favorites: .playlists
                }
                UserDefaults.standard.set(subject.rawValue, forKey: "mixSubject")
                path.append(MixRoute())
            }
            if ProcessInfo.processInfo.environment["CTUNES_DEV_FAVORITES"] == "1" {
                path.append(FavoritesRoute())
            }
            // `list` switches the root to the Playlists subject; a
            // `ratingKey|title` pushes that playlist's page.
            if let raw = ProcessInfo.processInfo.environment["CTUNES_DEV_PLAYLIST"], !raw.isEmpty {
                if raw == "list" {
                    UserDefaults.standard.set(BrowseSubject.playlists.rawValue, forKey: "browseSubject")
                } else {
                    let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
                    path.append(PlexPlaylist(ratingKey: parts[0], title: parts.count > 1 ? parts[1] : "Playlist"))
                }
            }
            if let seed = ProcessInfo.processInfo.environment["CTUNES_DEV_SEARCH"], !seed.isEmpty {
                try? await Task.sleep(for: .seconds(3))
                searching = true
                if seed != "1" { query = seed }
            }
            #endif
        }
    }

    private var stack: some View {
        NavigationStack(path: $path) {
            Group {
                if let section = model.selectedSection {
                    // Keyed on the section so switching libraries from
                    // Settings starts the screen over instead of leaving the
                    // old albums under the new title.
                    MusicView(model: model, section: section, catalog: catalog, path: $path)
                        .id(section.key)
                } else {
                    SectionPicker(model: model)
                }
            }
            // Every page reports its side insets, so the bottom bar can
            // stop short of a strip on whichever side it runs.
            .reportsPageInsets()
            // Declared at the stack root so a seeded path can reach it.
            .navigationDestination(for: PlexAlbum.self) { album in
                TracksView(model: model, album: album, path: $path)
                    .reportsPageInsets()
            }
            .navigationDestination(for: ArtistRoute.self) { route in
                if let section = model.selectedSection {
                    ArtistView(model: model, section: section, route: route, path: $path)
                        .reportsPageInsets()
                }
            }
            .navigationDestination(for: MixRoute.self) { route in
                if let section = model.selectedSection {
                    MixBuilderView(model: model, section: section, route: route, query: $query)
                        .reportsPageInsets()
                }
            }
            .navigationDestination(for: FavoritesRoute.self) { _ in
                if let section = model.selectedSection {
                    FavoritesView(model: model, section: section)
                        .reportsPageInsets()
                }
            }
            .navigationDestination(for: PlexPlaylist.self) { playlist in
                PlaylistView(model: model, playlist: playlist)
                    .reportsPageInsets()
            }
            .navigationDestination(for: SearchRoute.self) { _ in
                if let section = model.selectedSection {
                    SearchView(model: model, section: section, catalog: catalog, query: $query, path: $path)
                        .reportsPageInsets()
                }
            }
        }
        // Attached to the stack, not to its root view: on the root view the
        // inset is replaced along with the content on every push, so the
        // mini player vanishes as soon as you navigate anywhere.
        .safeAreaInset(edge: .bottom) {
            BottomBar(model: model, query: $query, searching: $searching)
        }
        // The bar lifts itself from the keyboard's frame notification.
        // SwiftUI's own avoidance is applied to whichever screen is on top
        // when the keyboard rises, so a search opened from an album page
        // popped with the bar still under the keyboard.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    /// Debug-only deep link so the deeper screens can be driven in a
    /// simulator, where there's no way to tap through. Pushes onto the stack
    /// rather than replacing the root, so navigation behaves as it really does.
    static var developmentAlbum: PlexAlbum? {
        #if DEBUG
        guard let raw = ProcessInfo.processInfo.environment["CTUNES_DEV_ALBUM"],
              !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "|", maxSplits: 3).map(String.init)
        return PlexAlbum(
            ratingKey: parts[0],
            title: parts.count > 1 ? parts[1] : "Album",
            parentRatingKey: parts.count > 3 ? parts[3] : nil,
            parentTitle: parts.count > 2 ? parts[2] : nil,
            year: nil,
            thumb: nil
        )
        #else
        return nil
        #endif
    }
}

private struct SectionPicker: View {
    let model: AppModel

    var body: some View {
        List(model.sections) { section in
            Button {
                model.selectSection(section)
            } label: {
                Label(section.title, systemImage: "music.note.list")
            }
        }
        .parchment()
        .navigationTitle("Choose a library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Sign out") { Task { await model.signOut() } }
            }
        }
    }
}
