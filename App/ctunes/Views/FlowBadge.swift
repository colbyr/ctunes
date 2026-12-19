import SonicKit
import SwiftUI

/// How a track hands over to the one under it, in a playlist being
/// edited (`TrackTransition` in SonicKit): green when what is still
/// ringing at its end sits in the next track's key, red when most of it
/// is outside that key's scale, amber between. The clash has a glyph of
/// its own, since red and green are the pair most often told apart
/// badly.
///
/// Empty but still its width until the phone has read both files, so
/// the rows don't shift as the answers arrive.
struct FlowBadge: View {
    let flow: TrackTransition.Flow?

    var body: some View {
        Image(systemName: flow == .clash ? "exclamationmark" : "arrow.down")
            .font(.caption2.weight(.heavy))
            .foregroundStyle(flow == .neutral ? Color.accentInk : Color.flowInk)
            .frame(width: 20, height: 20)
            .background(fill, in: .circle)
            .opacity(flow == nil ? 0 : 1)
            .frame(width: 24, height: 44)
            .accessibilityLabel(label)
            .accessibilityHidden(flow == nil)
    }

    private var fill: Color {
        switch flow {
        case .smooth: .flowSmooth
        case .clash: .flowClash
        case .neutral, nil: .amber
        }
    }

    private var label: String {
        switch flow {
        case .smooth: "Flows into the next track"
        case .neutral: "Neither flows into nor clashes with the next track"
        case .clash: "Clashes with the next track"
        case nil: ""
        }
    }
}
