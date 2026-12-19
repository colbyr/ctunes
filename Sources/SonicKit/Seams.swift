import Foundation

/// A handover a shuffle is steered away from (`notes/sonic-analysis.md`).
public enum Seam {
    /// Loudness apart, in LU, that reads as the volume jumping: a quiet
    /// record into a loud master.
    public static let loudnessJump = 6.0

    /// Why a handover is rough, for the ear that says so beside a track.
    public enum Reason: Sendable, Equatable {
        /// What is ringing at the end is outside the next track's key.
        case key
        /// The next track is this many LU louder, or quieter if negative.
        case loudness(Double)
    }

    /// A clash of key or a jump in loudness, or both. A track nobody has
    /// analysed is never rough: there is nothing to go by, so it stays
    /// where the shuffle put it.
    public static func reasons(from: TrackFeatures?, to: TrackFeatures?) -> [Reason] {
        guard let from, let to else { return [] }
        var reasons: [Reason] = []
        if TrackTransition.flow(from: from, to: to) == .clash { reasons.append(.key) }
        if let before = from.loudness, let after = to.loudness, abs(before - after) > loudnessJump {
            reasons.append(.loudness(after - before))
        }
        return reasons
    }

    public static func isRough(from: TrackFeatures?, to: TrackFeatures?) -> Bool {
        !reasons(from: from, to: to).isEmpty
    }
}

/// What `seamsRepaired` did to an order.
public struct SeamRepair: Sendable, Equatable {
    /// Indices into the array repaired, in their new order. Indices, not
    /// elements, so a queue holding one track twice can follow it.
    public var order: [Int]
    /// Rough seams before and after.
    public var before: Int
    public var after: Int
}

extension Array {
    /// How many neighbours in this order make a rough seam.
    public func roughSeams(_ rough: (Element, Element) -> Bool) -> Int {
        zip(self, dropFirst()).count { rough($0, $1) }
    }

    /// Takes the worst handovers out of an order that is otherwise left
    /// alone: a shuffle stays a shuffle.
    ///
    /// One pass, front to back. Where a seam is rough the incoming item
    /// is swapped with one of the next `reach`, when that leaves fewer
    /// rough seams among the four the swap touches, mends this one, and
    /// puts no more items `together` (one artist's tracks) side by side
    /// than were. So every swap takes at least one rough seam away and
    /// the total only falls. No item ends more than `drift` places from
    /// where it began: without the cap a run of swaps carried one 20
    /// places down a list of 300. The first item is never moved, being
    /// the track already playing or the one a shuffle was started from.
    public func seamsRepaired(
        reach: Int = 4, drift: Int = 6,
        rough: (Element, Element) -> Bool,
        together: (Element, Element) -> Bool
    ) -> SeamRepair {
        var order = Array<Int>(indices)
        let last = count - 1
        func isRough(_ seam: Int) -> Bool {
            seam >= 0 && seam < last && rough(self[order[seam]], self[order[seam + 1]])
        }
        func isTogether(_ seam: Int) -> Bool {
            seam >= 0 && seam < last && together(self[order[seam]], self[order[seam + 1]])
        }
        let before = (0..<Swift.max(last, 0)).reduce(0) { $0 + (isRough($1) ? 1 : 0) }
        var after = before
        guard before > 0 else { return SeamRepair(order: order, before: 0, after: 0) }

        for seam in 0..<last where isRough(seam) {
            let incoming = seam + 1
            guard incoming + 1 <= last else { break }
            for other in (incoming + 1)...Swift.min(incoming + reach, last) {
                // `order[x]` is where the item at x began.
                guard abs(order[other] - incoming) <= drift, abs(order[incoming] - other) <= drift else { continue }
                let touched = Set([seam, incoming, other - 1, other])
                let roughBefore = touched.count(where: isRough), togetherBefore = touched.count(where: isTogether)
                order.swapAt(incoming, other)
                let roughAfter = touched.count(where: isRough)
                if roughAfter < roughBefore, !isRough(seam), touched.count(where: isTogether) <= togetherBefore {
                    after -= roughBefore - roughAfter
                    break
                }
                order.swapAt(incoming, other)
            }
        }
        return SeamRepair(order: order, before: before, after: after)
    }
}
