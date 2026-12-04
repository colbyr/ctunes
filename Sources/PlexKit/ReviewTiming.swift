import Foundation

/// Whether to ask for an App Store rating now. Asking is all an app can
/// do: the system shows its prompt three times a year at most, never on
/// TestFlight, and may show nothing at all. So this is about who is
/// asked, not how often.
///
/// Someone who has played whole albums, playlists or mixes on five
/// different days, the first of them a week or more ago, while the full
/// app is open to them (bought, or still inside the trial), once per
/// version. People who don't take to the app stop opening it and never
/// reach the bar. A trial that has run out is never asked, since that
/// person has just lost CarPlay and downloads, and neither is one that
/// hasn't started.
public enum ReviewTiming {
    /// Different days something whole was played.
    public static let listeningDays = 5
    /// How long ago the first of them has to be.
    public static let span: TimeInterval = 7 * 86_400

    /// - Parameters:
    ///   - plays: when each whole collection was started (`RecentMix.plays`).
    ///   - version: the running app's, and `askedVersion` the one the
    ///     request was last made from.
    public static func isDue(
        plays: [Date],
        access: Access,
        version: String,
        askedVersion: String?,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Bool {
        guard askedVersion != version, access.isFull(at: now) else { return false }
        return hasListened(plays, now: now, calendar: calendar)
    }

    /// Enough days, over long enough. A play dated after `now` is another
    /// device's clock and counts for nothing.
    public static func hasListened(_ plays: [Date], now: Date = .now, calendar: Calendar = .current) -> Bool {
        let plays = plays.filter { $0 <= now }
        guard let first = plays.min(), now.timeIntervalSince(first) >= span else { return false }
        return Set(plays.map { calendar.startOfDay(for: $0) }).count >= listeningDays
    }
}
