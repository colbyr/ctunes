import PlexKit
import SwiftUI

struct ContentView: View {
    /// Shared with the CarPlay scene, which may come up first; the model
    /// and player are built and wired there. See `AppRuntime`.
    private let runtime = AppRuntime.shared

    private var model: AppModel { runtime.model }

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView()
            case .signedOut, .linking:
                AuthView(model: model)
            case .connecting:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Finding your server…").foregroundStyle(.secondary)
                }
            case .connectFailed:
                ConnectFailedView(model: model)
            // Whether the server answers is the model's `connection`, not a
            // state, so the stack never resets on a transition in or out
            // of offline.
            case .signedIn:
                // The offer's host and its notices hang off the library from
                // out here: one more modifier inside `LibraryView`'s body was
                // one too many for the type checker in a Release build.
                LibraryView(model: model, catalog: runtime.catalog, links: runtime.links)
                    .offersFullVersion(runtime.purchases, catalog: runtime.catalog)
            }
        }
        // Filled first: the sign-in and connecting screens are only as big
        // as their text, and the gradient would stop at their edges.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Color.ink)
        .background(ParchmentBackground())
        .environment(runtime.player)
        .onOpenURL { runtime.links.open($0, model: model, catalog: runtime.catalog) }
    }
}

struct ConnectFailedView: View {
    let model: AppModel

    var body: some View {
        ContentUnavailableView {
            Label("Can't reach your server", systemImage: "network.slash")
        } description: {
            Text(model.errorMessage ?? "No Plex server answered.")
        } actions: {
            Button("Try again") { Task { await model.connect() } }
                .buttonStyle(.glassProminent)
                .tint(Color.accentFill)
                .foregroundStyle(Color.accentInk)
            Button("Sign out") { Task { await model.signOut() } }
        }
    }
}

#Preview {
    ContentView()
}
