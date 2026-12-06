import CarPlay
import os
import PlexKit
import StoreKit
import SwiftUI

/// Asks for an App Store rating at a moment that interrupts nothing: a
/// few seconds after a whole album, playlist or mix is started from the
/// phone's screens, when picking music is done. Who is asked is
/// `ReviewTiming` in PlexKit; whether anything shows is the system's
/// (three times a year at most, never on TestFlight, always in a
/// development build).
///
/// Owned by `AppRuntime` and asked through the window scene rather than
/// a view's `requestReview`: the scene is chosen here, the one in front
/// with nothing in the way, and `LibraryView` takes no more modifiers.
@MainActor
final class ReviewRequests {
    /// The App Store's page for the app, opened on Write a Review: the
    /// row in Settings. A button can't make the request itself, which
    /// may show nothing.
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6809064788?action=write-review")!
    /// How long after the music starts.
    static let pause: Duration = .seconds(5)

    private let model: AppModel
    private let purchases: Purchases
    /// The presentations a request may go up over, by the id each took
    /// (`quietForReview`), and the window each is in: Now Playing, which
    /// is where starting an album lands. Anything else up (Settings, a
    /// menu's prompt, the offer) means the person is in the middle of
    /// something. By window, since Now Playing up in one says nothing
    /// about what is up in another.
    var quiet: [UUID: String] = [:]
    private var pending: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ctunes", category: "Review")

    /// The version the request was last made from. Made, not shown: the
    /// system doesn't say which.
    private static let askedKey = "review.askedVersion"

    #if DEBUG
    /// `CTUNES_DEV_REVIEW=1`: the listening counts as done and no
    /// version as asked, and the request is made a few seconds after
    /// launch as if an album had just started. Everything else (the
    /// trial, the offer, what is on screen) is checked as usual.
    static let forced = ProcessInfo.processInfo.environment["CTUNES_DEV_REVIEW"] == "1"
    #endif

    init(model: AppModel, purchases: Purchases) {
        self.model = model
        self.purchases = purchases
    }

    /// A whole collection has just been started from a screen. The
    /// request waits a few seconds, so the tap that started the music
    /// has landed and a second one starts the wait again.
    func collectionStarted() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            self?.askIfDue()
        }
    }

    private func askIfDue() {
        // Until the App Store has answered, `access` is the benefit of
        // the doubt, not a purchase. And the offer having been up since
        // launch (the welcome, a trial's end, a locked download) is not
        // the day to ask for a favor.
        guard purchases.hasAnswer, !purchases.offeredThisLaunch else {
            log.info("not asking: the offer was up, or no answer from the store")
            return
        }
        #if !DEBUG
        // On TestFlight the request shows nothing, and making it would
        // mark this version asked on a phone that later takes the same
        // version from the store.
        guard !purchases.isSandbox else {
            log.info("not asking: not the production store")
            return
        }
        #endif
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard ReviewTiming.isDue(plays: plays, access: purchases.access, version: version, askedVersion: askedVersion) else {
            log.info("not asking: not due")
            return
        }
        // Nobody rates an app from the driver's seat.
        guard !carIsConnected, let scene = calmScene else {
            log.info("not asking: the car is connected, or something is up over the library")
            return
        }
        defaults.set(version, forKey: Self.askedKey)
        log.info("asking for a rating")
        AppStore.requestReview(in: scene)
    }

    /// When each whole collection was started: the recent mixes' dates,
    /// this account's and library's, every device's merged.
    private var plays: [Date] {
        #if DEBUG
        if Self.forced { return (0..<8).map { Date.now.addingTimeInterval(-Double($0) * 86_400) } }
        #endif
        return model.recentMixes.flatMap(\.plays)
    }

    private var askedVersion: String? {
        #if DEBUG
        if Self.forced { return nil }
        #endif
        return defaults.string(forKey: Self.askedKey)
    }

    /// The phone's window, in front, with nothing presented over it but
    /// Now Playing.
    private var calmScene: UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { scene in
                guard scene.activationState == .foregroundActive, scene.session.role == .windowApplication else {
                    return false
                }
                let depth = scene.windows.map(Self.presentations).max() ?? 0
                return depth == 0 || (depth == 1 && quiet.values.contains(scene.session.persistentIdentifier))
            }
    }

    /// How many presentations are stacked over a window: sheets, covers,
    /// alerts and dialogs alike.
    private static func presentations(over window: UIWindow) -> Int {
        var count = 0
        var top = window.rootViewController
        while let next = top?.presentedViewController {
            count += 1
            top = next
        }
        return count
    }

    private var carIsConnected: Bool {
        UIApplication.shared.connectedScenes.contains { $0.session.role == .carTemplateApplication }
    }
}

extension View {
    /// Marks a presentation as one a rating request may go up over. Now
    /// Playing only: it is where the person lands after starting music.
    func quietForReview() -> some View {
        modifier(QuietForReview())
    }
}

private struct QuietForReview: ViewModifier {
    @State private var id = UUID()
    /// The window this presentation is in, known once it is attached.
    @State private var scene: String?

    func body(content: Content) -> some View {
        content
            .readsScene { found in
                scene = found
                AppRuntime.shared.reviews.quiet[id] = found
            }
            .onAppear { if let scene { AppRuntime.shared.reviews.quiet[id] = scene } }
            .onDisappear { AppRuntime.shared.reviews.quiet[id] = nil }
    }
}
