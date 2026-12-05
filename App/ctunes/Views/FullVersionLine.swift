import PlexKit
import SwiftUI

/// The trial on the home screen, under the listeners: how long it has
/// left while it runs, and the way to the offer before it starts and
/// after it ends, so the free side isn't a dead end once the welcome
/// sheet is closed. One line in the page's own chrome, like the offline
/// banner it sits beside. A tap opens the offer rather than buying
/// anything: the trial has to start from the screen that states its
/// terms (`UnlockView`).
///
/// Nothing for an unlocked copy, which is also what `access` reads until
/// the App Store has answered, so nobody is counted down or sold to on a
/// guess.
struct FullVersionLine: View {
    /// The page's margin; the line pads itself, so an unlocked copy
    /// leaves no gap where it would be.
    let margin: CGFloat

    /// Off the runtime rather than the environment, like the offer's hosts.
    private var purchases: Purchases { AppRuntime.shared.purchases }

    /// The trial's last days are said in the accent.
    private static let closingDays = 3

    var body: some View {
        let access = purchases.access.settled()
        let days = purchases.access.daysLeft()
        if access != .unlocked {
            let closing = (days ?? .max) <= Self.closingDays
            Button { purchases.offer = .status } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol(access))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(closing ? Color.accentText : Color.secondary)
                        .frame(width: 22)
                    title(access, days: days, closing: closing)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                    if let action = action(access) {
                        Text(action)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentText)
                    }
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(.rect)
                .glassCard(cornerRadius: 22)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.ink)
            .padding(.init(top: 8, leading: margin, bottom: 4, trailing: margin))
        }
    }

    private func symbol(_ access: Access) -> String {
        switch access {
        case .trial: "hourglass"
        case .expired, .notStarted, .unlocked: "lock"
        }
    }

    /// "Free trial · 12 days left", the count in the accent once it is
    /// closing; Settings' Full Version row says the same.
    private func title(_ access: Access, days: Int?, closing: Bool) -> Text {
        switch access {
        case .trial:
            let count = days ?? 1
            let left = Text(count == 1 ? "· 1 day left" : "· \(count) days left")
                .foregroundStyle(closing ? Color.accentText : Color.secondary)
            return Text("Free trial \(left)")
        case .expired:
            return Text("Free trial ended")
        case .notStarted:
            return Text("Try everything free for \(Access.trialDays) days")
        case .unlocked:
            return Text(verbatim: "")
        }
    }

    /// What the tap is for, once there is a trial to speak of. Before
    /// one, the title is the ask.
    private func action(_ access: Access) -> String? {
        switch access {
        case .trial, .expired: "Unlock"
        case .notStarted, .unlocked: nil
        }
    }
}
