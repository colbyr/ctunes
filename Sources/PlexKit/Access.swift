import Foundation

/// How much of the app this Apple ID gets (`notes/payments.md`). The app
/// is free to download: browsing and streaming a library are free for
/// good at the original quality, hearts and Siri with them, and mixes,
/// Autoplay, listeners, sound analysis, downloads and the streaming
/// quality setting are the full app, free for a 14-day trial and then
/// one purchase. CarPlay and the widgets are free, a mix in them aside. The StoreKit reads live in the app target (`Purchases`);
/// what they add up to is worked out here, where it can be tested
/// without a store.
public enum Access: Codable, Equatable, Sendable {
    /// Paid for: the unlock, or the app itself while it had a price.
    case unlocked
    /// The trial is running until `ends`.
    case trial(ends: Date)
    /// The trial ran out at `ended`.
    case expired(ended: Date)
    /// Never bought, and the trial was never started.
    case notStarted

    public static let trialDays = 14
    public static let trialLength = TimeInterval(trialDays) * 86_400

    /// What the trial covers and the free side doesn't, in the order
    /// the offer lists them: what only this app does first.
    public enum Feature: String, CaseIterable, Codable, Sendable {
        case mixes, autoplay, listeners, soundAnalysis, downloads, streamingQuality
    }

    /// What StoreKit knows, reduced to what the answer turns on. Saved
    /// between launches so a launch with no App Store keeps the last
    /// answer rather than locking anyone out.
    public struct Facts: Codable, Equatable, Sendable {
        /// This Apple ID got the app while it had a price.
        public var boughtWhilePaid: Bool
        /// The unlock is owned, by purchase or Family Sharing.
        public var unlocked: Bool
        /// When the free trial product was first "bought": the trial's
        /// clock, signed by Apple, the same on every device.
        public var trialStarted: Date?

        public init(boughtWhilePaid: Bool = false, unlocked: Bool = false, trialStarted: Date? = nil) {
            self.boughtWhilePaid = boughtWhilePaid
            self.unlocked = unlocked
            self.trialStarted = trialStarted
        }
    }

    public init(_ facts: Facts, now: Date = .now) {
        if facts.boughtWhilePaid || facts.unlocked {
            self = .unlocked
        } else if let started = facts.trialStarted {
            let ends = started.addingTimeInterval(Self.trialLength)
            self = ends > now ? .trial(ends: ends) : .expired(ended: ends)
        } else {
            self = .notStarted
        }
    }

    /// Whether the full app is open right now. A trial is read against
    /// the clock here, so one that runs out while the app sits in memory
    /// stops counting without waiting for the next read of the store.
    public func isFull(at now: Date = .now) -> Bool {
        switch self {
        case .unlocked: true
        case .trial(let ends): ends > now
        case .expired, .notStarted: false
        }
    }

    /// The same answer with a trial past its end read as expired.
    public func settled(at now: Date = .now) -> Access {
        if case .trial(let ends) = self, ends <= now { return .expired(ended: ends) }
        return self
    }

    /// Days left in a running trial, rounded up, so the last hours read
    /// "1 day left" rather than none.
    public func daysLeft(at now: Date = .now) -> Int? {
        guard case .trial(let ends) = self, ends > now else { return nil }
        return Int((ends.timeIntervalSince(now) / 86_400).rounded(.up))
    }

    /// The versions the App Store sold while the app had a price, as
    /// `AppTransaction.originalAppVersion` reports them: the build
    /// number on iOS and iPadOS (1.0 was build 37, 1.0.1 build 1, 1.1.0
    /// build 13) and, since Apple documents the marketing version for an
    /// app running in macOS, those too. 1.2.0 is the first free version
    /// and is here in neither form. **No later build may be numbered 1,
    /// 13 or 37**: a free copy first downloaded at one would read as
    /// bought. The project's build number starts at 38 for that reason,
    /// and `scripts/testflight.sh` refuses a lower one.
    public static let paidVersions: Set<String> = ["37", "1", "13", "1.0", "1.0.1", "1.1.0"]

    /// Whether a copy first downloaded as `originalAppVersion` was paid
    /// for. Ask it of a production receipt only: the sandbox reports
    /// "1.0" for every copy.
    public static func boughtWhilePaid(originalAppVersion: String) -> Bool {
        paidVersions.contains(originalAppVersion.trimmingCharacters(in: .whitespaces))
    }

    /// A state a tester asks for in place of the real one, since nobody
    /// can wait out 14 days and a sandbox purchase can't be undone. Only
    /// ever honoured off the production store.
    public enum Override: String, CaseIterable, Codable, Sendable {
        /// A new install: nothing bought, no trial.
        case fresh
        /// A trial started when the override was set.
        case trial
        /// A trial with two minutes left when the override was set.
        case ending
        case expired
        case unlocked
    }

    /// The state an override stands for, given when it was set.
    public init(_ override: Override, setAt: Date) {
        switch override {
        case .fresh: self = .notStarted
        case .trial: self = .trial(ends: setAt.addingTimeInterval(Self.trialLength))
        case .ending: self = .trial(ends: setAt.addingTimeInterval(120))
        case .expired: self = .expired(ended: setAt.addingTimeInterval(-86_400))
        case .unlocked: self = .unlocked
        }
    }
}
