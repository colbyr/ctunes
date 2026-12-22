import SonicKit
import SwiftUI

/// A handover the analysis calls rough (`Seam.reasons`), told on the
/// track it lands on: the track before it, and what is wrong between
/// them.
struct SeamClash: Equatable {
    let reasons: [Seam.Reason]
    /// The track before, by title.
    let previous: String
    let previousKey: String?
    let key: String?

    /// The volume jumps and the key is fine: the ear is gray, not amber.
    var loudnessOnly: Bool { !reasons.contains(.key) }

    /// One sentence a reason.
    var lines: [String] {
        reasons.map { reason in
            switch reason {
            case .key:
                let into = key.map { "this one's key (\($0))" } ?? "this one's key"
                let from = previousKey.map { " It's in \($0)." } ?? ""
                return "“\(previous)” ends on notes that aren't in \(into).\(from)"
            case .loudness(let change):
                let amount = abs(change).formatted(.number.precision(.fractionLength(0)))
                return "This one is about \(amount) dB \(change > 0 ? "louder" : "quieter") than “\(previous)”."
            }
        }
    }
}

/// An ear on a track that clashes with the one before it, in a
/// playlist being edited and, for a tester, in Up Next: amber for a
/// clash of key, gray when only the loudness jumps, which sounds less
/// wrong and no order takes out. A tap says why.
/// Nothing shows for a handover that is fine: the green and amber arrows
/// this replaced marked every row, and only the clashes are worth a
/// look.
///
/// Empty but still its width with no clash, or until the phone has read
/// both files, so the rows don't shift as the answers arrive.
struct ClashEar: View {
    let clash: SeamClash?
    @State private var explaining = false

    var body: some View {
        Button { explaining = true } label: {
            Image(systemName: "ear")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.accentInk)
                .frame(width: 24, height: 24)
                .background(clash?.loudnessOnly == true ? Color(.systemGray) : Color.caution, in: .circle)
                .frame(width: 32, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(clash == nil ? 0 : 1)
        .disabled(clash == nil)
        .accessibilityLabel(clash?.loudnessOnly == true ? "Louder or quieter than the last track" : "Clashes with the last track")
        .accessibilityHidden(clash == nil)
        .popover(isPresented: $explaining) {
            VStack(alignment: .leading, spacing: 6) {
                Text(clash?.loudnessOnly == true ? "Volume jumps from the last track" : "Clashes with the last track")
                    .font(.subheadline.weight(.semibold))
                ForEach(clash?.lines ?? [], id: \.self) { line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 260, alignment: .leading)
            .padding(14)
            .presentationCompactAdaptation(.popover)
        }
    }
}
