import PlexKit
import SwiftUI

/// Whether Now Playing is on screen. One flag shared by every screen that
/// can open it, so the host lives in one place (`LibraryView`): a cover in
/// a narrow window, a trailing column beside the stack in a wide one.
@MainActor @Observable
final class NowPlayingPresentation {
    var isShown = false
    /// Set by the host from the window width, not the size class: a Mac
    /// window only turns compact a hair above its minimum width, and the
    /// column has to give way to the cover well before the window is
    /// that narrow.
    var isColumn = false

    /// Narrower than this and Now Playing is a presentation: the phone
    /// layout. An iPad is a column in landscape and a cover in portrait,
    /// where a column would leave two tiles across.
    static let columnThreshold: CGFloat = 960
    /// A window wider than it is tall takes the column from here. An
    /// iPhone Duo open in landscape is 951pt less the vertical bar's
    /// inset, about 850 usable, where two pages of 425 fit the browser's
    /// tiles two across; an 11" iPad's 834pt portrait is taller than wide
    /// and keeps the cover.
    static let wideColumnThreshold: CGFloat = 800

    /// Whether a window of this size shows the column. The host decides
    /// from its own size, and the cover from its own, since a full-screen
    /// presentation takes the host's view out of the window.
    static func wantsColumn(_ size: CGSize) -> Bool {
        size.width >= columnThreshold
            || (size.width > size.height && size.width >= wideColumnThreshold)
    }
}

/// How Now Playing is on screen. The cover pins the header and scrolls
/// only the queue; the phone and the column scroll the header away with
/// it.
enum NowPlayingStyle {
    /// A phone: a sheet, the header scrolling with the queue. Dragging it
    /// down closes it, as any sheet does.
    case phone
    /// Regular width but too narrow for the column: covers the stack, with
    /// a close button in its toolbar.
    case fullScreen
    /// Beside the stack in a wide window. Always there; nothing closes it.
    /// The phone's layout under a title, half the screen wide: the
    /// cover's split header beside the browser read as another screen.
    case column
}

struct NowPlayingView: View {
    let model: AppModel
    var style: NowPlayingStyle = .phone
    @Environment(AudioPlayer.self) private var player
    @Environment(NowPlayingPresentation.self) private var presentation
    @Environment(LibraryNavigator.self) private var navigator

    /// Which way the arrangement split its panes, from the environment
    /// inside the art pane; nil before it reports, and on iOS 27.0.
    @State private var paneAxis: Axis?
    /// The column's size, for the art's edge: a square that follows the
    /// row's width recurses in a List during a live resize on the Mac, so
    /// the column's art is sized from a measurement instead.
    @State private var columnSize: CGSize = .zero
    /// The hidden picker behind the strip's AirPlay button.
    @State private var routePicker = RoutePickerHandle()

    /// Edge to edge of the column, as on the phone, less the header's and
    /// the art block's margins, but no taller than 40% of the column: a
    /// Duo open in landscape is 669pt tall, and art the full 419pt width
    /// left nothing of the transport on screen; half the height still
    /// crowded it.
    private var columnArtEdge: CGFloat? {
        guard columnSize.width > 0 else { return nil }
        return min(columnSize.width - 56, columnSize.height * 0.4)
    }

    /// The art pane lays the names and title beside the art rather than
    /// under it: in a stacked split every art pane is wider than tall (a
    /// 475×270 strip at the head of the column), so the art takes the
    /// pane's height and the width is the text's. A side-by-side split
    /// gives a pane taller than wide and keeps the stack.
    private var namesBesideArt: Bool {
        guard style == .fullScreen else { return false }
        if #available(iOS 27.1, *) { return paneAxis != .horizontal }
        return false
    }

    /// The sheet on a screen whose bars run down a vertical strip (an
    /// iPhone Duo closed): AirPlay, the heart, repeat and shuffle go to
    /// the strip, and the art is sized so Up Next and half its first
    /// track are on screen under the transport.
    private var controlsInStrip: Bool { style == .phone && navigator.hasVerticalBar }
    /// The header's rhythm: tighter on the closed Duo's short screen.
    private var headerSpacing: CGFloat { controlsInStrip ? 16 : 24 }
    /// The art's edge in the closed Duo's sheet, leading under the names:
    /// as big as leaves Up Next's title and half a row showing, measured
    /// rather than fixed so a longer title or a taller screen is taken
    /// into account (`fitStripArt`).
    @State private var stripArtEdge: CGFloat = 150
    /// The list's visible height and the header's, for that fit.
    @State private var stripListHeight: CGFloat = 0
    @State private var stripListWidth: CGFloat = 0
    @State private var stripHeaderHeight: CGFloat = 0
    /// Up Next's title and half a row: what must show under the header.
    private static let upNextPeek: CGFloat = 44 + 32

    /// The art on show, at the size the header draws it; the background
    /// takes its color from the same file so it is never a second fetch.
    private var artworkURL: URL? {
        model.library?.artworkURL(player.currentTrack?.thumb, size: 900)
    }

    var body: some View {
        switch style {
        case .phone:
            if controlsInStrip {
                // A stack of its own, so the controls are toolbar items
                // and the strip takes them; no title, the art says it.
                NavigationStack {
                    scrollingList
                        .onScrollGeometryChange(for: CGSize.self) { geometry in
                            CGSize(width: geometry.containerSize.width,
                                   height: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom)
                        } action: { _, size in
                            stripListWidth = size.width
                            stripListHeight = size.height
                            fitStripArt()
                        }
                        .artworkBackground(artworkURL, mapped: true, scrollsAway: true)
                        .hostsRoutePicker(routePicker, when: true)
                        .toolbar { stripItems }
                        .navigationBarTitleDisplayMode(.inline)
                }
            } else {
                scrollingList
                    .artworkBackground(artworkURL, mapped: true, scrollsAway: true)
            }
        case .column:
            // The phone's screen beside the browser: the same hierarchy,
            // scrolling the same way, half the width, and no title: the
            // art says what it is. No navigation stack in the column
            // either: beside the browser's stack on an iPhone Duo a
            // second one reserved a trailing inset the width of the
            // vertical bar, about 85pt, though the bar sits beside the
            // browser, and the column's content ran 335pt wide in a 475pt
            // column.
            scrollingList
                .artworkBackground(artworkURL, mapped: true, scrollsAway: true)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    layoutLog.notice("column \(Int(size.width))×\(Int(size.height))")
                    columnSize = size
                }
        case .fullScreen:
            // The header lives outside the List on purpose. A List row whose
            // height follows the width (the art is a square of the cover)
            // recurses in UICollectionView's layout during a live window
            // resize on the Mac; a plain VStack does not. The queue rows are
            // fixed height, so they stay in a List and keep swipe to remove.
            // The cover's own stack, so its close button is a real
            // toolbar item.
            NavigationStack {
                panes
                    .artworkBackground(artworkURL, mapped: true)
                    .navigationTitle("Now Playing")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Hide Now Playing", systemImage: "xmark") { presentation.isShown = false }
                        }
                    }
            }
            // The cover gives way to the column itself: a full-screen
            // presentation takes the host's view out of the window, so
            // the host never measures the window turning wide. On an
            // iPhone Duo opened from its outer display to landscape the
            // cover stayed over the whole screen, the column never came,
            // and nothing but the × closed it.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if NowPlayingPresentation.wantsColumn(size) { presentation.isShown = false }
            }
        }
    }

    /// The header scrolling with the queue, Spotify-style, so Up Next gets
    /// the whole screen rather than whatever is left under the art.
    private var scrollingList: some View {
        List {
            Section {
                header
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            queueSection
        }
        .listStyle(.plain)
        #if DEBUG
        .modifier(QueueScrollHook(player: player))
        #endif
    }

    /// The cover's header: the art, then the transport over the queue. An
    /// arrangement rather than a plain stack: on an iPhone Duo half folded
    /// like a laptop the fold is a horizontal division, and the split puts
    /// the art on the top pane and the controls on the bottom one, by the
    /// hands. Flat, the split follows the shape: halves stacked in the
    /// portrait cover, side by side in a cover wider than it is tall.
    @ViewBuilder private var panes: some View {
        if #available(iOS 27.1, *) {
            ArrangementView {
                // Under half of a stacked split: in a 669pt cover that is
                // art of about 220 beside the names and two queue rows
                // under the transport; a tall cover caps the art at 400
                // anyway.
                // Stacked, the pane holds the track and its transport, a
                // little under half the screen, and Up Next gets the rest;
                // side by side the transport heads the queue's pane.
                VStack(spacing: 0) {
                    artPane
                    if namesBesideArt { controlsPane }
                }
                .splitArrangementLayoutRatio(idealHorizontal: 0.5, idealVertical: 0.45)
                .background {
                    SplitAxisProbe { paneAxis = $0 }
                }
            } secondary: {
                VStack(spacing: 0) {
                    if !namesBesideArt { controlsPane }
                    queueList
                }
            }
            .arrangementViewStyle(.split)
        } else {
            VStack(spacing: 0) {
                artPane
                controlsPane
                queueList
            }
        }
    }

    /// The queue on its own, under the pinned header.
    private var queueList: some View {
        List { queueSection }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // The transport above is the gap; the list's own top inset
            // cost a row in a 669pt column. Under the stacked split's
            // pane edge Up Next gets a little air.
            .contentMargins(.top, namesBesideArt ? 16 : 0, for: .scrollContent)
    }

    /// Up Next. No header once the queue has ended: there is nothing next.
    private var queueSection: some View {
        // Read unconditionally so the list observes queue mutations.
        let upcoming = player.upcoming
        let ended = player.hasEnded
        // Where the listener's own picks end: the first entry Autoplay
        // appended that is still to come.
        let appended = player.autoplayEntries
        let firstAppended = upcoming.first { appended.contains($0.id) }?.id
        let filling = autoplay.isFilling
        // The track each entry follows, for a tester's ears.
        let ears = model.sonic.debugsAnalysis && AppRuntime.shared.purchases.showsTester
        let entries = Array(upcoming)
        let before = Dictionary(uniqueKeysWithValues: zip(entries, [player.currentTrack] + entries.map(\.item))
            .map { ($0.id, $1) })
        let server = model.library?.serverIdentifier

        return Section {
            if ended {
                endOfQueue
            } else if upcoming.isEmpty, !filling {
                Text("Last track").foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                // The divider is part of the row it heads, not a row of
                // its own: a drag counts in entries.
                VStack(alignment: .leading, spacing: 0) {
                if entry.id == firstAppended { autoplayDivider }
                HStack(spacing: 0) {
                    Button { player.jump(to: entry) } label: {
                        HStack(spacing: 12) {
                            Artwork(url: model.library?.artworkURL(entry.item.thumb), size: 44)
                                .artworkShadow()
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.item.title).lineLimit(1)
                                Text([entry.item.trackArtist, entry.item.grandparentTitle].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let seconds = entry.item.durationSeconds {
                                Text(TracksView.duration(seconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.leading, 20)
                        .padding(.trailing, ears ? 8 : 20)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.row)
                    if ears {
                        ClashEar(clash: (before[entry.id] ?? nil).flatMap {
                            model.sonic.clash(from: $0, to: entry.item, server: server)
                        })
                        .padding(.trailing, 8)
                    }
                }
                }
                // Zero insets so the press highlight reaches the row edges;
                // the label pads itself back to the standard inset.
                .listRowInsets(EdgeInsets())
                .rowContextMenu { TrackMenu(model: model, track: entry.item, placement: .queued(entry)) }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { player.remove(entry) } label: {
                        Label("Remove", systemImage: MenuSymbol.removeFromList)
                    }
                }
            }
            // No edit mode and no handles: a row is held and dragged. Its
            // menu is the same long press, let go without moving.
            .onMove { player.moveUpcoming(fromOffsets: $0, toOffset: $1) }
            if filling, !ended, firstAppended == nil {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Finding what's next").foregroundStyle(.secondary)
                }
                .font(.footnote)
                .padding(.leading, 20)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
            }
        } header: {
            if !ended { upNextHeader }
        }
        .listRowBackground(Color.clear)
    }

    /// The title with repeat and shuffle at its trailing edge: both act on
    /// the queue, so they live with it rather than in the transport.
    private var upNextHeader: some View {
        HStack(spacing: 4) {
            Text("Up Next")
            Spacer()
            if !controlsInStrip { modeButtons }
        }
        .buttonStyle(.plain)
    }

    private var autoplay: Autoplay { AppRuntime.shared.autoplay }

    /// The line between what the listener queued and what Autoplay added.
    private var autoplayDivider: some View {
        HStack(spacing: 6) {
            Image(systemName: "infinity")
            Text("Autoplay")
        }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 20)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var modeButtons: some View {
            modeButton(
                systemImage: "infinity",
                active: autoplay.isOn,
                label: autoplay.isOn ? "Autoplay on" : "Autoplay off"
            ) { autoplay.toggle() }
            modeButton(
                systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                active: player.repeatMode != .off,
                label: repeatLabel
            ) { player.cycleRepeat() }
            modeButton(
                systemImage: "shuffle",
                active: player.isShuffled,
                label: player.isShuffled ? "Shuffle on" : "Shuffle off"
            ) { player.toggleShuffle() }
    }

    private var endOfQueue: some View {
        VStack(spacing: 12) {
            Text("That's everything")
                .font(.headline)
            Text("That's the end of the queue.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .listRowSeparator(.hidden)
    }

    /// The phone's and the column's header row: the art, the track under
    /// it, then the controls, scrolling away with the queue.
    private var header: some View {
        VStack(alignment: .leading, spacing: headerSpacing) {
            VStack(alignment: .leading, spacing: 16) {
                artBlock
                trackInfo
            }
            controls
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.bottom, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            guard controlsInStrip else { return }
            stripHeaderHeight = height
            fitStripArt()
        }
    }

    /// Grows or shrinks the art by what the screen has over or under the
    /// header plus Up Next's peek. The header grows point for point with
    /// the art, so one pass lands it. Between 120 and the row's width.
    private func fitStripArt() {
        guard controlsInStrip, stripListHeight > 0, stripHeaderHeight > 0 else { return }
        let spare = stripListHeight - stripHeaderHeight - Self.upNextPeek
        let widest = max(120, stripListWidth - 56)
        let edge = min(widest, max(120, stripArtEdge + spare)).rounded()
        if abs(edge - stripArtEdge) >= 1 { stripArtEdge = edge }
    }

    /// The art block as the arrangement's first pane. The art fits the
    /// pane's height as well as its width, so a pane half a folded screen
    /// tall shrinks the art rather than losing it.
    private var artPane: some View {
        Group {
            if namesBesideArt {
                // The art's edge is measured, not negotiated: the pane's
                // height, or what its width leaves after 180 for the
                // track, whichever is less. A stack's priority sizing
                // gave the art 140 of a 475 strip. The height is what
                // the transport under it leaves. The track sits level
                // with the art's foot, the heart at the far edge.
                GeometryReader { proxy in
                    let edge = max(0, min(proxy.size.height, proxy.size.width - 16 - 180, 400))
                    HStack(alignment: .bottom, spacing: 16) {
                        art(edge: edge)
                        trackDetails
                    }
                    .frame(height: edge, alignment: .bottom)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            } else {
                artBlock
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    /// The controls at the head of the queue's pane, led by the title
    /// unless it sits beside the art.
    private var controlsPane: some View {
        VStack(alignment: .leading, spacing: namesBesideArt ? 16 : 24) {
            if !namesBesideArt { trackInfo }
            controls
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        // Beside the art, 28pt from the art's foot to the scrubber, the
        // art pane's 12 and this: under the scrubber's 12 the art all but
        // sat on it, against 24 from the times to the transport.
        .padding(.top, namesBesideArt ? 16 : 12)
        .padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The art at the head of the screen, the track under it. On the
    /// phone the sheet's drag indicator sits over the top, so the art
    /// clears it. In the column the art's top sits level with the inline
    /// title of the stack beside it: 26pt lower under a vertical bar,
    /// where the window has no status bar on top.
    private var artBlock: some View {
        art(edge: style == .column ? columnArtEdge : controlsInStrip ? stripArtEdge : nil)
            .padding(.horizontal, 12)
            .padding(.top, style == .phone ? 28 : style == .column ? (navigator.hasVerticalBar ? 38 : 12) : 8)
            // Centred in the column, where it no longer spans the width;
            // the track keeps the leading edge.
            .frame(maxWidth: .infinity, alignment: style == .column ? .center : .leading)
    }

    /// Edge to edge less a margin, so the art is as big as the screen
    /// allows rather than a fixed 300pt. In the column and the cover the
    /// art is capped so a wide pane in a short window still leaves room
    /// for the queue, and it gives way in height too: the square fits
    /// whatever the pane has left.
    private func art(edge: CGFloat?) -> some View {
        Artwork(url: artworkURL, size: edge, corner: 14, fallback: model.library?.artworkURL(player.currentTrack?.thumb))
            .shadow(radius: 12, y: 6)
            // A measured edge needs no cap; a flexible frame around it
            // only centred the square in the room it didn't take.
            .frame(maxWidth: style == .phone || edge != nil ? nil : 400,
                   maxHeight: style == .phone || edge != nil ? nil : 400, alignment: .leading)
            // A long press on the art is the track's menu: the way
            // to its album, and to who hears its artist.
            .contextMenu {
                if let track = player.currentTrack {
                    TrackMenu(model: model, track: track, placement: .playing)
                }
            }
    }

    /// The track under the art, in the screen's margins.
    private var trackInfo: some View {
        trackDetails.padding(.horizontal, 12)
    }

    /// The title, up to two lines, over the artist and the album on one
    /// line; the heart at the trailing edge, centred on the two, unless
    /// the strip has it. The same block under the art and beside it.
    /// The block always takes two lines of title, the names sitting at
    /// its foot, so a long title wrapping on the next track grows up into
    /// the room rather than pushing the transport down.
    private var trackDetails: some View {
        VStack(alignment: .leading, spacing: 2) {
            titleText
                .font(.title3.bold())
                .lineLimit(2, reservesSpace: true)
            byline
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hidden()
        .accessibilityHidden(true)
        .overlay(alignment: .bottom) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                        .font(.title3.bold())
                        .lineLimit(2)
                    byline
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !controlsInStrip {
                    HeartButton(model: model, track: player.currentTrack)
                        .frame(width: 44, height: 44)
                }
            }
        }
    }

    /// "Artist · Album", one line, each half opening its page. The album
    /// gives way first when the line runs long, then the artist.
    private var byline: some View {
        let track = player.currentTrack
        let hasBoth = track?.grandparentTitle != nil && track?.parentTitle != nil
        return HStack(spacing: 0) {
            artistLine
                .layoutPriority(1)
            if hasBoth { Text(verbatim: " · ") }
            albumLine
        }
        .font(.body)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// The title, followed by the credited artist on a compilation or a
    /// feature; the album artist is in the byline under it.
    private var titleText: Text {
        guard let track = player.currentTrack else { return Text("Nothing playing") }
        guard let credited = track.trackArtist else { return Text(track.title) }
        return Text("\(track.title)\(Text(" — \(credited)").fontWeight(.regular).foregroundStyle(.secondary))")
    }

    /// The scrubber and the transport.
    private var controls: some View {
        // Tighter beside the art, so the times read with the transport
        // rather than floating between it and the art.
        VStack(alignment: .leading, spacing: namesBesideArt ? 20 : headerSpacing) {
            scrubber
            transport
        }
    }

    /// The album artist, the one with a page to open. The credited artist
    /// on a feature or a compilation follows the title instead.
    @ViewBuilder private var artistLine: some View {
        let track = player.currentTrack
        let name = track?.grandparentTitle ?? ""
        if let track, let key = track.grandparentRatingKey, let artist = track.grandparentTitle {
            routeLink(name, label: "Open \(artist)") {
                navigator.open(.artist(ArtistRoute(ratingKey: key, title: artist)))
            }
        } else {
            Text(name)
        }
    }

    @ViewBuilder private var albumLine: some View {
        let track = player.currentTrack
        let name = track?.parentTitle ?? ""
        if let album = track?.album {
            routeLink(name, label: "Open \(album.title)") { navigator.open(.album(album)) }
                .foregroundStyle(.secondary)
        } else {
            Text(name).foregroundStyle(.secondary)
        }
    }

    /// A name that opens its page. The cover gets out of the
    /// way first; the column stays put.
    private func routeLink(_ name: String, label: String, open: @escaping () -> Void) -> some View {
        Button {
            if !presentation.isColumn { presentation.isShown = false }
            open()
        } label: {
            Text(name).lineLimit(1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Once the queue has ended the only sensible action is to start over,
    /// so the play button becomes a restart and the rest dims.
    private var transport: some View {
        let ended = player.hasEnded
        let dimmed = ended ? 0.35 : 1.0
        return HStack(spacing: 28) {
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.title)
            }
            .opacity(dimmed)
            if ended {
                Button { player.restart() } label: {
                    Image(systemName: "arrow.counterclockwise.circle.fill")
                        .font(.system(size: 64))
                }
                .foregroundStyle(Color.bigButton)
                .accessibilityLabel("Play again")
            } else {
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                        .contentTransition(.symbolEffect(.replace))
                }
                // Ink disc by day, the accent by night; the glyph is the cutout.
                .foregroundStyle(Color.bigButton)
            }
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.title)
            }
            .opacity(dimmed)
        }
        .animation(.default, value: ended)
        .padding(.horizontal, 8)
        // Plain so a tap on a control isn't swallowed as a row tap.
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        // AirPlay is an output control, so it rides with the transport, as
        // an overlay rather than a fourth member so play stays centred.
        // Not beside the strip, whose pages carry it themselves.
        .overlay(alignment: .trailing) {
            if !controlsInStrip, !(style == .column && navigator.hasVerticalBar) {
                AirPlayButton()
                    .frame(width: 44, height: 44)
                    .padding(.trailing, 12)
                    .accessibilityLabel("AirPlay")
            }
        }
    }

    /// The heart, AirPlay, repeat and shuffle as the strip's items, for
    /// the closed Duo's sheet.
    private var stripItems: some ToolbarContent {
        NowPlayingStripItems(model: model, picker: routePicker)
    }

    private var repeatLabel: String { player.repeatMode.label }

    /// Repeat and shuffle: tinted while on, dimmed while off, with a
    /// generous hit area since the glyphs are small.
    private func modeButton(
        systemImage: String, active: Bool, label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? AnyShapeStyle(Color.accentText) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
    }

    /// Its own view, so the clock it reads redraws the scrubber alone
    /// rather than the whole of Now Playing twice a second.
    private var scrubber: some View { NowPlayingScrubber() }
}

/// The scrubber and its times: the one part of Now Playing that reads the
/// player's clock. A view of its own because Observation tracks what a
/// body reads: inside `NowPlayingView` the clock redrew the art, the
/// header and the whole of Up Next on every tick.
struct NowPlayingScrubber: View {
    @Environment(AudioPlayer.self) private var player
    /// Where the thumb is held: under a finger, then until the seek lands.
    @State private var scrubbing: Double?
    /// The track changes. Each one makes a new slider: a touch belongs to
    /// the view it began on, so a finger still down is left holding
    /// nothing until it lifts and comes back, and a slider still settling
    /// from a drop at the end of the rail isn't there to put the thumb
    /// at the end of the new track.
    @State private var letGo = 0

    var body: some View {
        // Read unconditionally rather than behind `scrubbing ?? …`. Observation
        // registers only the properties actually touched while the body runs,
        // so a short-circuited read drops the dependency on currentTime and the
        // clock stops updating until the view is rebuilt.
        let elapsed = player.currentTime
        let total = max(player.duration, 1)
        let shown = min(scrubbing ?? elapsed, total)

        return VStack(spacing: 4) {
            ScrubSlider(value: shown, total: total, entry: player.queue.currentEntry?.id) {
                scrubbing = $0
            } onRelease: {
                commitScrub($0)
            }
            .id(letGo)
            .transition(.identity)
            HStack {
                Text(TracksView.duration(shown))
                Spacer()
                Text(TracksView.duration(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .onAppear { player.scrubberAppeared() }
        .onDisappear { player.scrubberDisappeared() }
        // A track change mid-scrub would otherwise leave the thumb stuck.
        // Keyed on the queue entry, not the track: two adjacent copies of the
        // same track share a ratingKey and would otherwise not reset it.
        .onChange(of: player.queue.currentEntry?.id) {
            letGo += 1
            scrubbing = nil
        }
    }

    /// The thumb stays pinned until the seek lands: released at once it
    /// flashed back to the old time for the length of the seek. A drag
    /// begun in the meantime has moved `scrubbing` and keeps it.
    private func commitScrub(_ target: Double) {
        scrubbing = target
        player.seek(to: target) {
            if scrubbing == target { scrubbing = nil }
        }
    }
}

/// The system slider, for the two things the scrubber needs to know and
/// SwiftUI's `Slider` doesn't say: when the finger lifts, and that it is
/// still down.
///
/// Playback moves when the thumb is let go and not before. `Slider`
/// sometimes never reported the end of a drag, so a thumb that had sat
/// still for 400ms was taken for one and seeked, which a finger resting
/// on it is too: the track jumped under a thumb still being held, and
/// jumped back to it each time it played on a second.
///
/// And a drag is of the track it began on. Held through a track change
/// the thumb used to carry over at the same spot on the rail, the last
/// seconds of the new track when that was where the old one was being
/// scrubbed, and seek it there. Now the thumb is let go of: that touch
/// is dead, and the scrubber swaps in a new slider it never touched
/// (`letGo`), which is the only way to take a thumb out from under a
/// finger. The old one is unhooked on its way out, so nothing it has
/// left to say is a seek.
///
/// And only a finger lifting is a seek. For half a second after the lift
/// the slider goes on reporting its value as it settles, and let go at
/// the far end of the rail it reports the end of whatever length the rail
/// is given next: the end of the next track, which that seek ended, and
/// of the one after, five or ten tracks to a single drop.
private struct ScrubSlider: UIViewRepresentable {
    /// Where the thumb sits with no finger on it.
    let value: Double
    let total: Double
    let entry: Int?
    /// Where the finger has the thumb, and nil when it lifts without
    /// having moved it.
    let onDrag: (Double?) -> Void
    let onRelease: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = Rail()
        slider.minimumTrackTintColor = UIColor(Color.accentFill)
        let coordinator = context.coordinator
        slider.adjusted = { [unowned slider] in coordinator.parent.onRelease(Double(slider.value)) }
        slider.addTarget(coordinator, action: #selector(Coordinator.touchDown), for: .touchDown)
        slider.addTarget(coordinator, action: #selector(Coordinator.valueChanged), for: .valueChanged)
        // A cancelled touch is a lift like any other: the thumb is where
        // it was left either way.
        slider.addTarget(
            coordinator, action: #selector(Coordinator.touchUp),
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )
        #if DEBUG
        if !Coordinator.rehearsed, let script = ProcessInfo.processInfo.environment["CTUNES_DEV_SCRUB"] {
            Coordinator.rehearsed = true
            coordinator.rehearse(script, on: slider)
        }
        #endif
        return slider
    }

    static func dismantleUIView(_ slider: UISlider, coordinator: Coordinator) {
        slider.removeTarget(coordinator, action: nil, for: .allEvents)
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        let coordinator = context.coordinator
        if coordinator.parent.entry != entry, coordinator.held { coordinator.dead = true }
        coordinator.parent = self
        slider.maximumValue = Float(total)
        // Under a live finger the thumb is the slider's own.
        if !coordinator.held || coordinator.dead { slider.value = Float(value) }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ScrubSlider
        var held = false
        var moved = false
        /// The track changed under the finger: nothing more comes of it.
        var dead = false

        init(_ parent: ScrubSlider) { self.parent = parent }

        @objc func touchDown(_ slider: UISlider) {
            held = true
            moved = false
            dead = false
            parent.onDrag(Double(slider.value))
        }

        @objc func valueChanged(_ slider: UISlider) {
            if dead {
                slider.value = Float(parent.value)
            } else if held {
                moved = true
                parent.onDrag(Double(slider.value))
            }
            // With no finger behind it, the slider settling: not a seek.
        }

        @objc func touchUp(_ slider: UISlider) {
            let live = held && !dead
            held = false
            dead = false
            guard live else { return }
            // A touch that never moved the thumb isn't a seek.
            if moved {
                parent.onRelease(Double(slider.value))
            } else {
                parent.onDrag(nil)
            }
        }

        #if DEBUG
        /// Once a launch: the slider that replaces a held one isn't taken.
        static var rehearsed = false

        /// `CTUNES_DEV_SCRUB`: a finger for the simulator. Five seconds
        /// after the scrubber appears it takes the thumb to that fraction
        /// of the rail and holds it there, moving the way a resting finger
        /// does, for the seconds given (for good with none), then lifts.
        func rehearse(_ script: String, on slider: UISlider) {
            let parts = script.split(separator: ":").compactMap { Double($0) }
            guard let fraction = parts.first else { return }
            Task { [weak slider] in
                try? await Task.sleep(for: .seconds(5))
                guard let slider else { return }
                touchDown(slider)
                let lift = parts.count > 1 ? ContinuousClock.now + .seconds(parts[1]) : nil
                while lift.map({ ContinuousClock.now < $0 }) ?? true {
                    slider.value = slider.maximumValue * Float(fraction)
                    valueChanged(slider)
                    try? await Task.sleep(for: .milliseconds(200))
                    guard slider.window != nil else { return }
                }
                touchUp(slider)
            }
        }
        #endif
    }
}

/// The scrubber's slider. VoiceOver moves the thumb with no touch, a
/// tenth of the rail to a swipe, and that is a seek too.
private final class Rail: UISlider {
    var adjusted: (() -> Void)?

    override func accessibilityIncrement() {
        super.accessibilityIncrement()
        adjusted?()
    }

    override func accessibilityDecrement() {
        super.accessibilityDecrement()
        adjusted?()
    }
}

/// Heart toggle for one track. Disabled when there's no track to rate.
struct HeartButton: View {
    let model: AppModel
    let track: PlexTrack?

    var body: some View {
        // Read unconditionally so observation tracks the override map.
        let favorite = track.map { model.isFavorite($0) } ?? false
        Button {
            guard let track else { return }
            Task { await model.toggleFavorite(track) }
        } label: {
            Image(systemName: favorite ? "heart.fill" : "heart")
                .font(.title2)
                .foregroundStyle(favorite ? AnyShapeStyle(Color.heart) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
                // The glyph is 22pt; the tap target is not.
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Hearts are read-only offline.
        .disabled(track == nil || model.library?.isConnected == false)
        .accessibilityLabel(favorite ? "Unfavorite" : "Favorite")
    }
}

/// A list row that highlights while pressed, the way a plain table cell does.
/// SwiftUI's `.plain` style hit-tests only the label's opaque content and
/// gives no feedback, so a tap in the row's empty space went nowhere.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .background(configuration.isPressed ? Color.divider : .clear)
    }
}

extension ButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { RowButtonStyle() }
}

/// Reports which way a split arrangement laid out the pane it sits in.
@available(iOS 27.1, *)
private struct SplitAxisProbe: View {
    let report: (Axis?) -> Void
    @Environment(\.splitArrangementAxis) private var axis

    var body: some View {
        Color.clear.onChange(of: axis, initial: true) { _, axis in report(axis) }
    }
}

/// Now Playing's controls as strip items, under a vertical bar (the Duo
/// closed, or split): the heart and AirPlay as buttons of their own,
/// repeat and shuffle, which both act on the queue, in a group. The
/// player's sheet and its idle state (a restored queue) share them, so
/// the strip doesn't change as the one turns into the other. The page
/// hosts the picker (`hostsRoutePicker`).
struct NowPlayingStripItems: ToolbarContent {
    let model: AppModel
    let picker: RoutePickerHandle
    @Environment(AudioPlayer.self) private var player

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            let track = player.currentTrack
            let favorite = track.map { model.isFavorite($0) } ?? false
            Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "heart.fill" : "heart") {
                guard let track else { return }
                Task { await model.toggleFavorite(track) }
            }
            .tint(favorite ? Color.heart : nil)
            .disabled(track == nil || model.library?.isConnected == false)
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            AirPlayStripButton(picker: picker)
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            let autoplay = AppRuntime.shared.autoplay
            Button(autoplay.isOn ? "Autoplay on" : "Autoplay off", systemImage: "infinity") { autoplay.toggle() }
                .tint(autoplay.isOn ? Color.accentText : nil)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(player.repeatMode.label, systemImage: player.repeatMode == .one ? "repeat.1" : "repeat") { player.cycleRepeat() }
                .tint(player.repeatMode != .off ? Color.accentText : nil)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(player.isShuffled ? "Shuffle on" : "Shuffle off", systemImage: "shuffle") { player.toggleShuffle() }
                .tint(player.isShuffled ? Color.accentText : nil)
        }
    }
}

extension RepeatMode {
    /// What the repeat button says it is.
    var label: String {
        switch self {
        case .off: "Repeat off"
        case .all: "Repeat all"
        case .one: "Repeat one"
        }
    }
}

#if DEBUG
/// `CTUNES_DEV_NOWPLAYING=queue` scrolls to Up Next once Autoplay has
/// added to it, with the transport still in view above.
private struct QueueScrollHook: ViewModifier {
    let player: AudioPlayer

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.task {
                guard ProcessInfo.processInfo.environment["CTUNES_DEV_NOWPLAYING"] == "queue" else { return }
                for _ in 0..<40 where player.autoplayEntries.isEmpty {
                    try? await Task.sleep(for: .milliseconds(500))
                }
                try? await Task.sleep(for: .seconds(1))
                guard let first = player.upcoming.first else { return }
                proxy.scrollTo(first.id, anchor: UnitPoint(x: 0.5, y: 0.3))
            }
        }
    }
}
#endif
