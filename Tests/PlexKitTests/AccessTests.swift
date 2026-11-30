import Foundation
import Testing
@testable import PlexKit

@Suite("Access")
struct AccessTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let day: TimeInterval = 86_400

    @Test("nothing bought and no trial is not started")
    func fresh() {
        let access = Access(Access.Facts(), now: Self.now)
        #expect(access == .notStarted)
        #expect(!access.isFull(at: Self.now))
    }

    @Test("a trial runs 14 days from the day it started")
    func trial() {
        let started = Self.now.addingTimeInterval(-3 * Self.day)
        let access = Access(Access.Facts(trialStarted: started), now: Self.now)
        #expect(access == .trial(ends: started.addingTimeInterval(14 * Self.day)))
        #expect(access.isFull(at: Self.now))
        #expect(access.daysLeft(at: Self.now) == 11)
    }

    @Test("a trial past its end is expired")
    func expired() {
        let started = Self.now.addingTimeInterval(-15 * Self.day)
        let access = Access(Access.Facts(trialStarted: started), now: Self.now)
        #expect(access == .expired(ended: started.addingTimeInterval(14 * Self.day)))
        #expect(!access.isFull(at: Self.now))
        #expect(access.daysLeft(at: Self.now) == nil)
    }

    @Test("the unlock outlasts the trial, started or run out")
    func unlocked() {
        let old = Self.now.addingTimeInterval(-40 * Self.day)
        #expect(Access(Access.Facts(unlocked: true), now: Self.now) == .unlocked)
        #expect(Access(Access.Facts(unlocked: true, trialStarted: old), now: Self.now) == .unlocked)
        #expect(Access.unlocked.isFull(at: Self.now))
    }

    @Test("a copy bought while the app had a price is unlocked with no purchase")
    func grandfathered() {
        let old = Self.now.addingTimeInterval(-40 * Self.day)
        #expect(Access(Access.Facts(boughtWhilePaid: true), now: Self.now) == .unlocked)
        #expect(Access(Access.Facts(boughtWhilePaid: true, trialStarted: old), now: Self.now) == .unlocked)
    }

    @Test("a trial held in memory stops counting when the clock passes its end")
    func runsOutInMemory() {
        let ends = Self.now.addingTimeInterval(60)
        let access = Access.trial(ends: ends)
        #expect(access.isFull(at: Self.now))
        #expect(!access.isFull(at: ends))
        #expect(access.settled(at: Self.now) == access)
        #expect(access.settled(at: ends.addingTimeInterval(1)) == .expired(ended: ends))
    }

    @Test("the last hours of a trial read as one day left")
    func lastDay() {
        #expect(Access.trial(ends: Self.now.addingTimeInterval(3_600)).daysLeft(at: Self.now) == 1)
        #expect(Access.trial(ends: Self.now.addingTimeInterval(Self.day + 1)).daysLeft(at: Self.now) == 2)
        #expect(Access.trial(ends: Self.now.addingTimeInterval(14 * Self.day)).daysLeft(at: Self.now) == 14)
    }

    @Test("every copy was bought until the price goes to free, then only those before it")
    func paidUntil() {
        let cutoff = Self.now
        #expect(Access.boughtWhilePaid(originalPurchase: Self.now, paidUntil: nil))
        #expect(Access.boughtWhilePaid(originalPurchase: cutoff.addingTimeInterval(-1), paidUntil: cutoff))
        #expect(!Access.boughtWhilePaid(originalPurchase: cutoff, paidUntil: cutoff))
        #expect(!Access.boughtWhilePaid(originalPurchase: cutoff.addingTimeInterval(Self.day), paidUntil: cutoff))
    }

    @Test("an override is dated from when it was set, so an ending trial does end")
    func overrides() {
        let set = Self.now
        #expect(Access(.fresh, setAt: set) == .notStarted)
        #expect(Access(.unlocked, setAt: set) == .unlocked)
        #expect(Access(.trial, setAt: set).daysLeft(at: set) == 14)
        let ending = Access(.ending, setAt: set)
        #expect(ending.isFull(at: set.addingTimeInterval(60)))
        #expect(!ending.isFull(at: set.addingTimeInterval(121)))
        #expect(!Access(.expired, setAt: set).isFull(at: set))
    }

    @Test("the saved facts and state survive a round trip")
    func coding() throws {
        let facts = Access.Facts(boughtWhilePaid: false, unlocked: true, trialStarted: Self.now)
        #expect(try JSONDecoder().decode(Access.Facts.self, from: JSONEncoder().encode(facts)) == facts)
        for access in [Access.unlocked, .notStarted, .trial(ends: Self.now), .expired(ended: Self.now)] {
            #expect(try JSONDecoder().decode(Access.self, from: JSONEncoder().encode(access)) == access)
        }
    }
}
