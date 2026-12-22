import PlexKit
import SwiftUI

/// Everything that used to hang off the ••• menu on the Music screen, laid
/// out as a settings list so each item can show its current value, explain
/// itself in a footer and confirm before it destroys anything. Grouped by
/// what the reader is asking: which library, how it plays, who's listening,
/// what's on disk, and the account itself.
struct SettingsSheet: View {
    let model: AppModel
    /// Every artist in the library, for the listeners' veto lists.
    let artists: [AlbumGroup]
    @Environment(AudioPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var path = NavigationPath()
    @State private var confirmingSignOut = false
    /// Off the runtime, not the environment, like the offer's hosts.
    private var purchases: Purchases { AppRuntime.shared.purchases }

    private enum Page: Hashable {
        case listeners
        case storage
        case sound
        case fullVersion
    }

    private var offline: Bool { !model.isConnected }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                fullVersionSection
                librarySection
                playbackSection
                downloadsSection
                listenersSection
                storageSection
                rateSection
                testerSection
                accountSection
            }
            .settingsBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            // A back chevron where a pushed page's would be, rather than
            // Done: in a vertical strip it heads the strip like back on
            // every other page, and the sheet reads as a page stepped into.
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back", systemImage: "chevron.backward") { dismiss() }
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .listeners:
                    ListenersList(model: model, artists: artists)
                        .navigationTitle("Listeners")
                case .storage:
                    StorageList(model: model)
                case .sound:
                    SoundAnalysisList(model: model)
                case .fullVersion:
                    UnlockView(purchases: purchases, reason: .status)
                        .navigationTitle("Full Version")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            .navigationDestination(for: DownloadRoute.self) { route in
                switch route {
                case .artist(let key): DownloadedArtistPage(model: model, key: key)
                case .album(let album): DownloadedAlbumPage(model: model, album: album)
                }
            }
        }
        .task {
            #if DEBUG
            // `storage` lands on the Storage page, for simulator checks.
            switch ProcessInfo.processInfo.environment["CTUNES_DEV_SETTINGS"] {
            case "storage": path.append(Page.storage)
            case "sound": if model.permitted(.soundAnalysis) { path.append(Page.sound) }
            case "full": path.append(Page.fullVersion)
            default: break
            }
            #endif
        }
        // A locked download asked for from in here (Keep Favorites
        // Downloaded, a retry) raises the offer over this sheet.
        .hostsUnlockOffer()
        .confirmationDialog("Sign out of Plex?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                dismiss()
                Task { await model.signOut() }
            }
        } message: {
            Text("Downloads on this device are removed. Your library stays in Plex.")
        }
    }

    // MARK: - Sections

    /// The trial and the unlock, at the head of the list: one row in
    /// every state, its lock open while the full app is (a running trial
    /// or the unlock) and closed otherwise. A copy bought while the app
    /// had a price sees nothing here: nothing changed for it.
    @ViewBuilder private var fullVersionSection: some View {
        let access = purchases.access.settled()
        if purchases.hasAnswer, access != .unlocked || !purchases.boughtWhilePaid {
            Section {
                NavigationLink(value: Page.fullVersion) {
                    HStack(spacing: 12) {
                        Image(systemName: access.isFull() ? "lock.open" : "lock")
                            .foregroundStyle(Color.accentText)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Full Version")
                            Text(fullVersionSummary(access))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func fullVersionSummary(_ access: Access) -> String {
        switch access {
        case .unlocked: return "Unlocked"
        case .trial:
            let days = purchases.access.daysLeft() ?? 1
            return days == 1 ? "Free trial · 1 day left" : "Free trial · \(days) days left"
        case .expired: return "Free trial ended"
        case .notStarted: return "Free for \(Access.trialDays) days, then one purchase"
        }
    }

    /// TestFlight only, behind a long press on the version line: every
    /// state of the trial on demand, since nobody can wait out 14 days
    /// and a sandbox purchase can't be undone. Never shown, and never
    /// honoured, on the production store.
    @ViewBuilder private var testerSection: some View {
        if purchases.showsTester {
            Section {
                Picker("Access", selection: Binding(
                    get: { purchases.override },
                    set: { purchases.override = $0 }
                )) {
                    Text("Real").tag(Access.Override?.none)
                    Text("New Install").tag(Access.Override?.some(.fresh))
                    Text("Trial").tag(Access.Override?.some(.trial))
                    Text("Trial, 2 Minutes Left").tag(Access.Override?.some(.ending))
                    Text("Trial Ended").tag(Access.Override?.some(.expired))
                    Text("Unlocked").tag(Access.Override?.some(.unlocked))
                }
                .pickerStyle(.navigationLink)
                Button("Show the Welcome and Trial Ended Again") { purchases.forgetNotices() }
                Toggle("Smooth Shuffles", isOn: Binding(
                    get: { model.sonic.smoothsShuffles },
                    set: { model.sonic.smoothsShuffles = $0 }
                ))
                Toggle("Debug Sound Analysis", isOn: Binding(
                    get: { model.sonic.debugsAnalysis },
                    set: { model.sonic.debugsAnalysis = $0 }
                ))
            } header: {
                Text("Tester")
            } footer: {
                Text("TestFlight only. With anything but Real chosen, Start Free Trial and Unlock are pretend: nothing goes to the App Store. A trial that runs out is noticed as it ends. Smooth Shuffles steers every shuffle and Mix Albums round handovers that clash in key or jump in volume; off is the plain shuffle, to compare the two. Debug Sound Analysis puts a track's tempo and key in its menu, and the playlist editor's ear on tracks in Up Next that clash with the one before.")
            }
        }
    }

    @ViewBuilder private var librarySection: some View {
        Section {
            LabeledContent("Server", value: model.serverName ?? "—")
            if model.sections.count > 1 {
                Picker("Library", selection: librarySelection) {
                    ForEach(model.sections) { section in
                        Text(section.title).tag(section.key)
                    }
                }
                .pickerStyle(.navigationLink)
                .disabled(offline)
            } else if let section = model.selectedSection {
                LabeledContent("Library", value: section.title)
            }
        } header: {
            Text("Library")
        }
    }

    /// Picking a library restarts the Music screen on the new section; the
    /// picker only lists what the server offered, so an unknown key can't
    /// come back from it.
    private var librarySelection: Binding<String> {
        Binding(
            get: { model.selectedSection?.key ?? "" },
            set: { key in
                guard let section = model.sections.first(where: { $0.key == key }) else { return }
                model.selectSection(section)
            }
        )
    }

    /// The streaming quality is part of the full app: locked, the row
    /// says what streams (the original) and raises the offer.
    @ViewBuilder private var playbackSection: some View {
        Section {
            if model.locked {
                lockedSetting("Streaming Quality", value: StreamQuality.original.label) {
                    model.permitted(.streamingQuality)
                }
            } else {
                Picker("Streaming Quality", selection: Binding(
                    get: { player.streamQuality },
                    set: { player.streamQuality = $0 }
                )) {
                    ForEach(StreamQuality.allCases, id: \.self) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
                .pickerStyle(.navigationLink)
                .disabled(offline)
            }
            let autoplay = AppRuntime.shared.autoplay
            if model.locked {
                lockedSetting("Autoplay", value: "Off") { model.permitted(.autoplay) }
            } else {
                Toggle("Autoplay", isOn: Binding(get: { autoplay.isEnabled }, set: { autoplay.isEnabled = $0 }))
                    .tint(Color.accentFill)
            }
        } header: {
            Text("Playback")
        } footer: {
            if model.locked {
                Text("Streams play at their original quality. Choosing a lower bitrate and Autoplay are part of the full version.")
            } else {
                Text("When the queue runs out, Autoplay keeps going with songs like the ones in it.")
            }
        }
    }

    /// The download quality mirrors the streaming one but is its own
    /// setting: downloads mostly happen at home. The cellular switch
    /// gates the whole pump, pins and the play cache alike. Locked, both
    /// read as they were left and raise the offer: there is nothing new
    /// to download for them to decide.
    @ViewBuilder private var downloadsSection: some View {
        @Bindable var downloads = model.downloads
        Section {
            if model.locked {
                lockedSetting("Download Quality", value: downloads.quality.label) {
                    _ = model.downloads.permitted()
                }
                lockedSetting("Download on Cellular", value: downloads.allowsCellular ? "On" : "Off") {
                    _ = model.downloads.permitted()
                }
            } else {
                Picker("Download Quality", selection: $downloads.quality) {
                    ForEach(StreamQuality.allCases, id: \.self) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
                .pickerStyle(.navigationLink)
                Toggle("Download on Cellular", isOn: $downloads.allowsCellular)
                    .tint(Color.accentFill)
            }
        } header: {
            Text("Downloads")
        } footer: {
            Text(downloadsFooter)
        }
    }

    /// A setting that belongs to the full app, while it is locked: its
    /// name, the value in effect, a lock where the control was, and the
    /// offer on a tap, which this sheet hosts.
    private func lockedSetting(_ title: String, value: String, ask: @escaping () -> Void) -> some View {
        Button(action: ask) {
            HStack(spacing: 8) {
                Text(title)
                Spacer(minLength: 8)
                Text(value).foregroundStyle(.secondary)
                Image(systemName: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
    }

    private var downloadsFooter: String {
        if model.locked {
            return "Downloads are part of the full version. Music already downloaded keeps playing."
        }
        var lines = ["Existing downloads keep their quality."]
        if !model.downloads.allowsCellular {
            // Off parks the play cache too, which is the part nobody
            // would guess from the switch's name.
            lines.append("On cellular, downloads and the next few tracks wait for Wi-Fi, so everything streams.")
        }
        return lines.joined(separator: " ")
    }

    /// Listeners are part of the full app: locked, the row keeps its
    /// place and its names, wears a lock where the chevron was, and
    /// raises the offer, which this sheet hosts.
    @ViewBuilder private var listenersSection: some View {
        Section {
            if model.locked {
                Button { model.permitted(.listeners) } label: {
                    HStack(spacing: 12) {
                        listenersRow
                        Spacer(minLength: 0)
                        Image(systemName: "lock.fill")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
            } else {
                NavigationLink(value: Page.listeners) { listenersRow }
            }
        }
    }

    private var listenersRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.2")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Listeners")
                Text(listenersSummary)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var listenersSummary: String {
        let names = model.roster.listeners.map(\.name)
        return names.isEmpty ? "No listeners" : ListenerRoster.joinNames(names)
    }

    @ViewBuilder private var storageSection: some View {
        Section {
            NavigationLink(value: Page.storage) {
                HStack(spacing: 12) {
                    Image(systemName: "internaldrive")
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Storage")
                        Text(storageSummary)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            // Part of the full app: locked, the row is the Listeners
            // row's, a lock where the chevron was, raising the offer.
            if model.locked {
                Button { model.permitted(.soundAnalysis) } label: {
                    HStack(spacing: 12) {
                        soundRow
                        Spacer(minLength: 0)
                        Image(systemName: "lock.fill")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
            } else {
                NavigationLink(value: Page.sound) { soundRow }
            }
        }
    }

    private var soundRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sound Analysis")
                Text(soundSummary)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// "312 tracks analyzed" under the Sound Analysis row: the open
    /// library's, as on the page.
    private var soundSummary: String {
        let count = model.sonic.analysed(server: model.library?.serverIdentifier, albums: model.downloads.albums)
        return count == 0 ? "Nothing analyzed yet" : "\(DownloadText.count(count, "track")) analyzed"
    }

    /// "1.2 GB downloaded · 2 artists, 5 albums, Favorites" under the
    /// Storage row.
    private var storageSummary: String {
        let inventory = model.downloads.inventory
        var parts: [String] = []
        if !inventory.artists.isEmpty { parts.append(DownloadText.count(inventory.artists.count, "artist")) }
        if !inventory.albums.isEmpty { parts.append(DownloadText.count(inventory.albums.count, "album")) }
        if !inventory.playlists.isEmpty { parts.append(DownloadText.count(inventory.playlists.count, "playlist")) }
        if !inventory.tracks.isEmpty { parts.append(DownloadText.count(inventory.tracks.count, "track")) }
        if inventory.favoritesPinned { parts.append("Favorites") }
        let size = "\(DownloadText.bytes(model.downloads.usage)) downloaded"
        return parts.isEmpty ? size : "\(size) · \(parts.joined(separator: ", "))"
    }

    /// A link, not the system's prompt: that one may show nothing, so
    /// Apple asks that no button be tied to it. This opens the App Store
    /// on Write a Review.
    @ViewBuilder private var rateSection: some View {
        Section {
            Link(destination: ReviewRequests.writeReviewURL) {
                HStack(spacing: 12) {
                    Image(systemName: "star")
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                    Text("Rate Disc Changer")
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
        }
    }

    @ViewBuilder private var accountSection: some View {
        Section {
            Button("Sign Out", role: .destructive) { confirmingSignOut = true }
                .foregroundStyle(.red)
        } footer: {
            Text(Self.versionLine)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .contentShape(.rect)
                // The way into the Tester section on a TestFlight build.
                .onLongPressGesture(minimumDuration: 1.5) { purchases.toggleTester() }
        }
    }

    private static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Infinite Disc Changer \(version) (\(build))"
    }

}
