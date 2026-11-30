import PlexKit
import SwiftUI

/// One album's page. **An Apple Music album is the same page**: the
/// tracks come from the catalog, the header says where it is from, and
/// what only the library can do (download, heart, the listeners, a
/// recent mix) is left off.
struct TracksView: View {
    let model: AppModel
    let album: PlexAlbum
    /// The stack's path, for pushing the artist page by hand: a
    /// NavigationLink in the header row would make the whole row a link.
    @Binding var path: NavigationPath
    @Environment(AudioPlayer.self) private var player

    @State private var tracks: [PlexTrack] = []
    @State private var loaded = false
    /// An Apple Music album as the catalog has it: the route may carry
    /// only its key and title (a song's Go to Album).
    @State private var catalogAlbum: PlexAlbum?
    private var isAppleMusic: Bool { album.isAppleMusic }
    /// "1969 · 10 songs" beside the source in the header.
    private var appleMusicDetail: String? {
        let known = catalogAlbum ?? album
        let count = tracks.isEmpty ? known.leafCount : tracks.count
        let parts = [known.year.map(String.init), count.map { "\($0) song\($0 == 1 ? "" : "s")" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// The hidden picker the strip's AirPlay item taps.
    @State private var routePicker = RoutePickerHandle()
    /// Whether the action cards are on screen; once they scroll away the
    /// toolbar takes over with icon-only copies.
    @State private var actionsVisible = true
    @State private var scrollPosition = ScrollPosition()
    /// The cards' icons in the bar: once the cards scroll away, or under
    /// a vertical bar, where the strip holds them from the start and the
    /// page shows no cards at all.
    private var iconsInBar: Bool { !actionsVisible || navigator.hasVerticalBar }
    @Environment(NowPlayingPresentation.self) private var nowPlaying
    @Environment(LibraryNavigator.self) private var navigator

    private var offline: Bool { model.library.map { !$0.isConnected } ?? false }
    /// Whether the debug hooks have run, so a revision re-run doesn't
    /// start playback again.
    @State private var hooked = false
    /// The cover's centre, which a centred title sits over.
    @State private var coverMidX: CGFloat?
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var hidden: VetoSet { model.roster.hidden }
    private var scope: VetoScope { VetoScope(album: album) }

    /// Debug hooks so playback can be started and inspected in a simulator,
    /// where there is no way to tap a row.
    private static var autoPlay: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CTUNES_DEV_AUTOPLAY"] != nil
        #else
        false
        #endif
    }
    /// `last` starts on the final track a few seconds from its end, so the
    /// queue runs out almost immediately.
    private static var autoPlayLast: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CTUNES_DEV_AUTOPLAY"] == "last"
        #else
        false
        #endif
    }
    /// `end` starts on the first track a few seconds from its end, so the
    /// transition to the next track happens almost immediately.
    private static var autoPlayNearEnd: Bool {
        #if DEBUG
        autoPlayLast || ProcessInfo.processInfo.environment["CTUNES_DEV_AUTOPLAY"] == "end"
        #else
        false
        #endif
    }
    /// `skip` starts on the first track and skips to the next 8s in.
    private static var autoSkip: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CTUNES_DEV_AUTOPLAY"] == "skip"
        #else
        false
        #endif
    }
    private static var autoShowNowPlaying: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CTUNES_DEV_NOWPLAYING"] == "1"
        #else
        false
        #endif
    }
    /// Appends the album to the queue a second time, so Up Next is populated
    /// with duplicate tracks — the case the queue's entry ids exist for.
    private static var autoEnqueue: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CTUNES_DEV_ENQUEUE"] == "1"
        #else
        false
        #endif
    }
    /// Pins the album once its tracks load, so the download badge and the
    /// files under Application Support can be checked in a simulator:
    /// `1` the album, `artist` its artist, `track` its first track.
    private static var autoPin: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["CTUNES_DEV_PIN"]
        #else
        nil
        #endif
    }

    /// Tracks grouped by disc, in playback order. `offset` indexes the flat
    /// `tracks` array so a tap can start the whole album from that row.
    private var discs: [(number: Int?, rows: [(offset: Int, track: PlexTrack)])] {
        var result: [(number: Int?, rows: [(offset: Int, track: PlexTrack)])] = []
        for (offset, track) in tracks.enumerated() {
            if let last = result.indices.last, result[last].number == track.parentIndex {
                result[last].rows.append((offset, track))
            } else {
                result.append((track.parentIndex, [(offset, track)]))
            }
        }
        return result
    }

    var body: some View {
        let discs = discs
        // A ScrollView, not a List: in a List a context menu on any part
        // of a row is the row's, so a long press on the cover lit up the
        // whole header, controls and all. Favorites keeps its List for the
        // swipe.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                    // Half folded, the cover and cards fill the top half
                    // and the tracks start under the crease.
                    .fillsToCrease(above: 8, below: 4)
                    .padding(.init(top: 8, leading: Self.margin, bottom: 4, trailing: Self.margin))
                ForEach(Array(discs.enumerated()), id: \.offset) { _, disc in
                    if discs.count > 1, let number = disc.number {
                        Text(verbatim: "Disc \(number)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.init(top: 20, leading: Self.margin, bottom: 4, trailing: Self.margin))
                    }
                    ForEach(disc.rows, id: \.track.id) { offset, track in
                        row(track, at: offset)
                        Divider().padding(.leading, Self.margin + 36)
                    }
                }
            }
        }
        .readsCrease()
        .artworkBackground(artworkURL)
        .scrollPosition($scrollPosition)
        // Past the cover and the cards.
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 320
        } action: { _, scrolledPast in
            withAnimation(.snappy) { actionsVisible = !scrolledPast }
        }
        .overlay {
            if !loaded {
                LoadingPlaceholder(model: model)
            } else if isAppleMusic, tracks.isEmpty {
                ContentUnavailableView("Couldn't Load This Album", systemImage: AppleMusicMark.symbol,
                                       description: Text("Apple Music didn't answer. Pull down to try again."))
            }
        }
        .navigationTitle(album.title)
        // Same edge as the browse root; see MusicView for why not `.hard`.
        .scrollEdgeEffectStyle(.soft, for: .top)
        // Room to scroll the last row clear of the floating bottom pills.
        .contentMargins(.bottom, 84, for: .scrollContent)
        .navigationBarTitleDisplayMode(.inline)
        .hostsRoutePicker(routePicker, when: navigator.hasVerticalBar)
        .toolbar {
            // The title bar carries the artist under the title, and opens
            // their page: the native subtitle is plain text, so this is a
            // title item drawn to match it, without the glass. `.title`
            // rather than `.principal`, which centres it where the native
            // title sits at the leading edge.
            // Under the Duo's strip, `.principal`, centred over the cover
            // (`LibraryNavigator.centersTitle(overArt:)`).
            if let artist = album.parentTitle {
                if navigator.centersTitle(overArt: true) {
                    ToolbarItem(placement: .principal) {
                        titleBlock(artist: artist)
                            .centred(onX: coverMidX)
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .title) {
                        titleBlock(artist: artist)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            // Under a vertical bar, AirPlay right under back.
            StripAirPlayItem(picker: routePicker, shown: navigator.hasVerticalBar)
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    albumMenu
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
            // The cards' actions follow you down the list as icons.
            if iconsInBar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Play", systemImage: "play.fill", action: play)
                        .disabled(playableTracks.isEmpty)
                    Button("Shuffle", systemImage: "shuffle", action: shuffle)
                        .disabled(playableTracks.isEmpty)
                }
            }
        }
        // Keyed on the revision: a list landing from the server, or a
        // library switch, reads again from the saved copies.
        .task(id: model.libraryRevision) {
            await load()
            guard let library = model.library else { return }
            // The hooks below drive the simulator once; the task runs
            // again on every revision.
            guard !tracks.isEmpty, !hooked else { return }
            hooked = true
            if Self.autoPlay {
                let start = Self.autoPlayLast ? tracks.count - 1 : 0
                player.play(tracks, startingAt: start, library: library)
                if Self.autoPlayNearEnd, let seconds = tracks[start].durationSeconds {
                    // Let the item become ready before seeking near its end.
                    try? await Task.sleep(for: .seconds(2))
                    player.seek(to: max(0, seconds - 4))
                }
                if Self.autoSkip {
                    // A skip mid-track, while the server is still serving
                    // the first one: the transition the end hook can't reach.
                    try? await Task.sleep(for: .seconds(8))
                    player.next()
                }
                if Self.autoShowNowPlaying { nowPlaying.isShown = true }
            }
            if Self.autoEnqueue, !tracks.isEmpty {
                player.addToQueue(tracks, library: library)
            }
            #if DEBUG
            // `queue` puts two sample Apple Music songs after the playing
            // track, so Up Next shows the two sources side by side.
            if ProcessInfo.processInfo.environment["CTUNES_DEV_APPLE_MUSIC"] == "queue", !isAppleMusic, !tracks.isEmpty {
                let sample = AppleMusic.Sample.search(album.parentTitle ?? "Sample", owned: .init(), artists: AppRuntime.shared.catalog.artists)
                player.playNext(Array(sample.songs.prefix(2)), library: library)
            }
            #endif
            #if DEBUG
            if let y = ProcessInfo.processInfo.environment["CTUNES_DEV_SCROLL"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(1))
                scrollPosition.scrollTo(y: y)
            }
            #endif
        }
        .refreshable { await load() }
    }

    private static let margin: CGFloat = 16

    /// The album's own menu, which knows the source by the key.
    private var albumMenu: some View {
        AlbumMenu(model: model, album: catalogAlbum ?? album, tracks: tracks, showAlbum: false)
    }

    private func load() async {
        if isAppleMusic {
            // An album in the Apple Music library is read like any other,
            // through the merged library, with only the songs added. One
            // the library lacks (a search result, the shelf) is the
            // catalog's page, which also fills in the header.
            if !(await AppleMusic.shared.libraryAlbums()).contains(where: { $0.ratingKey == album.ratingKey }),
               let page = try? await AppleMusic.shared.page(for: album, artists: AppRuntime.shared.catalog.artists) {
                catalogAlbum = page.album
            }
            if let fetched = try? await model.library?.tracks(inAlbum: album.ratingKey) { tracks = fetched }
            loaded = true
            return
        }
        guard let library = model.library else { return }
        // The library answers from its saved copy and asks the server
        // behind it; a miss it can't fetch leaves the page as it is.
        if let fetched = try? await library.tracks(inAlbum: album.ratingKey) {
            tracks = fetched
        }
        loaded = true
        // Locked, an album already down is asked for again, as a tap on
        // its cover's arrow would: the offer goes up.
        if let pin = Self.autoPin, library.isConnected, !tracks.isEmpty,
           !model.downloads.isPinned(album) || model.downloads.locked {
            switch pin {
            case "artist":
                if let key = album.parentRatingKey {
                    await model.downloadArtist(key: key, title: album.parentTitle ?? "")
                }
            case "track":
                model.downloads.pin([tracks[0]], library: library)
            default:
                model.downloads.pin(album, tracks: tracks, section: model.selectedSection?.key ?? "", library: library)
            }
        }
        // The header already fetches the album cover at 900, the size Now
        // Playing and the lock screen ask for too; warm the same size for
        // any track that carries its own art so they open without a
        // network round trip.
        for thumb in Set(tracks.compactMap(\.thumb)) where thumb != album.thumb {
            ImageLoader.shared.prewarm(library.artworkURL(thumb, size: 900))
        }
    }

    /// Fall back to the tracks' art: a track's thumb is its album's, so
    /// this covers an album record with no thumb of its own (which is
    /// also what the CTUNES_DEV_ALBUM hook produces).
    private var artworkURL: URL? {
        model.library?.artworkURL(album.thumb ?? tracks.first?.thumb, size: 900)
    }

    /// The grid tile's size of the same cover, already in memory when the
    /// page was opened from a tile.
    private var tileArtworkURL: URL? {
        model.library?.artworkURL(album.thumb ?? tracks.first?.thumb)
    }


    /// Title over the artist, the artist tappable. Sized like the bar's own
    /// title and subtitle so it reads as the native pair.
    private func titleBlock(artist: String) -> some View {
        Button {
            if let key = album.parentRatingKey {
                path.append(ArtistRoute(ratingKey: key, title: artist))
            }
        } label: {
            // On a compact width the bar centres the title at rest and moves
            // it to the leading edge once the cards' icons scroll in; on a
            // regular one (the Duo open upright, an iPad) it is at the
            // leading edge from the start. The two lines follow.
            // A `.title` item sits ~5pt further in than the native title
            // does at the leading edge; pulled back to the artist page's.
            let leading = !navigator.centersTitle(overArt: true) && (iconsInBar || sizeClass == .regular)
            BarTitle(title: album.title, subtitle: artist, alignment: leading ? .leading : .center)
                .offset(x: leading ? -5 : 0)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(album.parentRatingKey == nil)
        .accessibilityLabel("\(album.title), open \(artist)")
    }

    private var header: some View {
        let state = model.downloads.state(album)
        return VStack(spacing: 12) {
            // The cover carries the download mark the grid tiles do, or
            // an arrow that starts the download; a tap does what the mark
            // shows, and the menu is a long press away.
            Artwork(url: artworkURL, size: 240, corner: 12, fallback: tileArtworkURL)
                .artworkShadow()
                .reportsMidX($coverMidX)
                .overlay(alignment: .bottomTrailing) {
                    // Nothing of Apple Music's can be kept on the phone.
                    if !isAppleMusic {
                        DownloadOverlay(state: state, offline: offline) {
                            guard let library = model.library, !tracks.isEmpty else { return }
                            model.downloads.pin(album, tracks: tracks, section: model.selectedSection?.key ?? "", library: library)
                        } remove: {
                            model.downloads.unpin(album)
                        }
                    }
                }
                .contextMenu { albumMenu }
                .padding(.bottom, 8)
            // The page's one statement of its source; the rows under it
            // are all the same and carry no mark.
            if isAppleMusic { AppleMusicLabel(detail: appleMusicDetail) }
            HiddenRightNowLabel(model: model, scope: scope)
            // Under a vertical bar the strip has these from the start.
            if !navigator.hasVerticalBar {
                HStack(spacing: 12) {
                    MixActionCard(systemImage: "play.fill", title: "Play", subtitle: nil,
                                  enabled: !playableTracks.isEmpty, loading: false, tint: nil, action: play)
                    MixActionCard(systemImage: "shuffle", title: "Shuffle", subtitle: nil,
                                  enabled: !playableTracks.isEmpty, loading: false, tint: nil, action: shuffle)
                }
                .padding(.top, 8)
            }
            if case .complete(let count) = state, count > 0 {
                Text("\(count) track\(count == 1 ? "" : "s") can't be downloaded")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ track: PlexTrack, at index: Int) -> some View {
        let favorite = model.isFavorite(track)
        // Offline, a row with no file has nothing to play; a file left in
        // the cache root from an earlier play counts.
        let playable = model.downloads.canPlay(track)
        // A track a listening rider vetoed on its own: still a row, dimmed
        // and named, since the album was opened on purpose. A veto on the
        // whole album or artist is the header's to explain.
        let hiddenFor = model.roster.active.filter { $0.vetoes(.track(track.ratingKey)) }
        // The ··· sits beside the tappable part rather than inside it, so
        // its tap is never also a tap on the row. The menu it opens is the
        // long press's, minus Go to Album: this is the album.
        return HStack(spacing: 4) {
            Button {
                guard let library = model.library, playable else { return }
                // The album from this row, minus the other hidden tracks.
                let queue = tracks.filter { $0.id == track.id || !hidden.hides($0, within: .album) }
                player.play(queue, startingAt: queue.firstIndex { $0.id == track.id } ?? 0, library: library)
                nowPlaying.isShown = true
            } label: {
                HStack(spacing: 12) {
                    Text(track.index.map(String.init) ?? "–")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                        if let artist = track.trackArtist {
                            Text(artist)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !hiddenFor.isEmpty {
                            Label("Hidden for \(ListenerRoster.joinNames(hiddenFor.map(\.name)))", systemImage: "eye.slash")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    // Both marks keep their slot when off, so the duration column
                    // doesn't shift as hearts and files come and go.
                    TrackDownloadGlyph(state: model.downloads.state(track))
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(Color.heart)
                        .opacity(favorite ? 1 : 0)
                        .accessibilityHidden(!favorite)
                    if let seconds = track.durationSeconds {
                        Text(Self.duration(seconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .opacity(!playable ? 0.35 : hiddenFor.isEmpty ? 1 : 0.5)
            .foregroundStyle(player.currentTrack?.id == track.id ? AnyShapeStyle(Color.accentText) : AnyShapeStyle(.primary))
            MoreButton { TrackMenu(model: model, track: track, placement: .list(siblings: tracks), showAlbum: false) }
        }
        .padding(.init(top: 8, leading: Self.margin, bottom: 8, trailing: Self.margin - 4))
        .rowContextMenu { TrackMenu(model: model, track: track, placement: .list(siblings: tracks), showAlbum: false) }
        // The heart without the menu, as Favorites unfavorites. Hearts are
        // read-only offline.
        .rowSwipe(!model.canFavorite(track) ? nil : RowSwipe(
            title: favorite ? "Unfavorite" : "Favorite",
            systemImage: favorite ? "heart.slash" : "heart",
            tint: .heart
        ) {
            Task { await model.toggleFavorite(track) }
        })
    }


    /// Play and Shuffle skip the tracks hidden on their own; the album
    /// itself plays even when a listener hides all of it, since the page
    /// was opened on purpose.
    private var playableTracks: [PlexTrack] {
        tracks.filter { !hidden.hides($0, within: .album) && model.downloads.canPlay($0) }
    }

    private func play() {
        guard let library = model.library, !playableTracks.isEmpty else { return }
        player.play(playableTracks, startingAt: 0, library: library)
        model.recordMix([MixPick(album: album)], style: .play, player: player)
        nowPlaying.isShown = true
    }

    /// Spread-shuffled once at enqueue time, the same way Shuffle Favorites does it.
    private func shuffle() {
        guard let library = model.library, !playableTracks.isEmpty else { return }
        player.play(playableTracks.spreadShuffled(), startingAt: 0, library: library)
        model.recordMix([MixPick(album: album)], style: .shuffle, player: player)
        nowPlaying.isShown = true
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// "Hidden right now — Laura is listening" under the art, only while a
/// listening rider hides the page's item; "all of Radiohead is hidden for
/// Laura" when it is a wider veto doing it. The vetoes themselves are set
/// from the page's `···` menu (the Listeners submenu).
/// Nothing otherwise, so the header doesn't reserve a line for it.
struct HiddenRightNowLabel: View {
    let model: AppModel
    let scope: VetoScope

    var body: some View {
        let listening = model.roster.active.filter { $0.vetoes(scope.veto.target) || scope.covering($0) != nil }
        if !listening.isEmpty {
            let names = ListenerRoster.joinNames(listening.map(\.name))
            let verb = listening.count == 1 ? "is" : "are"
            let wider = listening.compactMap(scope.covering).first
            Label(
                wider.map { "Hidden right now — all of \($0.title) is hidden for \(names)" }
                    ?? "Hidden right now — \(names) \(verb) listening",
                systemImage: "eye.slash"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.fill.tertiary, in: .capsule)
            .transition(.opacity)
        }
    }
}

