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

    /// What a clash of key costs an order against a jump in loudness's
    /// 1. The clash is the one that sounds wrong, and the jumps can only
    /// be placed, not removed: the quiet tracks all still play next to
    /// something. So a repair takes a clash out at the price of up to
    /// three jumps, and never the other way.
    public static let keyCost = 4

    /// How bad a handover is, for `seamsRepaired`: 0 when it is fine.
    public static func cost(from: TrackFeatures?, to: TrackFeatures?) -> Int {
        reasons(from: from, to: to).reduce(0) { $0 + ($1 == .key ? keyCost : 1) }
    }
}

/// What `seamsRepaired` did to an order.
public struct SeamRepair: Sendable, Equatable {
    /// Indices into the array repaired, in their new order. Indices, not
    /// elements, so a queue holding one track twice can follow it.
    public var order: [Int]
    /// The seams' cost added up, before and after.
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
    /// Front to back, up to `passes` times, stopping when a pass moves
    /// nothing. Where a seam has a `cost`, either of its two items may
    /// swap with one up to `reach` places before or after it, and the
    /// swap that takes the most cost off the four seams it touches is
    /// made, the nearest on a tie, so long as it puts no more items
    /// `together` (one artist's tracks) side by side than were. Every
    /// swap lowers the total, so it only falls and the passes end. No
    /// item ends more than `drift` places from where it began: without
    /// the cap a run of swaps carries one far down a long list. The
    /// first item is never moved, being the track already playing or
    /// the one a shuffle was started from.
    ///
    /// One pass, the incoming item only, the next four places and a
    /// drift of six was the first cut, and it left one seam in ten
    /// rough (`notes/sonic-analysis.md`).
    public func seamsRepaired(
        reach: Int = 8, drift: Int = 12, passes: Int = 4,
        cost: (Element, Element) -> Int,
        together: (Element, Element) -> Bool
    ) -> SeamRepair {
        var order = Array<Int>(indices)
        let last = count - 1
        func costAt(_ seam: Int) -> Int {
            seam >= 0 && seam < last ? cost(self[order[seam]], self[order[seam + 1]]) : 0
        }
        func isTogether(_ seam: Int) -> Bool {
            seam >= 0 && seam < last && together(self[order[seam]], self[order[seam + 1]])
        }
        let before = (0..<Swift.max(last, 0)).reduce(0) { $0 + costAt($1) }
        var after = before
        guard before > 0, last >= 2 else { return SeamRepair(order: order, before: before, after: before) }

        for _ in 0..<passes {
            var moved = false
            for seam in 0..<last where costAt(seam) > 0 {
                var best: (gain: Int, from: Int, to: Int)?
                for from in [seam + 1, seam] where from > 0 {
                    for to in Swift.max(1, from - reach)...Swift.min(last, from + reach) where to != from {
                        // `order[x]` is where the item at x began.
                        guard abs(order[to] - from) <= drift, abs(order[from] - to) <= drift else { continue }
                        let touched = Set([from - 1, from, to - 1, to])
                        let costBefore = touched.reduce(0) { $0 + costAt($1) }
                        let togetherBefore = touched.count(where: isTogether)
                        order.swapAt(from, to)
                        let gain = costBefore - touched.reduce(0) { $0 + costAt($1) }
                        let keepsApart = touched.count(where: isTogether) <= togetherBefore
                        order.swapAt(from, to)
                        guard gain > 0, keepsApart else { continue }
                        if let held = best, (held.gain, -abs(held.from - held.to)) >= (gain, -abs(from - to)) { continue }
                        best = (gain, from, to)
                    }
                }
                guard let best else { continue }
                order.swapAt(best.from, best.to)
                after -= best.gain
                moved = true
            }
            if !moved { break }
        }
        return SeamRepair(order: order, before: before, after: after)
    }
}
