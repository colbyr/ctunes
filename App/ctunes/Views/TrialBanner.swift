import PlexKit
import SwiftUI

/// The trial on the home screen, under the title: a pill with a ring
/// that empties as the days go, how long is left, and the way to the
/// offer, so the free side isn't a dead end once the welcome sheet is
/// closed. Before a trial it offers one, and after it ends the pill
/// turns to ink and names the price.
///
/// A tap opens the offer rather than buying anything: the trial has to
/// start from the screen that states its terms (`UnlockView`). The ×
/// closes the banner and leaves its ring in the bar (`TrialChipItem`),
/// which brings it back; closed while the trial ran, it comes back by
/// itself when the trial ends (`Purchases.bannerHidden`).
///
/// Nothing for an unlocked copy, which is also what `access` reads until
/// the App Store has answered, so nobody is counted down or sold to on a
/// guess.
struct TrialBanner: View {
    /// The page's margin; the banner pads itself, so an unlocked copy
    /// leaves no gap where it would be.
    let margin: CGFloat

    /// Off the runtime rather than the environment, like the offer's hosts.
    private var purchases: Purchases { AppRuntime.shared.purchases }

    var body: some View {
        let access = purchases.access.settled()
        let days = purchases.access.daysLeft()
        let hidden = purchases.bannerHidden
        let price = purchases.unlockPrice
        if access != .unlocked, !hidden {
            let ended = access.hasEnded
            HStack(spacing: 10) {
                Button { purchases.offer = .status } label: {
                    HStack(spacing: 10) {
                        TrialRing(access: access, days: days, size: 32)
                        title(access, days: days)
                            .font(.subheadline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(action(access, price: price))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.accentInk)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Color.accentFill, in: .capsule)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Button {
                    withAnimation(.snappy) { purchases.bannerHidden = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(ended ? AnyShapeStyle(Color.pillInk.opacity(0.7)) : AnyShapeStyle(.secondary))
                        .frame(width: 34, height: 34)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide trial banner")
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(minHeight: 48)
            .foregroundStyle(ended ? Color.pillInk : Color.ink)
            .modifier(Ground(ended: ended))
            .padding(.init(top: 2, leading: margin, bottom: 10, trailing: margin))
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            // The price on the ended pill; the sheet loads them otherwise.
            .task(id: ended) { if ended { await purchases.loadProducts() } }
        }
    }

    /// White glass like every card while there is a trial to speak of;
    /// the listening chip's ink once it is over.
    private struct Ground: ViewModifier {
        let ended: Bool

        func body(content: Content) -> some View {
            if ended {
                content.background(Color.pill, in: .rect(cornerRadius: 24))
            } else {
                content.glassCard(cornerRadius: 24)
            }
        }
    }

    /// "10 days left · Free trial": the count is what changes, so it
    /// leads, in bold.
    private func title(_ access: Access, days: Int?) -> Text {
        let quiet = Color.secondary
        switch access {
        case .trial:
            let count = days ?? 1
            let left = Text(count == 1 ? "1 day left" : "\(count) days left").bold()
            return Text("\(left)\(Text(" · Free trial").foregroundStyle(quiet))")
        case .expired:
            return Text("Trial ended").bold()
        case .notStarted:
            let free = Text("\(Access.trialDays) days free").bold()
            return Text("\(free)\(Text(" · Full version").foregroundStyle(quiet))")
        case .unlocked:
            return Text(verbatim: "")
        }
    }

    /// What the filled button says. Every one of them opens the offer.
    private func action(_ access: Access, price: String?) -> String {
        switch access {
        case .expired: price.map { "Unlock \($0)" } ?? "Unlock"
        case .notStarted: "Start"
        case .trial, .unlocked: "Unlock"
        }
    }
}

/// How much of the trial is left, as a ring that empties clockwise
/// around a lock: the accent, the warning color for the last three days, and
/// full before a trial has started. Once it has ended the lock is shut,
/// the accent on a disc, drawn for the ink pill it sits on.
struct TrialRing: View {
    /// Settled: a trial past its end is `expired`.
    let access: Access
    let days: Int?
    var size: CGFloat = 32

    /// The trial's last days are said in the warning color.
    static let closingDays = 3

    private var left: Double {
        switch access {
        case .trial: min(1, max(0, Double(days ?? 1) / Double(Access.trialDays)))
        case .notStarted: 1
        case .expired, .unlocked: 0
        }
    }

    var body: some View {
        let line = size / 12
        let ended = access.hasEnded
        let closing = (days ?? .max) <= Self.closingDays
        ZStack {
            Circle()
                .stroke(ended ? Color.pillInk.opacity(0.12) : Color.ink.opacity(0.09), lineWidth: line)
                .padding(size / 12)
            if ended {
                Circle()
                    .fill(Color.pillInk.opacity(0.12))
                    .padding(size * 11 / 48)
                Image(systemName: "lock.fill")
                    .font(.system(size: size * 0.28, weight: .bold))
                    .foregroundStyle(Color.pillAccent)
            } else {
                Circle()
                    .trim(from: 0, to: left)
                    .stroke(closing ? Color.closing : Color.accentFill, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(size / 12)
                Image(systemName: "lock.open")
                    .font(.system(size: size * 0.36, weight: .bold))
                    .foregroundStyle(Color.ink)
                    // The open shackle swings wide of the body, which is
                    // what should sit on the ring's centre.
                    .offset(x: size * 0.04)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// What a closed banner leaves behind, in the bar beside Settings: the
/// ring alone, which puts the banner back. After the trial it is a
/// lock in the accent, and that one opens the offer, the banner having nothing
/// more to say than the sheet does.
struct TrialChipItem: ToolbarContent {
    let purchases: Purchases
    /// `Purchases.bannerHidden` and the access, read by the page's body:
    /// a toolbar's own content is not what the page observes.
    let access: Access
    let shown: Bool

    var body: some ToolbarContent {
        if shown, access != .unlocked {
            ToolbarItem(placement: .topBarTrailing) {
                if access.hasEnded {
                    Button { purchases.offer = .status } label: {
                        // On the glyph: the bar's prominent style paints
                        // a button's own foreground white.
                        Image(systemName: "lock.fill").foregroundStyle(Color.accentInk)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color.accentFill)
                    .accessibilityLabel("Trial ended. Unlock")
                } else {
                    let days = purchases.access.daysLeft()
                    Button {
                        withAnimation(.snappy) { purchases.bannerHidden = false }
                    } label: {
                        // As wide as the bar's own glyphs, so the glass
                        // around it is the circle Settings has.
                        TrialRing(access: access, days: days, size: 26)
                            .padding(.horizontal, -1)
                    }
                    .accessibilityLabel(label(days))
                }
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
    }

    private func label(_ days: Int?) -> String {
        guard let days else { return "Free trial. Show trial banner" }
        return "Free trial, \(days == 1 ? "1 day" : "\(days) days") left. Show trial banner"
    }
}

private extension Access {
    var hasEnded: Bool {
        if case .expired = self { return true }
        return false
    }
}
