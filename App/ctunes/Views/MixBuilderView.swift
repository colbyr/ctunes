import PlexKit
import SwiftUI

/// Pushed onto the navigation path to open Quick Mix: in its edit mode
/// on a pinned mix's picks, or on the last selection with no id.
struct MixRoute: Hashable {
    var mixID: SavedMix.ID? = nil
}

/// Picks artists, albums, playlists and the favorites, any mix of them,
/// and plays every track in the union as a one-shot queue, in order,
/// shuffled by track or album by album. The pool lists one kind at a
/// time, switched from the layout menu; a tap checks an item in place and
/// the picks of every kind gather in the mix bar, which takes the mini
/// player's slot (`MixDraft`, `MixBar`). The pool never offers what a
/// listening rider vetoed. What was played lands in the Music screen's
/// row of mixes, from which it plays again or is pinned. Opened on a
/// pinned mix, the page is that mix's editor: Cancel and Save in place of
/// back, the bar showing its picks with no play buttons.
struct MixBuilderView: View {
    let model: AppModel
    let section: PlexSection
    let route: MixRoute
    @Binding var query: String
    @Environment(AudioPlayer.self) private var player
    @Environment(LibraryNavigator.self) private var navigator
    @Environment(MixDraft.self) private var draft
    /// The stack ignores the keyboard, so the pool makes its own room.
    @Environment(KeyboardInset.self) private var keyboard

    @State private var artists: [PlexArtist] = []
    /// Fetched for both pools: the artist pool needs the albums' track
    /// counts to score artists.
    @State private var albums: [PlexAlbum] = []
    /// Scored once when the plays land; `.none` before then or when the
    /// request fails, which leaves On Rotation on the server's play counts.
    @State private var rotation: Rotation = .none
    /// Bumped when the albums, artists or rotation land: what the pool's
    /// sorts are memoized on.
    @State private var revision = 0
    /// The albums by artist, for the controls' listeners sheet.
    @State private var byArtist: [AlbumGroup] = []
    /// The pool's sorts and grouping, kept across redraws: the builder
    /// redraws on every tap of a pick, and sorting the library again each
    /// time held up the check mark.
    @State private var memo = ViewMemo()
    @State private var loaded = false
    /// Artists like the picks, from Apple Music, offered above the pool.
    @State private var suggestions: [Suggestion] = []
    /// The unit those are in, and whether a first batch is on its way.
    @State private var suggestionKind: MixPickKind?
    @State private var suggestionsLoading = false
    /// The picks made from that strip. They don't seed it: the strip
    /// would re-deal under the finger with every tap.
    @State private var suggested: Set<String> = []
    @State private var hooked = false
    /// The route's saved mix has been put in the bar; coming back from a
    /// page pushed over the builder shouldn't put it there again.
    @State private var routeApplied = false
    @Environment(\.dismiss) private var dismiss
    @Environment(NowPlayingPresentation.self) private var nowPlaying
    /// The pool's width, for the tile floor.
    @State private var width: CGFloat = 0
    /// What the pool lists: albums, artists or playlists (with the
    /// favorites at their head).
    @AppStorage("mixSubject") private var subject: BrowseSubject = .albums
    /// A sort per pool rather than the root's keys: arranging a pool by
    /// play count shouldn't reorder the album grid behind it. The layout
    /// is the app's.
    @AppStorage("mixView.artist") private var artistSort: AlbumView = .mostPlayed
    @AppStorage("mixView.album") private var albumSort: AlbumView = .mostPlayed
    @AppStorage("mixView.playlist") private var playlistSort: AlbumView = .artist
    @AppStorage("mixLayout") private var layout: BrowseLayout = .grid
    @AppStorage("mixDownloadedOnly.album") private var wantsDownloadedOnly = false
    /// Off while the full app is locked, as on the root.
    private var downloadedOnly: Bool { wantsDownloadedOnly && !model.downloads.locked }

    /// Debug-only preselection from `CTUNES_DEV_MIX=<kind>:<key>,<key>`,
    /// the keys taken as that kind once the pool loads. Nil without a
    /// colon, so the saved picks apply; a bare `<kind>:` is an explicitly
    /// empty one.
    static var developmentSelection: [String]? {
        #if DEBUG
        guard let raw = ProcessInfo.processInfo.environment["CTUNES_DEV_MIX"],
              let colon = raw.firstIndex(of: ":") else { return nil }
        let kind = raw[..<colon]
        return raw[raw.index(after: colon)...].split(separator: ",").map { "\(kind):\($0)" }
        #else
        return nil
        #endif
    }

    /// One shape for every kind so the grids render the same way.
    private struct Item: Identifiable {
        /// What a save keeps; its `id` is the selection's key.
        let pick: MixPick
        let subtitle: String?
        /// A listening rider has vetoed it. Off the pool, but still drawn
        /// dimmed wherever it is listed.
        let vetoed: Bool
        /// Offline with nothing downloaded: still in the pool, dimmed.
        var unavailable = false
        /// What's on disk: the same badge as the browse root.
        var download: DownloadState = .none

        var id: String { pick.id }
        var kind: MixPickKind { pick.kind }
        var key: String { pick.ratingKey ?? "" }
        var title: String { pick.title }
        var thumb: String? { pick.thumb }
    }

    private var kind: MixPickKind {
        switch subject {
        case .artists: .artist
        case .albums: .album
        case .playlists: .playlist
        }
    }
    private var sort: Binding<AlbumView> {
        switch kind {
        case .artist: $artistSort
        case .album: $albumSort
        case .playlist, .favorites: $playlistSort
        }
    }
    private var hidden: VetoSet { model.roster.hidden }
    private var needle: String { query.trimmingCharacters(in: .whitespaces) }
    /// The album pool after the Downloaded only filter. Picks come from the
    /// unfiltered list, so turning the filter on never drops a selection.
    private var browsable: [PlexAlbum] {
        downloadedOnly ? albums.filter { model.downloads.hasDownloads($0) } : albums
    }
    /// The artist pool under the same filter: the artists with a
    /// downloaded album, as on the root.
    private var browsableArtists: [PlexArtist] {
        guard downloadedOnly else { return artists }
        let downloaded = Set(browsable.map(\.artistKey))
        return artists.filter { downloaded.contains($0.ratingKey) }
    }

    /// One thing the strip offers, in the pool's own unit.
    private enum Suggestion {
        case artist(PlexArtist)
        case album(PlexAlbum)
    }

    /// The artists the picks name, one per pick: an artist, or an
    /// album's. What the suggestions are like.
    private var suggestionSeeds: [String] {
        guard loaded, AppleMusic.shared.isBrowsable, kind == .artist || kind == .album else { return [] }
        return draft.picks.filter { !suggested.contains($0.id) }.compactMap { pick in
            switch pick.kind {
            case .artist: pick.title
            case .album: albums.first { $0.ratingKey == pick.ratingKey }?.parentTitle
            case .playlist, .favorites: nil
            }
        }
    }

    /// What the strip is asked again for: the seeds, and the unit the
    /// pool is showing.
    private var suggestionInputs: [String] { [kind.rawValue] + suggestionSeeds }

    private func loadSuggestions() async {
        let seeds = suggestionSeeds, kind = kind
        guard !seeds.isEmpty else {
            suggestions = []
            suggestionsLoading = false
            return
        }
        // The other unit's tiles would be wrong; the same unit's stay up
        // until the new ones land.
        if suggestionKind != kind { suggestions = [] }
        suggestionKind = kind
        suggestionsLoading = suggestions.isEmpty
        defer { if !Task.isCancelled { suggestionsLoading = false } }
        // A few taps in a row ask once.
        try? await Task.sleep(for: .milliseconds(400))
        #if DEBUG
        // `CTUNES_DEV_SUGGEST_SLOW=1` holds the ghosts up for a look.
        if ProcessInfo.processInfo.environment["CTUNES_DEV_SUGGEST_SLOW"] != nil { try? await Task.sleep(for: .seconds(6)) }
        #endif
        guard !Task.isCancelled else { return }
        let picked = Set(draft.picks.filter { $0.kind == .artist && !suggested.contains($0.id) }.map { MusicMatch.key($0.title) })
        let similar = await AppleMusic.shared.suggestions(for: seeds, libraryArtists: artists, excluding: picked)
        guard !Task.isCancelled else { return }
        var found: [Suggestion]
        if kind == .album {
            // More by the artists of the albums picked, then the similar
            // artists' albums, each album once.
            var seen = Set<String>()
            let all = await sameArtistAlbums() + albumSuggestions(from: similar)
            found = all.filter { seen.insert($0.ratingKey).inserted }.map { .album($0) }
        } else {
            found = similar.map { .artist($0) }
        }
        guard !Task.isCancelled else { return }
        // What the server has first, then the Apple Music library, then
        // the catalog; each tier keeps its order.
        let tiers = found.map(tier)
        found = found.indices.sorted { (tiers[$0], $0) < (tiers[$1], $1) }.prefix(Self.suggestionLimit).map { found[$0] }
        withAnimation(.snappy) { suggestions = found }
    }

    private static let suggestionLimit = 16

    /// Where a suggestion is from: 0 the server, 1 the Apple Music
    /// library (in the merged pool under an Apple Music key), 2 the
    /// catalog alone.
    private func tier(_ suggestion: Suggestion) -> Int {
        switch suggestion {
        case .artist(let artist):
            if !artist.isAppleMusic { return 0 }
            return artists.contains { $0.ratingKey == artist.ratingKey } ? 1 : 2
        case .album(let album):
            if !album.isAppleMusic { return 0 }
            return albums.contains { $0.ratingKey == album.ratingKey } ? 1 : 2
        }
    }

    /// Under the album pool, more by the artist of each album picked: up
    /// to three of theirs the pool holds, most played first, and the
    /// newest record of theirs it doesn't (the artist page's shelf). An
    /// artist picked whole needs none.
    private func sameArtistAlbums() async -> [PlexAlbum] {
        let whole = Set(draft.picks.filter { $0.kind == .artist }.compactMap(\.ratingKey))
        let picked = draft.picks.filter { $0.kind == .album && !suggested.contains($0.id) }
        var seen = Set<String>()
        var out: [PlexAlbum] = []
        for pick in picked {
            guard let album = albums.first(where: { $0.ratingKey == pick.ratingKey }), let name = album.parentTitle,
                  !whole.contains(album.artistKey), seen.insert(album.artistKey).inserted
            else { continue }
            let others = albums.filter {
                $0.artistKey == album.artistKey && !draft.contains(MixPick(album: $0).id) && !hidden.hides($0)
            }
            out += AlbumView.mostPlayed.sorted(others, rotation: rotation).prefix(3)
            let route = ArtistRoute(ratingKey: album.artistKey, title: name)
            if let missing = try? await AppleMusic.shared.albums(missingFor: route, owned: albums).first {
                out.append(missing)
            }
        }
        return out
    }

    /// One album per suggested artist: the most played of theirs in the
    /// library, or the one the catalog features for an artist the library
    /// has nothing by. The artists' order kept.
    private func albumSuggestions(from similar: [PlexArtist]) async -> [PlexAlbum] {
        let byArtist = Dictionary(grouping: albums, by: \.artistKey)
        let rotation = rotation
        // Asked together, read back in the artists' order.
        let asks = similar.map { artist in
            Task { @MainActor () -> PlexAlbum? in
                if let owned = byArtist[artist.ratingKey], !owned.isEmpty {
                    return AlbumView.mostPlayed.sorted(owned, rotation: rotation).first
                }
                return await AppleMusic.shared.featuredAlbum(forArtist: artist.ratingKey)
            }
        }
        var found: [PlexAlbum] = []
        for ask in asks {
            if let album = await ask.value { found.append(album) }
        }
        return found
    }

    /// The strip's tiles: nothing vetoed, and under Downloaded only the
    /// pool's own rule.
    private var suggestionItems: [Item] {
        let downloadableArtists = downloadedOnly ? Set(browsableArtists.map(\.ratingKey)) : nil
        return suggestions.compactMap { suggestion -> Item? in
            switch suggestion {
            case .artist(let artist):
                guard downloadableArtists?.contains(artist.ratingKey) ?? true else { return nil }
                let item = item(artist: artist)
                // One the library has nothing by says where it is from.
                guard artist.isAppleMusic, !artists.contains(where: { $0.ratingKey == artist.ratingKey }) else { return item }
                return Item(pick: item.pick, subtitle: "Apple Music", vetoed: item.vetoed)
            case .album(let album):
                guard !downloadedOnly || model.downloads.hasDownloads(album) else { return nil }
                return item(album: album)
            }
        }
        .filter { !$0.vetoed }
    }

    /// A row like the picks, each tile a pick at a tap; ghosts of the
    /// tiles while the first batch is on its way.
    @ViewBuilder private var suggestionStrip: some View {
        let items = suggestionItems
        let round = kind == .artist
        let tile: CGFloat = round ? 88 : 104
        if needle.isEmpty, !items.isEmpty || suggestionsLoading {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Suggestions").font(.headline)
                    Text("More like your picks")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, Self.margin)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        if items.isEmpty {
                            ForEach(0..<6, id: \.self) { _ in
                                SuggestionGhost(round: round).frame(width: tile)
                            }
                        } else {
                            ForEach(items) { item in
                                let isSelected = draft.contains(item.id)
                                Button {
                                    if !isSelected { suggested.insert(item.id) }
                                    draft.toggle(item.pick)
                                } label: {
                                    MixTile(item: item, selected: isSelected, url: model.library?.artworkURL(item.thumb))
                                        .frame(width: tile)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(isSelected ? "Remove \(item.title)" : "Add \(item.title)")
                                .contextMenu { menu(for: item) }
                            }
                        }
                    }
                    .padding(.horizontal, Self.margin)
                    .padding(.vertical, 4)
                }
                .scrollDisabled(items.isEmpty)
                .accessibilityLabel(items.isEmpty ? "Loading suggestions" : "Suggestions")
            }
            .padding(.top, 10)
            .padding(.bottom, 4)
            .transition(.opacity)
        }
    }

    /// A tile's outline while its suggestion loads: the art's shape and
    /// a bar for the name, breathing.
    private struct SuggestionGhost: View {
        let round: Bool
        @State private var dim = false

        var body: some View {
            VStack(alignment: round ? .center : .leading, spacing: round ? 8 : 6) {
                Group {
                    if round { Circle().fill(.quaternary) } else { RoundedRectangle(cornerRadius: 8).fill(.quaternary) }
                }
                .aspectRatio(1, contentMode: .fit)
                Capsule().fill(.quaternary).frame(width: 56, height: 9).padding(.vertical, 3)
                // An album tile has its artist under the title.
                if !round { Capsule().fill(.quaternary).frame(width: 40, height: 7).padding(.vertical, 1) }
            }
            .frame(maxWidth: .infinity, alignment: round ? .center : .leading)
            .opacity(dim ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
        }
    }

    private func item(artist: PlexArtist) -> Item {
        Item(pick: MixPick(artist: artist), subtitle: nil,
             vetoed: hidden.artists.contains(artist.ratingKey), download: model.downloads.state(artist: artist.ratingKey))
    }

    /// A playlist is a mixed bag, so no veto hides it whole; offline it
    /// plays what was saved from it.
    private func item(playlist: PlexPlaylist) -> Item {
        Item(pick: MixPick(playlist: playlist), subtitle: playlist.subtitle, vetoed: false,
             unavailable: model.connection == .unreachable && !model.downloads.hasDownloads(playlist),
             download: model.downloads.state(playlist))
    }

    private var favoritesItem: Item {
        Item(pick: .favorites, subtitle: "Hearted tracks", vetoed: false,
             unavailable: model.connection == .unreachable && !model.isFavoritesPinned,
             download: model.downloads.favoritesState)
    }

    /// Under the album pool's Artists view the header names the artist, so
    /// the card shows the year instead; a pick always names its artist.
    private func item(album: PlexAlbum, showArtist: Bool = true) -> Item {
        Item(
            pick: MixPick(album: album),
            subtitle: album.subtitle(showArtist: showArtist),
            vetoed: hidden.hides(album),
            unavailable: model.connection == .unreachable && !model.downloads.hasDownloads(album),
            download: model.downloads.state(album)
        )
    }

    /// The album pool sectioned the way the main screen is. Search shows
    /// the flat ranked `rest` instead.
    private var poolGroups: [AlbumGroup] {
        memo("groups", key: poolInputs(albumSort)) {
            AlbumBrowse.groups(browsable, view: albumSort, hiding: hidden, rotation: rotation)
        }
    }

    /// What a pool's sort is made from. Read on every pass, so a redraw
    /// served from the memo still comes when any input changes.
    private func poolInputs(_ sort: AlbumView) -> BrowseInputs {
        BrowseInputs(catalog: revision, view: sort, hidden: hidden,
                     downloads: downloadedOnly ? model.downloads.generation : nil)
    }

    private var sortedAlbums: [PlexAlbum] {
        memo("albums", key: poolInputs(albumSort)) { albumSort.sorted(browsable, rotation: rotation) }
    }

    private var sortedArtists: [PlexArtist] {
        memo("artists", key: poolInputs(artistSort)) { artistSort.sorted(browsableArtists, rotation: rotation) }
    }

    /// The playlist pool under the Downloaded only filter: the ones with a
    /// saved item on disk, and the favorites once pinned.
    private var browsablePlaylists: [PlexPlaylist] {
        downloadedOnly ? model.playlists.filter { model.downloads.hasDownloads($0) } : model.playlists
    }

    /// The pool's kind, in sort order, minus what the vetoes hide. The
    /// favorites lead the playlists under every sort.
    private var pool: [Item] {
        switch kind {
        case .artist:
            sortedArtists.map { item(artist: $0) }.filter { !$0.vetoed }
        case .album:
            sortedAlbums.map { item(album: $0, showArtist: albumSort != .artist) }.filter { !$0.vetoed }
        case .playlist, .favorites:
            (downloadedOnly && !model.isFavoritesPinned ? [] : [favoritesItem])
                + playlistSort.sorted(browsablePlaylists).map { item(playlist: $0) }
        }
    }

    /// The pool narrowed by the search pill; picks stay in place, checked.
    private func rest(_ pool: [Item]) -> [Item] {
        guard !needle.isEmpty else { return pool }
        switch kind {
        case .artist, .playlist, .favorites:
            return pool.filter { $0.title.localizedCaseInsensitiveContains(needle) }
        case .album:
            let ranked = AlbumBrowse.search(browsable, query: needle, view: albumSort, hiding: hidden, rotation: rotation).map(\.ratingKey)
            let byKey = Dictionary(pool.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            return ranked.compactMap { byKey[$0] }
        }
    }

    private var hiddenCount: HiddenCount {
        switch kind {
        case .artist: HiddenCount(artists: artists.filter { hidden.artists.contains($0.ratingKey) }.count)
        case .album: .over(albums, hidden: hidden)
        case .playlist, .favorites: HiddenCount()
        }
    }

    private static let margin: CGFloat = 16
    /// Where a search scrolls to: the controls over the pool.
    private static let poolAnchor = "pool"
    /// Same floor as the album browser: wider tiles on a regular width.
    private var columns: [GridItem] {
        BrowseTile.columns(forWidth: width)
    }

    var body: some View {
        let editing = draft.editing.flatMap { model.shortcut($0) }
        let poolItems = pool
        let shown = rest(poolItems)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    AlbumBrowserControls(model: model, artists: byArtist, view: sort, layout: $layout,
                                         scope: subject.scope, subject: $subject, downloadedOnly: $wantsDownloadedOnly)
                        .padding(.top, 8)
                        .id(Self.poolAnchor)
                    HiddenLine(model: model, count: hiddenCount, downloadedOnly: downloadedOnly)
                        .padding(.init(top: 6, leading: Self.margin, bottom: 6, trailing: Self.margin))
                    suggestionStrip
                    // In the stack rather than an overlay, so it sits under
                    // the picks and the controls instead of over them.
                    if loaded, shown.isEmpty, !needle.isEmpty {
                        ContentUnavailableView.search(text: needle)
                            .frame(maxWidth: .infinity)
                            .padding(.init(top: 32, leading: Self.margin, bottom: 0, trailing: Self.margin))
                    } else if loaded, poolItems.isEmpty {
                        ContentUnavailableView("Nothing to mix", systemImage: subject.systemImage)
                            .frame(maxWidth: .infinity)
                            .padding(.init(top: 32, leading: Self.margin, bottom: 0, trailing: Self.margin))
                    } else if kind == .album && needle.isEmpty {
                        ForEach(poolGroups) { group in
                            Section {
                                items(group.albums.map { item(album: $0, showArtist: albumSort != .artist) })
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
                    } else {
                        items(shown)
                            .padding(.init(top: 14, leading: Self.margin, bottom: 10, trailing: Self.margin))
                    }
                }
            }
            // A query brings the pool up under the bar. With only a few
            // results the scroll stops at the end of the content, which the
            // keyboard's margin below leaves just clear of the search pill.
            .onChange(of: needle) { _, needle in
                guard !needle.isEmpty else { return }
                withAnimation(.snappy) { proxy.scrollTo(Self.poolAnchor, anchor: .top) }
            }
        }
        .parchment()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .scrollDismissesKeyboard(.immediately)
        .scrollEdgeEffectStyle(.soft, for: .top)
        // Room for the floating pills, the mix bar's two rows, and the
        // keyboard under them.
        .contentMargins(.bottom, (editing == nil ? 150 : 100) + (keyboard.isUp ? keyboard.height : 0), for: .scrollContent)
        .overlay {
            if !loaded {
                ProgressView()
            }
        }
        .navigationTitle(editing.map { "Edit \($0.name)" } ?? "Mix")
        .navigationSubtitle(editing == nil ? "" : "Tap to add or remove")
        .navigationBarTitleDisplayMode(.inline)
        // Editing is a mode with its own way out: back would leave it
        // unclear whether the change was kept.
        .navigationBarBackButtonHidden(editing != nil)
        .toolbar {
            if editing != nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { draft.endEditing() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") { draft.saveEdit(model) }
                        .disabled(draft.picks.isEmpty)
                        .tint(Color.mix)
                }
            }
        }
        .stripAirPlay()
        // On a wide pool the picks dock beside the grid, covering none of
        // it; the page's own Cancel and Save stand for the sheet's. An
        // overlay with the pool's margin rather than a safe-area inset,
        // which reached the host and took the Now Playing column away.
        .contentMargins(.trailing, docked && draft.reviewing ? Self.panelWidth : 0, for: .scrollContent)
        .overlay(alignment: .trailing) {
            if docked, draft.reviewing {
                panel
            }
        }
        // Otherwise a sheet. Handed the environment explicitly: a Mac
        // window crossing the compact/regular line re-hosts an open sheet
        // without it.
        .sheet(isPresented: sheetShown) {
            Group {
                if draft.editing != nil {
                    MixEditSheet(model: model)
                } else {
                    MixReviewSheet(model: model)
                }
            }
                .environment(draft)
                .environment(player)
                .environment(nowPlaying)
                .environment(navigator)
        }
        .onAppear {
            draft.building = true
            query = ""
            // A pinned mix opens its editor; otherwise the last picks are
            // waiting. An editor left some other way than its buttons (the
            // stack reset under it) is given up here.
            if !routeApplied, let id = route.mixID, let mix = model.shortcut(id) {
                draft.beginEditing(mix)
            } else if route.mixID == nil, draft.editing != nil {
                draft.endEditing()
            }
            if draft.editing == nil, !routeApplied, draft.picks.isEmpty, Self.developmentSelection == nil {
                draft.picks = MixDraft.saved(model)
            }
            routeApplied = true
        }
        .onDisappear { draft.building = false }
        // The editor's Save or Cancel, from the toolbar or the sheet: back
        // to where it was opened from.
        .onChange(of: draft.editing) { old, new in
            if route.mixID != nil, old != nil, new == nil { dismiss() }
        }
        .onChange(of: draft.picks) { draft.save(model) }
        .task(id: suggestionInputs) { await loadSuggestions() }
        .task(id: model.libraryRevision) {
            await load()
            #if DEBUG
            // Once: the task runs again on every revision.
            if !hooked, !albums.isEmpty, let ids = Self.developmentSelection {
                hooked = true
                draft.picks = ids.compactMap(developmentPick)
                draft.reviewing = ProcessInfo.processInfo.environment["CTUNES_DEV_MIX_REVIEW"] != nil && !draft.picks.isEmpty
                if ProcessInfo.processInfo.environment["CTUNES_DEV_AUTOPLAY"] != nil {
                    // The pool opens from disk before the server answers;
                    // playing then reads as offline.
                    for _ in 0..<40 where model.library?.isConnected != true {
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    draft.play(ProcessInfo.processInfo.environment["CTUNES_DEV_MIX_MODE"] == "albums" ? .mixAlbums : .shuffle,
                               actions: actions)
                }
            }
            #endif
        }
        .refreshable { await load() }
    }

    private var actions: LibraryActions {
        LibraryActions(model: model, player: player, nowPlaying: nowPlaying, navigator: navigator)
    }

    /// Wide enough to keep the picks beside the pool rather than in a
    /// sheet over it: an iPad or a Mac window.
    private var docked: Bool { width >= 700 }
    private static let panelWidth: CGFloat = 360

    private var sheetShown: Binding<Bool> {
        Binding { draft.reviewing && !docked } set: { draft.reviewing = $0 }
    }

    /// The sheet's content as a column: the editor's form, or the picks
    /// with their play buttons.
    private var panel: some View {
        @Bindable var draft = draft
        return Group {
            if draft.editing != nil {
                MixForm(model: model, picks: draft.picks, name: $draft.editName, style: $draft.editStyle) { pick in
                    draft.toggle(pick)
                }
            } else {
                MixReviewSheet(model: model)
                    .parchment()
            }
        }
        .frame(width: Self.panelWidth)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .leading) { Divider().ignoresSafeArea() }
    }

    #if DEBUG
    /// A `kind:key` from the dev hook as a pick from the loaded pool.
    private func developmentPick(_ id: String) -> MixPick? {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch MixPickKind(rawValue: parts[0]) {
        case .artist: return artists.first { $0.ratingKey == parts[1] }.map(MixPick.init(artist:))
        case .album: return albums.first { $0.ratingKey == parts[1] }.map(MixPick.init(album:))
        case .playlist: return model.playlists.first { $0.ratingKey == parts[1] }.map(MixPick.init(playlist:))
        case .favorites: return .favorites
        case nil: return nil
        }
    }
    #endif

    /// The fetch: on appear, on a library swap, and on pull to refresh.
    /// Both lists every time, since picks of either kind can be waiting.
    private func load() async {
        guard let library = model.library else { return }
        async let plays = library.playHistory(inSection: section.key, since: .now - Rotation.window)
        async let artistList = library.artists(inSection: section.key)
        albums = (try? await library.albums(inSection: section.key)) ?? []
        byArtist = AlbumBrowse.groups(albums, view: .artist)
        artists = (try? await artistList) ?? []
        revision += 1
        loaded = true
        let history = (try? await plays) ?? []
        rotation = Rotation(history: history, albums: albums)
        revision += 1
    }

    @ViewBuilder private func items(_ items: [Item]) -> some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(items) { item in
                    let isSelected = draft.contains(item.id)
                    self.item(item, selected: isSelected) {
                        MixTile(item: item, selected: isSelected, url: model.library?.artworkURL(item.thumb))
                    }
                }
            }
        case .list:
            BrowseList(items: items) { item in
                let isSelected = draft.contains(item.id)
                BrowseRow(url: model.library?.artworkURL(item.thumb), round: item.kind == .artist,
                          placeholder: Self.placeholder(for: item.kind),
                          art: item.kind == .favorites ? AnyView(FavoritesArt(size: BrowseRow<EmptyView, EmptyView>.artSize, corner: 6)) : nil,
                          title: item.title,
                          subtitle: item.subtitle, download: item.download, dimmed: item.vetoed || item.unavailable, showsMore: false) {
                    draft.toggle(item.pick)
                } accessory: {
                    // A pick's check, or the plus that adds one.
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(Color.mix) : AnyShapeStyle(.secondary))
                } menu: {
                    menu(for: item)
                }
                .accessibilityLabel(isSelected ? "Remove \(item.title)" : "Add \(item.title)")
                .accessibilityHint(item.vetoed ? "Hidden for a listener, so it won't be played" : "")
            }
        }
    }

    /// One tile: a tap toggles it, a long press gets the same menu the
    /// tile has elsewhere.
    private func item(_ item: Item, selected isSelected: Bool, @ViewBuilder label: () -> some View) -> some View {
        Button { draft.toggle(item.pick) } label: { label() }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Remove \(item.title)" : "Add \(item.title)")
            .accessibilityHint(item.vetoed ? "Hidden for a listener, so it won't be played" : "")
            .contextMenu { menu(for: item) }
    }

    /// The glyph while there is no image: a heart for the favorites, a
    /// list for a playlist without a composite yet.
    fileprivate static func placeholder(for kind: MixPickKind) -> String {
        switch kind {
        case .favorites: "heart.fill"
        case .playlist: "music.note.list"
        case .artist: "music.microphone"
        case .album: "music.note"
        }
    }

    /// A suggested album the pool doesn't hold: the catalog's.
    private func suggestedAlbum(_ key: String) -> PlexAlbum? {
        for case .album(let album) in suggestions where album.ratingKey == key { return album }
        return nil
    }

    @ViewBuilder private func menu(for item: Item) -> some View {
        switch item.kind {
        case .artist:
            ArtistMenu(model: model, ratingKey: item.key, title: item.title, showMixer: false)
        case .album:
            if let album = albums.first(where: { $0.ratingKey == item.key }) ?? suggestedAlbum(item.key) {
                AlbumMenu(model: model, album: album, showMixer: false)
            }
        case .playlist:
            if let playlist = model.playlists.first(where: { $0.ratingKey == item.key }) {
                PlaylistMenu(model: model, playlist: playlist, showMixer: false)
            }
        case .favorites:
            FavoritesMenu(model: model, showMixer: false)
        }
    }

    private struct MixTile: View {
        let item: Item
        let selected: Bool
        let url: URL?

        private var round: Bool { item.kind == .artist }
        private var favorites: Bool { item.kind == .favorites }

        var body: some View {
            // The browse root's spacing: 6 under a cover, 8 under a portrait.
            VStack(alignment: round ? .center : .leading, spacing: round ? 8 : 6) {
                art
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.pillInk)
                                .frame(width: 24, height: 24)
                                .background(Color.mix, in: .circle)
                                .overlay(Circle().stroke(Color.parchmentTop, lineWidth: 2))
                                .padding(round ? 2 : 6)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                VStack(alignment: round ? .center : .leading, spacing: 1) {
                    Text(item.title)
                        .font(.footnote)
                        .lineLimit(1)
                    if let subtitle = item.subtitle {
                        Text(subtitle)
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: round ? .center : .leading)
            }
            .frame(maxWidth: .infinity)
            .opacity(item.vetoed || item.unavailable ? 0.4 : 1)
            .contentShape(.rect)
        }

        private var ring: Color { .mix }

        @ViewBuilder private var art: some View {
            if round {
                Artwork(url: url, size: nil, corner: 8)
                    .clipShape(.circle)
                    .artworkShadow()
                    .overlay(alignment: .bottomTrailing) {
                        // Pulled in toward the rim, where a circle has room;
                        // a pick's check takes its place.
                        if !selected { DownloadBadge(state: item.download).padding(4) }
                    }
                    .overlay {
                        if selected {
                            Circle().stroke(ring, lineWidth: 3)
                        }
                    }
            } else {
                Group {
                    if favorites {
                        FavoritesArt(size: nil, corner: 8)
                    } else {
                        Artwork(url: url, size: nil, corner: 8, placeholder: MixBuilderView.placeholder(for: item.kind))
                    }
                }
                .artworkShadow()
                .overlay(alignment: .bottomTrailing) {
                    if !selected { DownloadBadge(state: item.download) }
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 8).stroke(ring, lineWidth: 3)
                    }
                }
            }
        }
    }
}

/// A play action as a raised card. Shared with the Favorites page, whose
/// Play and Shuffle pair reads the same way.
struct MixActionCard: View {
    let systemImage: String
    let title: String
    /// Nil for the side-by-side pair, where the title has the width.
    let subtitle: String?
    let enabled: Bool
    let loading: Bool
    /// The icon and its disc: the page's own color, or nil for the art's
    /// accent on a page that has one and the amber otherwise.
    let tint: Color?
    let action: () -> Void
    @Environment(\.artworkAccent) private var artworkAccent

    /// Title-only cards share a row, so they tighten up.
    private var compact: Bool { subtitle == nil }

    var body: some View {
        let tint = tint ?? artworkAccent ?? .accentText
        Button(action: action) {
            HStack(spacing: compact ? 10 : 14) {
                Image(systemName: systemImage)
                    .font(compact ? .body.weight(.medium) : .title3.weight(.medium))
                    .foregroundStyle(enabled ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
                    .frame(width: compact ? 36 : 44, height: compact ? 36 : 44)
                    .background(enabled ? AnyShapeStyle(tint.opacity(0.16)) : AnyShapeStyle(.fill.tertiary), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(enabled ? .primary : .secondary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if loading {
                    ProgressView()
                }
            }
            .padding(compact ? 12 : 14)
            .glassCard()
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
