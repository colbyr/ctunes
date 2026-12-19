import PlexKit
import UIKit

/// Offers to take out of Up Next what a change of listeners has just
/// hidden. The lists drop a hidden track at once; the queue was built
/// before the change and would play it anyway.
///
/// Only what the change itself hid, and only what is still to come: a
/// track the queue held on purpose under the old filters (an album
/// opened with one of its tracks vetoed) isn't asked about again, and
/// the one playing plays out.
///
/// A UIKit alert over whatever is on top, not a view's: the chips are
/// on the browse pages, the menus' Listeners switches are on every page
/// and in the Now Playing sheet, and the car has no window to ask in,
/// where nothing is offered.
@MainActor
enum QueueCleanup {
    static func offer(before: VetoSet, model: AppModel, player: AudioPlayer) {
        Task { @MainActor in
            // A menu's switch fires while the menu is still closing, and
            // an alert can't go up over that.
            try? await Task.sleep(for: .milliseconds(450))
            let hidden = model.roster.hidden
            let doomed = player.upcoming.filter { hidden.hides($0.item) && !before.hides($0.item) }
            guard !doomed.isEmpty, let top = topViewController(), !(top is UIAlertController) else { return }
            let copy = Copy(tracks: doomed.map(\.item))
            let alert = UIAlertController(title: copy.title, message: copy.message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: copy.remove, style: .destructive) { _ in
                // By id, as the queue stands now: it may have moved on.
                let ids = Set(doomed.map(\.id))
                for entry in player.upcoming where ids.contains(entry.id) { player.remove(entry) }
            })
            alert.addAction(UIAlertAction(title: copy.keep, style: .cancel))
            top.present(alert, animated: true)
        }
    }

    /// The dialog's words, apart from the asking so they can be read in
    /// one place.
    struct Copy {
        let title: String
        let message: String
        let remove: String
        let keep: String

        init(tracks: [PlexTrack]) {
            if tracks.count == 1 {
                title = "Take “\(tracks[0].title)” out of the queue?"
                message = "It's hidden now, but it's still in Up Next."
                remove = "Remove It"
                keep = "Keep It"
            } else {
                title = "Take \(tracks.count) hidden tracks out of the queue?"
                message = "They're hidden now, but they're still in Up Next."
                remove = "Remove \(tracks.count) Tracks"
                keep = "Keep Them"
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }
        var top = (scene?.keyWindow ?? scene?.windows.first)?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
