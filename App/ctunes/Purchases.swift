import Observation
import os
import PlexKit
import StoreKit
import SwiftUI

/// What this Apple ID has paid for, read from StoreKit and kept between
/// launches (`notes/payments.md`). The app is free to download: browsing
/// and streaming at the original quality are free for good, hearts and
/// Siri with them, and mixes, listeners, sound analysis, downloads,
/// CarPlay, the widgets and the streaming quality setting are the full
/// app, free for 14 days and then one purchase.
/// `Access` in PlexKit is what the reads add up to; this is the reads,
/// the two products and the sheet that offers them.
///
/// Owned by `AppRuntime`, not a view: the car and an intent can run with
/// no window, and both ask `isFull`.
@MainActor
@Observable
final class Purchases {
    /// The free trial, Apple's way for an app with no subscription
    /// (Guideline 3.1.1): a $0 non-consumable whose purchase date is the
    /// trial's clock, signed by Apple and the same on every device.
    static let trialID = "com.colbyr.ctunes.trial14"
    /// The one-time unlock.
    static let unlockID = "com.colbyr.ctunes.unlock"
    /// Why the unlock sheet is up.
    enum Offer: Hashable, Identifiable {
        /// The first time a library opens: the trial, the price, or not now.
        case welcome
        /// The trial ran out since the app was last in front.
        case ended
        /// Something in the full app was asked for without it.
        case feature(Access.Feature)
        /// Asked for by hand: Settings, or a locked widget's link.
        case status

        var id: Self { self }
    }

    /// The answer everything reads. A trial is settled against the clock
    /// whenever the store is read, and `isFull` checks it again.
    private(set) var access: Access = .unlocked
    var isFull: Bool { access.isFull() }

    /// The two products as the App Store prices them here, by id.
    private(set) var products: [String: Product] = [:]
    /// The last load came back short: no App Store, or one of the two
    /// isn't there to sell. The sheet says so when it is a product one
    /// of its buttons needs.
    private(set) var productsFailed = false
    /// What is in flight: a product's id, or `restore`.
    private(set) var working: String?
    /// The last thing that went wrong, for the sheet to say.
    var problem: String?

    /// The sheet to show, presented by the topmost host.
    var offer: Offer? {
        didSet {
            guard offer != nil else { return }
            offeredThisLaunch = true
            offerScene = TouchedScene.id
        }
    }
    /// The offer has been up since launch, whatever raised it. A rating
    /// isn't asked for in the same sitting (`ReviewRequests`).
    @ObservationIgnored private(set) var offeredThisLaunch = false
    /// The window the offer was asked for in: the one touched last as it
    /// went up. Nil when nothing has been touched (a notice, a link).
    /// Observed, so every host hears when the offer moves to its window.
    private var offerScene: String?

    /// A view that can present the offer, and the window it is in once
    /// it knows (`readsScene`).
    struct Host: Equatable {
        let id: UUID
        var scene: String?
    }
    /// The views that can present the offer, in the order they came on
    /// screen (`hostsUnlockOffer`). The last one presents it: a sheet
    /// can't be put up from under another sheet, so Settings and Now
    /// Playing each host it while they are up.
    var hosts: [Host] = []

    /// Whether the host `id` is the one to present the offer: the last to
    /// come up in the window that asked, since an iPad or a Mac can have
    /// two windows open and the last host of them all may be in the
    /// other. A host that doesn't know its window yet counts for any, and
    /// with nothing touched or no host in that window it is the last of
    /// them all, so one window reads as plain `hosts.last`.
    func presents(_ id: UUID) -> Bool {
        guard let offerScene else { return hosts.last?.id == id }
        let there = hosts.last { $0.scene == nil || $0.scene == offerScene }
        return (there ?? hosts.last)?.id == id
    }

    /// What the App Store last said, kept so a launch with no connection
    /// has the same answer.
    private struct Saved: Codable, Equatable {
        var facts = Access.Facts()
        /// The App Store has said whether this copy was bought. Until it
        /// has, nobody is locked out and nobody is offered a trial.
        var answered = false
        /// TestFlight, App Review or a development build: anything but
        /// the production store.
        var sandbox = false
    }
    private var saved: Saved

    /// A state asked for by a tester, and when.
    private struct Tester: Codable, Equatable {
        var state: Access.Override
        var setAt: Date
    }
    private var tester: Tester?
    /// The Tester section of Settings is showing. Turned on by a long
    /// press on the version line; means nothing on the production store.
    private(set) var testerEnabled: Bool

    private var welcomed: Bool
    /// The end date the "trial ended" sheet was last shown for.
    private var endedNoticed: Date?
    /// The stretch of the trial the home screen's banner was closed in
    /// (`TrialBanner`), nil while it is up.
    private var bannerClosedIn: String?

    @ObservationIgnored private var updates: Task<Void, Never>?
    /// The wait for a running trial's end (`settleAtTrialEnd`).
    @ObservationIgnored private var trialEnd: Task<Void, Never>?
    @ObservationIgnored private let defaults = UserDefaults.standard
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "Purchases")

    private enum Key {
        static let saved = "access.facts"
        static let tester = "access.override"
        static let testerEnabled = "access.tester"
        static let welcomed = "access.welcomed"
        static let endedNoticed = "access.endedNoticed"
        static let bannerClosedIn = "access.bannerClosedIn"
    }

    init() {
        saved = Self.decode(Saved.self, Key.saved) ?? Saved()
        tester = Self.decode(Tester.self, Key.tester)
        testerEnabled = UserDefaults.standard.bool(forKey: Key.testerEnabled)
        welcomed = UserDefaults.standard.bool(forKey: Key.welcomed)
        endedNoticed = UserDefaults.standard.object(forKey: Key.endedNoticed) as? Date
        bannerClosedIn = UserDefaults.standard.string(forKey: Key.bannerClosedIn)
        #if DEBUG
        // `CTUNES_DEV_ACCESS=fresh|trial|ending|expired|unlocked` starts
        // in that state for this launch, its notices not yet shown.
        if let raw = ProcessInfo.processInfo.environment["CTUNES_DEV_ACCESS"],
           let state = Access.Override(rawValue: raw) {
            tester = Tester(state: state, setAt: .now)
            testerEnabled = true
            welcomed = false
            endedNoticed = nil
            // The banner up, or with `CTUNES_DEV_TRIAL_BANNER=hidden`
            // closed in whatever state this is, for this launch.
            bannerClosedIn = ProcessInfo.processInfo.environment["CTUNES_DEV_TRIAL_BANNER"] == "hidden"
                ? Self.stretch(Access(state, setAt: .now)) : nil
        }
        #endif
        resolve()
        // Purchases made elsewhere, an Ask to Buy approval, a refund.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task { await refresh() }
    }

    // MARK: - The answer

    /// The App Store said this copy was bought while the app had a price.
    var boughtWhilePaid: Bool { saved.facts.boughtWhilePaid }

    /// The App Store has said what this copy is, or a tester has. Until
    /// then `access` is the benefit of the doubt.
    var hasAnswer: Bool { saved.answered || override != nil }

    /// TestFlight, App Review or a development build, by the App Store's
    /// own word.
    var isSandbox: Bool { saved.sandbox }

    /// Whether a tester's override counts: never on the production store.
    var canOverride: Bool {
        #if DEBUG
        true
        #else
        saved.sandbox
        #endif
    }

    /// The state a tester asked for, nil for the real one.
    var override: Access.Override? {
        get { canOverride ? tester?.state : nil }
        set {
            tester = newValue.map { Tester(state: $0, setAt: .now) }
            Self.encode(tester, Key.tester)
            resolve()
        }
    }

    private func resolve() {
        let now = Date.now
        let resolved: Access
        if let tester, canOverride {
            resolved = Access(tester.state, setAt: tester.setAt).settled(at: now)
        } else if !saved.answered {
            resolved = .unlocked
        } else {
            resolved = Access(saved.facts, now: now)
        }
        if resolved != access {
            log.info("access: \(String(describing: resolved), privacy: .public)")
            access = resolved
            settleAtTrialEnd()
        }
    }

    /// Settles a running trial the moment it ends. `isFull` reads the
    /// clock on every ask, but what follows it (`AppRuntime.followAccess`:
    /// the locks, the stream quality, the widgets' feed) hears only
    /// `access` change, and nothing changed it in an app that stayed up,
    /// or played on in the background, past the end.
    private func settleAtTrialEnd() {
        trialEnd?.cancel()
        trialEnd = nil
        guard case .trial(let ends) = access else { return }
        trialEnd = Task { [weak self] in
            // Until the wall clock agrees: it can be set under the wait.
            while ends > .now {
                do {
                    try await Task.sleep(for: .seconds(max(1, ends.timeIntervalSinceNow)))
                } catch {
                    return
                }
            }
            self?.resolve()
        }
    }

    /// Reads the store again: at launch, when a scene comes to the front,
    /// and after anything is bought. The purchases first, which the
    /// device answers from its own records; then the app's own receipt,
    /// which can wait on the network. A read that fails changes nothing.
    ///
    /// Two reads can overlap (launch and the first scene activation, a
    /// purchase and the update it posts), so each applies only what it
    /// read to whatever is saved by then, never a copy from before its
    /// own wait.
    func refresh() async {
        await readPurchases()
        do {
            switch try await AppTransaction.shared {
            case .verified(let app):
                // A copy first downloaded as a version that was sold was
                // paid for (`Access.paidVersions`). Nothing here turns on
                // a date, so the release has only an order to keep: the
                // first free version goes on sale, then the price goes
                // to free.
                let sandbox = app.environment != .production
                let bought = !sandbox && Access.boughtWhilePaid(originalAppVersion: app.originalAppVersion)
                log.info("app transaction: first version \(app.originalAppVersion, privacy: .public), bought \(bought)")
                update { $0.sandbox = sandbox; $0.facts.boughtWhilePaid = bought; $0.answered = true }
            case .unverified:
                // A receipt that doesn't check out bought nothing: with
                // no answer before it, this is the answer, and nothing
                // was bought. It takes nothing back either. A wrong
                // clock fails the check on a copy that was paid for, and
                // what a verified receipt said earlier stands.
                log.info("app transaction unverified")
                update { $0.answered = true }
            }
        } catch {
            log.info("no app transaction: \(String(describing: error), privacy: .public)")
            resolve()
        }
    }

    /// The two products' own records. One that was never bought has no
    /// record, which is also what a device that hasn't heard from the
    /// store yet says: so a missing record leaves the saved answer alone,
    /// and only a refund or a family member leaving takes the unlock away.
    private func readPurchases() async {
        var unlocked: Bool?
        var trialStarted: Date?
        if case .verified(let unlock)? = await Transaction.latest(for: Self.unlockID) {
            unlocked = unlock.revocationDate == nil
        }
        if case .verified(let trial)? = await Transaction.latest(for: Self.trialID), trial.revocationDate == nil {
            trialStarted = trial.originalPurchaseDate
        }
        update {
            if let unlocked { $0.facts.unlocked = unlocked }
            if let trialStarted { $0.facts.trialStarted = trialStarted }
        }
    }

    /// Applies a change to what is saved now, writes it down if it moved
    /// anything, and works the answer out again either way: a trial can
    /// have run out with every fact the same.
    private func update(_ change: (inout Saved) -> Void) {
        var next = saved
        change(&next)
        save(next)
    }

    private func save(_ next: Saved) {
        if next != saved {
            saved = next
            Self.encode(next, Key.saved)
        }
        resolve()
    }

    // MARK: - The offer

    /// Whether the full app is open; when it isn't, the sheet goes up to
    /// say what `feature` needs. For an action that has a screen under it.
    @discardableResult
    func require(_ feature: Access.Feature) -> Bool {
        if isFull { return true }
        offer = .feature(feature)
        return false
    }

    /// The sheet the app puts up unprompted, once each: the welcome on a
    /// copy that has neither bought nor tried, and the notice that a
    /// trial has ended. Nothing until the App Store has answered.
    var pendingNotice: Offer? {
        guard hasAnswer else { return nil }
        switch access.settled() {
        case .notStarted where !welcomed: return .welcome
        case .expired(let ended) where endedNoticed != ended: return .ended
        default: return nil
        }
    }

    /// Puts a notice up and remembers it was shown.
    func present(_ notice: Offer) {
        guard offer == nil else { return }
        switch notice {
        case .welcome:
            welcomed = true
            defaults.set(true, forKey: Key.welcomed)
        case .ended:
            if case .expired(let ended) = access.settled() {
                endedNoticed = ended
                defaults.set(ended, forKey: Key.endedNoticed)
            }
        case .feature, .status:
            break
        }
        offer = notice
    }

    // MARK: - The banner

    /// The home screen's banner has been closed, which leaves its chip in
    /// the bar. Kept per stretch of the trial: one closed while the trial
    /// ran comes back when it ends, since what it says has changed.
    var bannerHidden: Bool {
        get { bannerClosedIn != nil && bannerClosedIn == Self.stretch(access.settled()) }
        set {
            bannerClosedIn = newValue ? Self.stretch(access.settled()) : nil
            defaults.set(bannerClosedIn, forKey: Key.bannerClosedIn)
        }
    }

    private static func stretch(_ access: Access) -> String? {
        switch access {
        case .notStarted: "notStarted"
        case .trial: "trial"
        case .expired: "expired"
        case .unlocked: nil
        }
    }

    // MARK: - Buying

    /// Loads the products the first time the sheet needs their prices.
    func loadProducts() async {
        guard products.count < 2 else { return }
        do {
            let found = try await Product.products(for: [Self.trialID, Self.unlockID])
            products = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            productsFailed = products.count < 2
            if productsFailed {
                log.error("products missing: found \(found.map(\.id).joined(separator: ","), privacy: .public)")
            }
        } catch {
            productsFailed = products.count < 2
            log.error("products failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The unlock's price as the store shows it here.
    var unlockPrice: String? {
        if let product = products[Self.unlockID] { return product.displayPrice }
        // A tester's pretend purchases need something to read.
        return override == nil ? nil : "$9.99"
    }

    /// Whether `id` can be bought right now.
    func canBuy(_ id: String) -> Bool {
        working == nil && (override != nil || products[id] != nil)
    }

    /// Starts the trial or buys the unlock. `purchase` is the view's
    /// environment action, which knows the scene to confirm in.
    func buy(_ id: String, with purchase: PurchaseAction) async {
        guard working == nil else { return }
        problem = nil
        // Under a tester's override nothing goes to the store: the state
        // moves on as if it had, so the flow can be walked more than once.
        if override != nil {
            override = id == Self.trialID ? .trial : .unlocked
            finished()
            return
        }
        guard let product = products[id] else { return }
        working = id
        defer { working = nil }
        do {
            switch try await purchase(product) {
            case .success(.verified(let transaction)):
                await transaction.finish()
                await refresh()
                finished()
            case .success(.unverified):
                problem = "The App Store couldn't verify that purchase."
            case .pending:
                problem = "Waiting for approval. Everything unlocks as soon as it comes through."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Asks the App Store for this Apple ID's purchases again: a new
    /// phone, or a reinstall that hasn't heard yet.
    func restore() async {
        guard working == nil else { return }
        problem = nil
        working = "restore"
        defer { working = nil }
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch {
            problem = error.localizedDescription
            return
        }
        let before = access
        await refresh()
        if access == .unlocked {
            finished()
        } else if access == before {
            problem = "Couldn't find a purchase for this Apple Account."
        }
        // Anything else is a trial that came back, started on another
        // device: the sheet says where it stands, and that is no error.
    }

    /// Something was bought: the sheet has done its job.
    private func finished() {
        if isFull { offer = nil }
    }

    // MARK: - Tester

    /// A long press on the version line in Settings.
    func toggleTester() {
        guard canOverride else { return }
        testerEnabled.toggle()
        defaults.set(testerEnabled, forKey: Key.testerEnabled)
        if !testerEnabled { override = nil }
    }

    /// Whether the Tester section shows.
    var showsTester: Bool { testerEnabled && canOverride }

    /// The welcome and the "trial ended" sheet show again, and the home
    /// screen's banner with them.
    func forgetNotices() {
        welcomed = false
        endedNoticed = nil
        bannerClosedIn = nil
        defaults.removeObject(forKey: Key.welcomed)
        defaults.removeObject(forKey: Key.endedNoticed)
        defaults.removeObject(forKey: Key.bannerClosedIn)
    }

    // MARK: - Storage

    private static func decode<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func encode<T: Encodable>(_ value: T?, _ key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

extension Access.Feature {
    var title: String {
        switch self {
        case .mixes: "Mixes"
        case .autoplay: "Autoplay"
        case .listeners: "Listeners"
        case .soundAnalysis: "Sound Analysis"
        case .downloads: "Downloads"
        case .carPlay: "CarPlay"
        case .widgets: "Widgets"
        case .streamingQuality: "Streaming Quality"
        }
    }

    var detail: String {
        switch self {
        case .mixes: "Shuffle artists, albums and playlists together"
        case .autoplay: "Keeps playing when the queue runs out"
        case .listeners: "Hide what someone doesn't want to hear"
        case .soundAnalysis: "Smoother shuffles, with tempo and key"
        case .downloads: "Albums, playlists and favorites, offline"
        case .carPlay: "Your library on the car's screen"
        case .widgets: "Your mixes on the Home and Lock Screen"
        case .streamingQuality: "Stream at a lower bitrate to save data"
        }
    }

    var symbol: String {
        switch self {
        case .mixes: "square.stack"
        case .autoplay: "infinity"
        case .listeners: "person.2"
        case .soundAnalysis: "metronome"
        case .downloads: "arrow.down.circle"
        case .carPlay: "car"
        case .widgets: "square.grid.2x2"
        case .streamingQuality: "waveform"
        }
    }

    /// "Downloads are", "CarPlay is".
    var needsFullApp: String {
        switch self {
        case .mixes, .listeners, .downloads, .widgets: "\(title) are part of the full app"
        case .autoplay, .soundAnalysis, .carPlay, .streamingQuality: "\(title) is part of the full app"
        }
    }
}
