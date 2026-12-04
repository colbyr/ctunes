import Foundation
import Testing
@testable import PlexKit

@Suite("Review timing")
struct ReviewTimingTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let day: TimeInterval = 86_400
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// One play on each of these days before `now`.
    private static func plays(daysAgo: [Double]) -> [Date] {
        daysAgo.map { now.addingTimeInterval(-$0 * day) }
    }

    private static func due(
        _ plays: [Date],
        access: Access = .unlocked,
        version: String = "1.2.0",
        asked: String? = nil
    ) -> Bool {
        ReviewTiming.isDue(
            plays: plays, access: access, version: version, askedVersion: asked,
            now: now, calendar: calendar
        )
    }

    private static let enough = plays(daysAgo: [9, 6, 4, 2, 0])

    @Test("five listening days over a week is due")
    func enoughListening() {
        #expect(Self.due(Self.enough))
    }

    @Test("four days is not, however long ago the first")
    func tooFewDays() {
        #expect(!Self.due(Self.plays(daysAgo: [30, 20, 10, 0])))
    }

    @Test("five days inside a week is not yet")
    func tooSoon() {
        #expect(!Self.due(Self.plays(daysAgo: [4, 3, 2, 1, 0])))
        #expect(Self.due(Self.plays(daysAgo: [7, 3, 2, 1, 0])))
    }

    @Test("many plays on one day are one day")
    func sameDay() {
        let busy = (0..<12).map { Self.now.addingTimeInterval(-8 * Self.day + Double($0) * 600) }
        #expect(!Self.due(busy + [Self.now]))
    }

    @Test("nothing played is not due")
    func nothing() {
        #expect(!Self.due([]))
    }

    @Test("a play dated in the future counts for nothing")
    func futurePlays() {
        let ahead = Self.plays(daysAgo: [9, 6, 4, 2]) + [Self.now.addingTimeInterval(3 * Self.day)]
        #expect(!Self.due(ahead))
    }

    @Test("inside the trial is asked, before it and after it are not")
    func access() {
        let ends = Self.now.addingTimeInterval(4 * Self.day)
        #expect(Self.due(Self.enough, access: .trial(ends: ends)))
        #expect(!Self.due(Self.enough, access: .notStarted))
        #expect(!Self.due(Self.enough, access: .expired(ended: Self.now.addingTimeInterval(-Self.day))))
    }

    @Test("a trial whose end has passed unsettled is not asked")
    func trialRunOut() {
        #expect(!Self.due(Self.enough, access: .trial(ends: Self.now.addingTimeInterval(-60))))
    }

    @Test("once per version")
    func perVersion() {
        #expect(!Self.due(Self.enough, version: "1.2.0", asked: "1.2.0"))
        #expect(Self.due(Self.enough, version: "1.3.0", asked: "1.2.0"))
    }
}
