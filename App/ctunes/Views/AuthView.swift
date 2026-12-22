import AuthenticationServices
import SwiftUI

struct AuthView: View {
    let model: AppModel
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        VStack(spacing: 20) {
            // The icon asset itself, since the AppIcon set isn't loadable by name.
            Image("AppIconArt")
                .resizable()
                .frame(width: 96, height: 96)
                .clipShape(.rect(cornerRadius: 22))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 6)

            Text("Infinite Disc Changer")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)

            Text("A music player for Plex")
                .foregroundStyle(.secondary)

            if case .linking = model.state {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Waiting for approval")
                        .font(.subheadline)
                }
                .padding(.top, 8)
            } else {
                Button("Sign in with Plex") {
                    Task { await model.signIn(using: webAuthenticationSession) }
                }
                .buttonStyle(.glassProminent)
                .tint(Color.accentFill)
                .foregroundStyle(Color.accentInk)
                .controlSize(.large)
                .padding(.top, 8)
            }

            if let errorMessage = model.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .padding()
    }
}
