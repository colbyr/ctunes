import PlexKit
import StoreKit
import SwiftUI

/// The full app's offer: what it adds, the trial, the price, and the
/// buttons for whichever of them still applies. The sheet a locked
/// download raises, the welcome the first time a library opens, the
/// notice when a trial ends, and the Full Version page of Settings are
/// all this view, told apart by `reason` and by the access it reads.
///
/// Apple asks that the screen a trial starts from says how long it runs,
/// what stops when it ends and what unlocking costs (Guideline 3.1.1):
/// that is `terms`, shown until the app is unlocked.
struct UnlockView: View {
    let purchases: Purchases
    let reason: Purchases.Offer
    /// Dismisses the sheet; nil on the Settings page, which has a back
    /// button and no "Not Now".
    var close: (() -> Void)?
    @Environment(\.purchase) private var purchase

    private var access: Access { purchases.access.settled() }
    private var price: String? { purchases.unlockPrice }
    /// " for $9.99", or nothing until the price is in.
    private var forPrice: String { price.map { " for \($0)" } ?? "" }

    var body: some View {
        ScrollView {
            // Sized so six features, the buttons and the terms under
            // them are all on a phone's first screen.
            VStack(spacing: 18) {
                Image("AppIconArt")
                    .resizable()
                    .frame(width: 60, height: 60)
                    .clipShape(.rect(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
                    .padding(.top, close == nil ? 8 : 22)
                VStack(spacing: 8) {
                    Text(title)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                features
                if access != .unlocked {
                    buttons
                    Text(terms)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else if let close {
                    Button("Done", action: close)
                        .buttonStyle(.glassProminent)
                        .tint(Color.amber)
                        .foregroundStyle(Color.accentInk)
                        .controlSize(.large)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Color.ink)
        .background(ParchmentBackground())
        .task { await purchases.loadProducts() }
    }

    // MARK: - Words

    private var title: String {
        switch access {
        case .unlocked:
            return "Everything is unlocked"
        case .trial:
            let days = purchases.access.daysLeft() ?? 1
            return days == 1 ? "1 day left in your free trial" : "\(days) days left in your free trial"
        case .expired:
            return "Your free trial has ended"
        case .notStarted:
            if case .feature(let feature) = reason { return feature.needsFullApp }
            return "Try everything free for \(Access.trialDays) days"
        }
    }

    private var summary: String {
        switch access {
        case .unlocked:
            "Thanks for buying Disc Changer!"
        case .trial:
            "Unlock\(forPrice) to keep everything when it ends. One purchase, no subscription."
        case .expired:
            "Your library still plays. Unlock\(forPrice) to bring the rest back. One purchase, no subscription."
        case .notStarted:
            "Your library plays free. The rest is free for \(Access.trialDays) days, then one purchase\(price.map { " of \($0)" } ?? "")."
        }
    }

    /// What the full app is, as the terms name it mid-sentence.
    private static let gated = "mixes, Autoplay, listeners, sound analysis, downloads, CarPlay, widgets and the streaming quality setting"

    /// The trial's terms, said before it starts and kept in view after.
    private var terms: String {
        let unlock = "you unlock the full app\(forPrice), a one-time purchase"
        switch access {
        case .unlocked:
            return ""
        case .notStarted:
            return "The trial lasts \(Access.trialDays) days and costs nothing. When it ends, \(Self.gated) stop until \(unlock). Music already downloaded keeps playing, and you can still browse and stream your library. No subscription."
        case .trial(let ends):
            return "The trial ends \(ends.formatted(date: .long, time: .omitted)). After that, \(Self.gated) stop until \(unlock). Music already downloaded keeps playing."
        case .expired:
            return "Mixes, Autoplay, listeners, sound analysis, downloads, CarPlay, widgets and the streaming quality setting are off until \(unlock). Music already downloaded keeps playing, and you can still browse and stream your library."
        }
    }

    // MARK: - Pieces

    private var features: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Access.Feature.allCases, id: \.self) { feature in
                HStack(spacing: 14) {
                    Image(systemName: feature.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.chipInk)
                        .frame(width: 32, height: 32)
                        .background(Color.chip, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(feature.title).font(.subheadline.weight(.semibold))
                        Text(feature.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                if feature != Access.Feature.allCases.last {
                    Rectangle().fill(Color.divider).frame(height: 1).padding(.leading, 46)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .glassCard(cornerRadius: 18)
    }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 12) {
            if access == .notStarted {
                prominent("Start Free Trial", id: Purchases.trialID)
                Button { buy(Purchases.unlockID) } label: {
                    label(price.map { "Unlock Now for \($0)" } ?? "Unlock Now", id: Purchases.unlockID)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(!purchases.canBuy(Purchases.unlockID))
            } else {
                prominent(price.map { "Unlock for \($0)" } ?? "Unlock", id: Purchases.unlockID)
            }
            if let problem = purchases.problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            } else if productMissing, purchases.override == nil {
                HStack(spacing: 6) {
                    Text("The App Store isn't answering.")
                    Button("Try Again") { Task { await purchases.loadProducts() } }
                        .foregroundStyle(Color.accentText)
                }
                .font(.footnote)
            }
            HStack(spacing: 20) {
                if let close {
                    Button("Not Now", action: close)
                }
                Button {
                    Task { await purchases.restore() }
                } label: {
                    if purchases.working == "restore" { ProgressView() } else { Text("Restore Purchase") }
                }
                .disabled(purchases.working != nil)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        }
    }

    /// A load came back without a product one of these buttons sells:
    /// both before a trial, the unlock alone after. That button is
    /// disabled, and this is what says why.
    private var productMissing: Bool {
        let needed = access == .notStarted ? [Purchases.trialID, Purchases.unlockID] : [Purchases.unlockID]
        return purchases.productsFailed && needed.contains { purchases.products[$0] == nil }
    }

    private func prominent(_ title: String, id: String) -> some View {
        Button { buy(id) } label: { label(title, id: id) }
            .buttonStyle(.glassProminent)
            .tint(Color.amber)
            .foregroundStyle(Color.accentInk)
            .controlSize(.large)
            .disabled(!purchases.canBuy(id))
    }

    /// The button's title, or a spinner while its purchase is out.
    private func label(_ title: String, id: String) -> some View {
        ZStack {
            Text(title).fontWeight(.semibold).opacity(purchases.working == id ? 0 : 1)
            if purchases.working == id { ProgressView() }
        }
        .frame(maxWidth: .infinity)
    }

    private func buy(_ id: String) {
        Task { await purchases.buy(id, with: purchase) }
    }
}

/// The offer as a sheet, with a close button of its own.
struct UnlockSheet: View {
    let purchases: Purchases
    let offer: Purchases.Offer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        UnlockView(purchases: purchases, reason: offer) { dismiss() }
            .overlay(alignment: .topTrailing) {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.glass, in: .circle)
                    .overlay(Circle().strokeBorder(Color.glassBorder, lineWidth: 1))
                    .padding(14)
            }
            .presentationDragIndicator(.visible)
            .onDisappear { purchases.problem = nil }
    }
}

extension View {
    /// Presents the unlock offer over this view while it is the topmost
    /// host. The library is one; Settings and Now Playing are others
    /// while they are up, since a sheet under theirs has nowhere to land.
    func hostsUnlockOffer() -> some View {
        modifier(UnlockOfferHost())
    }

    /// The library's share: it hosts the offer, and puts the welcome and
    /// the notice that a trial has ended up unprompted, once each.
    func offersFullVersion(_ purchases: Purchases, catalog: LibraryCatalog) -> some View {
        modifier(UnlockNotices(purchases: purchases, catalog: catalog))
    }
}

/// Only over a library that has loaded: whether the app reaches the
/// server is answered before anything is offered.
private struct UnlockNotices: ViewModifier {
    let purchases: Purchases
    let catalog: LibraryCatalog

    private struct Key: Equatable {
        let notice: Purchases.Offer?
        let loaded: Bool
    }

    func body(content: Content) -> some View {
        content
            .hostsUnlockOffer()
            .task(id: Key(notice: purchases.pendingNotice, loaded: catalog.loaded)) {
                guard let notice = purchases.pendingNotice, catalog.loaded else { return }
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, purchases.pendingNotice == notice else { return }
                purchases.present(notice)
            }
    }
}

private struct UnlockOfferHost: ViewModifier {
    @State private var id = UUID()
    /// The window this host is in, which can be known before it appears.
    @State private var scene: String?
    /// Read off the runtime rather than the environment: UIKit re-hosts
    /// an open presentation without the inherited environment when a Mac
    /// window crosses the compact boundary.
    private var purchases: Purchases { AppRuntime.shared.purchases }

    func body(content: Content) -> some View {
        content
            // Appearing can be reported more than once for one stay on
            // screen; a host is in the list once.
            .onAppear {
                if !purchases.hosts.contains(where: { $0.id == id }) {
                    purchases.hosts.append(Purchases.Host(id: id, scene: scene))
                }
            }
            .onDisappear { purchases.hosts.removeAll { $0.id == id } }
            // With two windows open the offer goes up in the one that
            // asked (`Purchases.presents`).
            .readsScene { found in
                scene = found
                if let index = purchases.hosts.firstIndex(where: { $0.id == id }),
                   purchases.hosts[index].scene != found {
                    purchases.hosts[index].scene = found
                }
            }
            .sheet(item: Binding(
                get: {
                    // Read by every host, presenting or not: one that
                    // never read the offer wouldn't hear it go up.
                    let offer = purchases.offer
                    return purchases.presents(id) ? offer : nil
                },
                set: { purchases.offer = $0 }
            )) { offer in
                UnlockSheet(purchases: purchases, offer: offer)
            }
    }
}
